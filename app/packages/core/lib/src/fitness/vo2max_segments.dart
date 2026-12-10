import 'dart:math' as math;

import '../preprocessing/measurement.dart';
import '../preprocessing/movement_time_processor.dart';
import '../preprocessing/run_preprocessor.dart';
import '../recording/belt_track.dart';
import 'fitness_parameters.dart';
import 'heart_rate_basis.dart';
import 'time_spans.dart';
import 'vo2max_section_gradient.dart';
import 'vo2max_section_types.dart';

/// Warum ein Streckenstück nicht in die VO₂max eingeht (PAR-252). Ein Stück
/// trägt alle zutreffenden Gründe, in dieser Reihenfolge.
enum SegmentRule {
  /// PAR-031: langsamer als 120 m/min (Gehen oder sehr langsames Laufen).
  tooSlow('PAR-031'),

  /// Kein Puls im Stück, `r` nicht bestimmbar (FR-0068).
  heartRateUnavailable('PAR-010'),

  /// PAR-010: zu viele oder zu lange Pulslücken im Stück.
  heartRateGaps('PAR-010'),

  /// PAR-025: GPS-Lücke nach PAR-004 im Stück.
  gpsGap('PAR-025'),

  /// PAR-025: Median der gemeldeten Genauigkeit über der Grenze oder keine
  /// Genauigkeit gemeldet.
  gpsMedianAccuracy('PAR-025'),

  /// PAR-024: Das Stück beginnt ab Minute 60 des Laufs.
  lateRun('PAR-024'),

  /// FR-0071: Belastung `r` nicht größer 0, keine Hochrechnung möglich.
  loadNotPositive('FR-0071'),

  /// PAR-032: Schätzung außerhalb des plausiblen Bereichs.
  implausible('PAR-032');

  const SegmentRule(this.parameterId);
  final String parameterId;
}

/// Ein Streckenstück eines Laufs mit seiner Schätzung (FR-0076 Schritte 3 bis
/// 6, PAR-252, PAR-253).
class Vo2maxSegment {
  Vo2maxSegment({
    required this.from,
    required this.to,
    required this.speedMetersPerMinute,
    required this.meanHeartRate,
    required this.relativeLoad,
    required this.gradient,
    required this.gradientBasis,
    required this.gpsMedianAccuracyMeters,
    required this.oxygenDemand,
    required this.vo2max,
    required List<SegmentRule> rules,
    required this.limitedSpeed,
    this.outlier = false,
  }) : rules = List.unmodifiable(rules);

  final DateTime from;
  final DateTime to;
  Duration get duration => to.difference(from);

  /// Stückstrecke durch Dauer (m/min).
  final double speedMetersPerMinute;

  /// Mittel der akzeptierten Pulswerte der Fitnesssicht (PAR-248) im Stück;
  /// `null` ohne Puls.
  final double? meanHeartRate;

  /// Belastung `r` aus [meanHeartRate] (FR-0071); `null` ohne Puls.
  final double? relativeLoad;

  /// Steigung `G` nach PAR-027 (Anteil), auf dem Band die eingestellte.
  final double gradient;
  final GradientBasis gradientBasis;

  /// PAR-025: Median der gemeldeten GPS-Genauigkeit (m); `null` auf dem Band
  /// und ohne gemeldete Genauigkeit.
  final double? gpsMedianAccuracyMeters;

  /// FR-0069: Sauerstoffbedarf (ml/kg/min).
  final double oxygenDemand;

  /// FR-0071: Schätzung des Stücks (ml/kg/min); `null` ohne `r` > 0.
  final double? vo2max;

  /// Gründe, aus denen das Stück nicht verwertbar ist; leer = verwertbar.
  final List<SegmentRule> rules;

  /// PAR-031: Tempo zwischen 120 und 134 m/min (PAR-254).
  final bool limitedSpeed;

  /// PAR-253: verwertbar, aber als grober Ausreißer verworfen.
  final bool outlier;

  /// Verwertbar: kein Grund aus [rules]; Ausreißer zählen dazu.
  bool get isUsable => rules.isEmpty;

  /// Geht in den Laufwert ein.
  bool get isKept => isUsable && !outlier;

  Vo2maxSegment asOutlier() => Vo2maxSegment(
    from: from,
    to: to,
    speedMetersPerMinute: speedMetersPerMinute,
    meanHeartRate: meanHeartRate,
    relativeLoad: relativeLoad,
    gradient: gradient,
    gradientBasis: gradientBasis,
    gpsMedianAccuracyMeters: gpsMedianAccuracyMeters,
    oxygenDemand: oxygenDemand,
    vo2max: vo2max,
    rules: rules,
    limitedSpeed: limitedSpeed,
    outlier: true,
  );

  @override
  String toString() =>
      'Vo2maxSegment($from..$to ${rules.map((r) => r.name).toList()}'
      '${outlier ? ' outlier' : ''})';
}

/// FR-0069: `VO2 = 3,5 + 0,2·v + 0,9·v·G` (v in m/min, G als Dezimalzahl).
double oxygenDemand(
  double metersPerMinute,
  double gradient,
  Vo2maxParameters p,
) =>
    p.restingOxygen +
    p.runCoefficient * metersPerMinute +
    p.gradeCoefficient * metersPerMinute * gradient;

/// FR-0071: `VO2max ≈ 3,5 + (VO2 − 3,5) / r`; `r` muss größer 0 sein.
double extrapolateVo2max(double demand, double load, Vo2maxParameters p) =>
    p.restingOxygen + (demand - p.restingOxygen) / load;

/// Rundungsspielraum für Summen von Segmentlängen (m), wie bei den
/// Kilometerzeiten.
const double _lengthEpsilonMeters = 1e-6;

/// PAR-252: nutzbare Phasen eines Laufs, je in Stücke von
/// [Vo2maxParameters.segmentMeters] gezählter Strecke geteilt.
///
/// Nutzbar ist die Bewegungszeit ohne Pausen (PAR-014/015), ohne
/// Einschwingzeit (PAR-011) und ohne die Spannen [paceMismatch] (PAR-247). Jede
/// zusammenhängende Phase wird ab ihrem Beginn geteilt; die Grenzzeiten sind
/// zwischen zwei akzeptierten Positionen linear interpoliert, ein Rest unter
/// einer Stücklänge am Phasenende entfällt. Auf dem Band ([belt], FR-0196)
/// kommen Phasen, Einschwingzeit und Strecke aus den Einstellungen.
List<TimeSpan> segmentSpans({
  required RunPreprocessing run,
  required DateTime runStart,
  required DateTime until,
  required FitnessParameters parameters,
  BeltTrack? belt,
  List<TimeSpan> paceMismatch = const [],
}) {
  final settle = run.parameters.settlingDuration;
  final moving = clipSpans(
    belt == null
        ? run.movement.movingIntervals
        : [for (final p in belt.constantPhases) p.span],
    runStart,
    until,
  );
  final cut = [
    ...(belt == null
        ? run.settling.intervals
        : beltSettlingSpans(belt, settle)),
    ...paceMismatch,
  ]..sort((a, b) => a.start.compareTo(b.start));
  final length = parameters.vo2max.segmentMeters;
  final distance = belt == null ? _Distance.ofRun(run) : null;
  final out = <TimeSpan>[];
  for (final phase in subtractSpans(moving, cut)) {
    final List<(DateTime, double)> knots;
    if (belt == null) {
      knots = distance!.knots(phase);
    } else {
      final mid = phase.start.add(
        Duration(microseconds: phase.duration.inMicroseconds ~/ 2),
      );
      final speed = belt.pieceAt(mid)?.speedMetersPerSecond ?? 0;
      knots = [
        (phase.start, 0),
        (
          phase.end,
          speed *
              phase.duration.inMicroseconds /
              Duration.microsecondsPerSecond,
        ),
      ];
    }
    out.addAll(_cut(knots, length));
  }
  return out;
}

/// Teilt eine Phase mit der gezählten Strecke [knots] (Zeit, kumulierte
/// Meter, aufsteigend) an Vielfachen von [length] ab ihrem Beginn.
List<TimeSpan> _cut(List<(DateTime, double)> knots, double length) {
  final out = <TimeSpan>[];
  if (knots.length < 2) return out;
  final base = knots.first.$2;
  var start = knots.first.$1;
  var k = 1;
  for (var i = 1; i < knots.length; i++) {
    final (t0, c0) = knots[i - 1];
    final (t1, c1) = knots[i];
    while (base + k * length <= c1 + _lengthEpsilonMeters) {
      final target = base + k * length;
      double f = 0;
      if (c1 > c0) f = math.min(1, math.max(0, (target - c0) / (c1 - c0)));
      final at = t0.add(
        Duration(microseconds: (t1.difference(t0).inMicroseconds * f).round()),
      );
      if (at.isAfter(start)) {
        out.add(TimeSpan(start: start, end: at));
        start = at;
      }
      k++;
    }
  }
  return out;
}

/// Gezählte Strecke eines GPS-Laufs über die Zeit: an jeder akzeptierten
/// Position die Summe der bis dahin gezählten Meter, dazwischen linear.
class _Distance {
  _Distance(this._times, this._meters);

  factory _Distance.ofRun(RunPreprocessing run) {
    final times = <DateTime>[];
    final meters = <double>[];
    var sum = 0.0;
    for (final p in run.position.positions) {
      if (!p.accepted) continue;
      sum += times.isEmpty ? 0 : p.countedDistanceMeters;
      times.add(p.input.time);
      meters.add(sum);
    }
    return _Distance(times, meters);
  }

  final List<DateTime> _times;
  final List<double> _meters;

  double _at(DateTime t) {
    if (_times.isEmpty) return 0;
    if (!t.isAfter(_times.first)) return _meters.first;
    for (var i = 1; i < _times.length; i++) {
      if (_times[i].isBefore(t)) continue;
      final span = _times[i].difference(_times[i - 1]).inMicroseconds;
      if (span <= 0) return _meters[i];
      final f = t.difference(_times[i - 1]).inMicroseconds / span;
      return _meters[i - 1] + (_meters[i] - _meters[i - 1]) * f;
    }
    return _meters.last;
  }

  /// Stützstellen in `[phase.start, phase.end]`: Beginn, alle Positionen
  /// dazwischen, Ende.
  List<(DateTime, double)> knots(TimeSpan phase) => [
    (phase.start, _at(phase.start)),
    for (var i = 0; i < _times.length; i++)
      if (_times[i].isAfter(phase.start) && _times[i].isBefore(phase.end))
        (_times[i], _meters[i]),
    (phase.end, _at(phase.end)),
  ];
}

/// Bewertet ein Stück `[span.start, span.end]` (PAR-252, FR-0069, FR-0071).
/// [run] ist die Fitnesssicht der Vorverarbeitung (Puls nach PAR-248); die
/// Basis ist geprüft (PAR-018, PAR-019). Auf dem Band ([belt]) entfallen die
/// GPS-Regeln, Tempo und Steigung kommen aus den Einstellungen.
Vo2maxSegment evaluateSegment({
  required TimeSpan span,
  required RunPreprocessing run,
  required HeartRateBasis basis,
  required DateTime runStart,
  required FitnessParameters parameters,
  BeltTrack? belt,
}) {
  final sel = parameters.sectionSelection;
  final vp = parameters.vo2max;
  final from = span.start;
  final to = span.end;
  final rules = <SegmentRule>[];
  final minutes = span.duration.inMicroseconds / Duration.microsecondsPerMinute;
  final speed = vp.segmentMeters / minutes;

  // PAR-031
  if (speed < sel.limitedSpeedMetersPerMinute) rules.add(SegmentRule.tooSlow);
  final limited =
      speed >= sel.limitedSpeedMetersPerMinute &&
      speed < sel.fullSpeedMetersPerMinute;

  // Puls: Mittel der akzeptierten Werte, ohne Verzögerung; PAR-010.
  final beats = [
    for (final h in run.heartRate.acceptedValues)
      if (!h.time.isBefore(from) && h.time.isBefore(to)) h.bpm,
  ];
  final mean = beats.isEmpty
      ? null
      : beats.fold<int>(0, (a, b) => a + b) / beats.length;
  if (mean == null) rules.add(SegmentRule.heartRateUnavailable);
  final quality = run.assessSection(from, to);
  if (mean != null && !quality.meetsHeartRateGapRule) {
    rules.add(SegmentRule.heartRateGaps);
  }

  // PAR-025: Lücke und Median der Genauigkeit, nicht auf dem Band.
  double? gpsMedian;
  if (belt == null) {
    if (quality.gpsGaps.isNotEmpty) rules.add(SegmentRule.gpsGap);
    final known = [
      for (final p in run.position.positions)
        if (p.reason != DiscardReason.nonMonotonicTime &&
            !p.input.time.isBefore(from) &&
            !p.input.time.isAfter(to))
          ?p.input.accuracyMeters,
    ];
    gpsMedian = known.isEmpty ? null : medianOf(known);
    if (gpsMedian == null || gpsMedian > sel.gpsMaxMedianAccuracyMeters) {
      rules.add(SegmentRule.gpsMedianAccuracy);
    }
  }

  // PAR-024: nur der Ausschluss ab Minute 60.
  if (from.difference(runStart) >= sel.lateExcludeFrom) {
    rules.add(SegmentRule.lateRun);
  }

  // FR-0071: r aus dem ungerundeten Mittel.
  double? load;
  if (mean != null) {
    final rest = basis.usableRestingBpm!;
    load = (mean - rest) / (basis.usableMaxBpm! - rest);
    if (load <= 0) rules.add(SegmentRule.loadNotPositive);
  }

  // PAR-027 bzw. eingestellte Steigung.
  final (gradient, gradientBasis) = belt != null
      ? beltGradientOf(
          belt.pieceAt(
            from.add(Duration(microseconds: span.duration.inMicroseconds ~/ 2)),
          ),
        )
      : gradientOf(run, from, to, vp.segmentMeters, sel);

  final demand = oxygenDemand(speed, gradient, vp);
  final estimate = load == null || load <= 0
      ? null
      : extrapolateVo2max(demand, load, vp);
  if (estimate != null &&
      (!estimate.isFinite ||
          estimate < vp.plausibleMin ||
          estimate > vp.plausibleMax)) {
    rules.add(SegmentRule.implausible);
  }
  return Vo2maxSegment(
    from: from,
    to: to,
    speedMetersPerMinute: speed,
    meanHeartRate: mean,
    relativeLoad: load,
    gradient: gradient,
    gradientBasis: gradientBasis,
    gpsMedianAccuracyMeters: gpsMedian,
    oxygenDemand: demand,
    vo2max: estimate,
    rules: rules,
    limitedSpeed: limited,
  );
}

/// Median; [xs] nicht leer (GPS-Median nach PAR-025, Bezugswert nach
/// PAR-253).
double medianOf(List<double> xs) {
  final v = [...xs]..sort();
  final n = v.length;
  return n.isOdd ? v[n ~/ 2] : (v[n ~/ 2 - 1] + v[n ~/ 2]) / 2;
}
