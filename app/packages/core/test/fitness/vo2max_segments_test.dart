import 'dart:math' as math;

import 'package:core/core.dart';
import 'package:test/test.dart';

import 'section_support.dart';

const _est = SegmentVo2maxEstimator();
const _p = FitnessParameters.v6();
final _vp = _p.vo2max;

/// Schätzung bei 180 m/min eben, HF 150, HFmax 190, HFRuhe 60.
const double _steadyValue = 3.5 + 0.2 * 180 / (90 / 130);

Vo2maxRunEstimate estimateOf(
  SelScenario sc, {
  HeartRateBasis basis = selBasis,
  double? longTerm,
  List<TimeSpan> mismatch = const [],
  Duration runStartOffset = Duration.zero,
}) => _est.estimate(
  run: buildRun(sc),
  basis: basis,
  p: _p,
  calculatedAt: selAt(sc.seconds),
  runStart: selT0.subtract(runStartOffset),
  runEnd: selAt(sc.seconds),
  paceMismatch: mismatch,
  longTermVo2max: longTerm,
);

/// Gleichmäßiger Lauf mit [meters] Strecke nach der Einschwingzeit (3 m/s).
SelScenario km(double meters, {int? Function(int s)? bpm}) =>
    steady((meters / 3).ceil(), bpm: bpm);

/// Ein Stück `[from, from + seconds]` eines gleichmäßigen Laufs, bewertet.
Vo2maxSegment segment(
  SelScenario sc, {
  required num from,
  required num seconds,
  HeartRateBasis basis = selBasis,
  Duration? sinceStart,
}) {
  final start = selAt(from);
  return evaluateSegment(
    span: TimeSpan(
      start: start,
      end: start.add(Duration(microseconds: (seconds * 1e6).round())),
    ),
    run: buildRun(sc),
    basis: basis,
    runStart: sinceStart == null ? selT0 : start.subtract(sinceStart),
    parameters: _p,
  );
}

void main() {
  group('Formeln (FR-0069, FR-0071)', () {
    test('10 km/h eben ergibt 36,83 ml/kg/min', () {
      expect(oxygenDemand(1e4 / 60, 0, _vp), closeTo(36.83, 0.005));
    });

    test('10 km/h, HF 150, HFmax 190, HFRuhe 60: r 0,6923, VO2max 51,6', () {
      final r = const HeartRateReserve().relativeLoad(selBasis, 150, _p);
      final load = (r as FitnessAvailable<double>).value;
      expect(load, closeTo(0.6923, 0.00005));
      final demand = oxygenDemand(1e4 / 60, 0, _vp);
      expect(extrapolateVo2max(demand, load, _vp), closeTo(51.6, 0.06));
    });

    test('Steigung geht mit 0,9·v·G ein', () {
      expect(oxygenDemand(180, 0.02, _vp), closeTo(42.74, 1e-9));
      expect(oxygenDemand(180, -0.02, _vp), closeTo(36.26, 1e-9));
    });
  });

  group('gleichmäßiger Lauf (FR-0076, PAR-254)', () {
    test('5 km: Wert der Formel, Stufe gut, Methode und Version', () {
      final e = estimateOf(km(5000));
      final m = e.result.metadata;
      expect(e.result.value, closeTo(_steadyValue, 0.05));
      expect(e.kept.length, greaterThanOrEqualTo(40));
      expect(e.standardError, lessThanOrEqualTo(0.5));
      expect(e.tier, QualityTier.good);
      expect(m.usableMeasurements, e.kept.length);
      expect(m.method, 'vo2max-segments');
      expect(m.methodVersion, 1);
      expect(m.parameterVersion, currentParameterVersion);
      expect(currentParameterVersion, 6);
      expect(e.referenceIsLongTerm, isFalse);
      expect(e.reference, closeTo(_steadyValue, 0.05));
    });

    test('Familie, Kategorie B', () {
      expect(_est.method, vo2maxSegmentsMethod);
      expect(_est.category, AlgorithmCategory.heuristic);
    });
  });

  group('Tempowechsel (FR-0076)', () {
    test(
      'ein Lauf, den die Abschnittsauswahl ganz ablehnt, hat einen Wert',
      () {
        // 50-s-Blöcke abwechselnd 3,3 und 2,7 m/s: PAR-022 lehnt jeden
        // Abschnitt ab.
        final sc = steady(
          1500,
          speed: (s) => ((s - 1) ~/ 50).isEven ? 3.3 : 2.7,
        );
        final selection = selectSections(sc);
        expect(selection.usable, isEmpty);
        expect(
          selection.sections.every(
            (s) =>
                s.violates(SectionRule.paceHalves) ||
                s.violates(SectionRule.paceVariation),
          ),
          isTrue,
        );
        final e = estimateOf(sc);
        expect(e.result.value, isNotNull);
        expect(e.tier, isNot(QualityTier.notDeterminable));
      },
    );
  });

  group('Stückgrenzen (PAR-252)', () {
    test('100 m je Stück ab Ende der Einschwingzeit, Grenzen interpoliert', () {
      final spans = segmentSpans(
        run: buildRun(steady(610)),
        runStart: selT0,
        until: selAt(790),
        parameters: _p,
      );
      // 610 s · 3 m/s = 1830 m: 18 Stücke, der Rest von 30 m entfällt.
      expect(spans, hasLength(18));
      expect(spans.first.start, selAt(180));
      for (final (i, s) in spans.indexed) {
        // 100 m bei 3 m/s = 33,33 s, also zwischen zwei Sekundenpunkten.
        final expected = selAt(180 + (i + 1) * 100 / 3);
        expect(
          s.end.difference(expected).inMicroseconds.abs(),
          lessThan(1000),
          reason: '$i',
        );
        if (i > 0) expect(s.start, spans[i - 1].end);
      }
      expect(spans.last.end.isBefore(selAt(790)), isTrue);
    });

    test('Pause und Einschwingzeit danach trennen Phasen', () {
      final sc = SelScenario(seconds: 1200, pauses: const [(600, 660)]);
      final run = buildRun(sc);
      final spans = segmentSpans(
        run: run,
        runStart: selT0,
        until: selAt(1200),
        parameters: _p,
      );
      final blocked = [
        ...run.settling.intervals,
        TimeSpan(start: selAt(600), end: selAt(660)),
      ];
      for (final s in spans) {
        for (final b in blocked) {
          expect(
            s.end.isAfter(b.start) && s.start.isBefore(b.end),
            isFalse,
            reason: '$s überdeckt $b',
          );
        }
      }
      // Die zweite Phase beginnt wieder bei 0 m: das erste Stück nach der
      // Pause beginnt genau am Ende der Einschwingzeit.
      final after = spans.firstWhere((s) => !s.start.isBefore(selAt(660)));
      expect(run.settling.intervals.any((i) => i.end == after.start), isTrue);
    });

    test('Spanne nach PAR-247 trennt; Zählung beginnt danach neu', () {
      final mismatch = TimeSpan(start: selAt(400), end: selAt(420));
      final spans = segmentSpans(
        run: buildRun(steady(600)),
        runStart: selT0,
        until: selAt(780),
        parameters: _p,
        paceMismatch: [mismatch],
      );
      for (final s in spans) {
        expect(
          s.end.isAfter(mismatch.start) && s.start.isBefore(mismatch.end),
          isFalse,
        );
      }
      expect(spans.where((s) => s.start == selAt(420)), hasLength(1));
      // 180..400 s = 660 m: 6 Stücke, Rest 60 m entfällt.
      expect(spans.where((s) => s.end.isBefore(selAt(401))), hasLength(6));
    });

    test('ein Stück wird über seine 100 m und seine Dauer gerechnet', () {
      final e = estimateOf(km(1500));
      for (final s in e.segments) {
        expect(s.speedMetersPerMinute, closeTo(180, 0.5));
      }
    });
  });

  group('Ausreißer (PAR-253)', () {
    test('Grenzen: unter 30 und mehr als 10 Abstand, beide inklusiv', () {
      bool out(double x, double ref) =>
          SegmentVo2maxEstimator.isOutlier(x, ref, _vp);
      expect(out(29.99, 35), isTrue);
      expect(out(30, 35), isFalse);
      expect(out(40, 50), isFalse);
      expect(out(60, 50), isFalse);
      expect(out(39.99, 50), isTrue);
      expect(out(60.01, 50), isTrue);
    });

    test('mit Langzeitwert ist er der Bezugswert, nie der Lauf selbst', () {
      // Alle Stücke liegen bei 55,5; Langzeitwert 45 liegt 10,5 darunter.
      final far = estimateOf(km(5000), longTerm: 45);
      expect(far.reference, 45);
      expect(far.referenceIsLongTerm, isTrue);
      expect(far.kept, isEmpty);
      expect(far.segments.where((s) => s.outlier), isNotEmpty);
      expect(far.result.reason, UnavailableReason.tooFewSegments);

      final near = estimateOf(km(5000), longTerm: 46);
      expect(near.reference, 46);
      expect(near.result.value, closeTo(_steadyValue, 0.05));
    });

    test('ohne Langzeitwert der Median der verwertbaren Stücke', () {
      final e = estimateOf(km(5000));
      final usable = [
        for (final s in e.segments)
          if (s.isUsable) s.vo2max!,
      ]..sort();
      expect(e.reference, medianOf(usable));
      expect(e.referenceIsLongTerm, isFalse);
    });

    test('ein Stück mit falschem Puls (Schätzung um 66) verschiebt den Wert '
        'nicht', () {
      // Stück 11 liegt bei 513,3 bis 546,7 s; dort HF 135 statt 150.
      final sc = km(5000, bpm: (s) => s >= 514 && s <= 546 ? 135 : 150);
      final e = estimateOf(sc);
      final odd = e.segments.where((s) => s.outlier).toList();
      expect(odd, hasLength(1));
      expect(odd.single.vo2max, closeTo(66, 0.5));
      expect(e.result.value, closeTo(_steadyValue, 0.05));
      final all = [
        for (final s in e.segments)
          if (s.isUsable) s.vo2max!,
      ];
      final unfiltered = all.reduce((a, b) => a + b) / all.length;
      expect(unfiltered - _steadyValue, greaterThan(0.15));
    });
  });

  group('nicht verwertbare Stücke (PAR-252)', () {
    final sc = steady(900);

    test('Tempo: 119,9 m/min zu langsam, 120 bleibt (vorläufig)', () {
      final slow = segment(sc, from: 300, seconds: 100 / 119.9 * 60);
      final ok = segment(sc, from: 300, seconds: 50);
      expect(slow.rules, [SegmentRule.tooSlow]);
      expect(ok.rules, isEmpty);
      expect(ok.speedMetersPerMinute, 120);
      expect(ok.limitedSpeed, isTrue);
      expect(
        segment(sc, from: 300, seconds: 100 / 134 * 60).limitedSpeed,
        isFalse,
      );
    });

    test('Pulslücke nach PAR-010 im Stück (Anteil über 5 %)', () {
      int? without(int s, Set<int> gone) => gone.contains(s) ? null : 150;
      // Im 33-s-Stück: ein fehlender Wert bleibt, drei am Stück nicht.
      final one = steady(900, bpm: (s) => without(s, {300}));
      final three = steady(900, bpm: (s) => without(s, {300, 301, 302}));
      expect(segment(one, from: 290, seconds: 33).rules, isEmpty);
      expect(segment(three, from: 290, seconds: 33).rules, [
        SegmentRule.heartRateGaps,
      ]);
    });

    test('kein Puls im Stück: eigener Grund, keine Schätzung', () {
      final s = segment(steady(900, bpm: (s) => null), from: 300, seconds: 33);
      expect(s.rules, [SegmentRule.heartRateUnavailable]);
      expect(s.vo2max, isNull);
      expect(s.relativeLoad, isNull);
    });

    test('GPS-Lücke über 10 s im Stück', () {
      final gap = steady(
        900,
        dropPositions: {for (var s = 476; s <= 485; s++) s},
      );
      expect(segment(gap, from: 470, seconds: 33).rules, [SegmentRule.gpsGap]);
    });

    test('GPS-Median über 10 m; genau 10 bleibt', () {
      expect(
        segment(
          steady(900, accuracy: (s) => 10.5),
          from: 300,
          seconds: 33,
        ).rules,
        [SegmentRule.gpsMedianAccuracy],
      );
      final ok = segment(
        steady(900, accuracy: (s) => 10),
        from: 300,
        seconds: 33,
      );
      expect(ok.rules, isEmpty);
      expect(ok.gpsMedianAccuracyMeters, 10);
    });

    test('Beginn ab Minute 60; 59:59 bleibt', () {
      expect(
        segment(
          sc,
          from: 300,
          seconds: 33,
          sinceStart: const Duration(minutes: 60),
        ).rules,
        [SegmentRule.lateRun],
      );
      expect(
        segment(
          sc,
          from: 300,
          seconds: 33,
          sinceStart: const Duration(minutes: 59, seconds: 59),
        ).rules,
        isEmpty,
      );
    });

    test('r nicht größer 0', () {
      final s = segment(steady(900, bpm: (s) => 60), from: 300, seconds: 33);
      expect(s.rules, [SegmentRule.loadNotPositive]);
      expect(s.vo2max, isNull);
    });

    test('Schätzung über 90 und unter 25 (PAR-032)', () {
      final high = segment(
        steady(900, bpm: (s) => 100),
        from: 300,
        seconds: 33,
      );
      expect(high.vo2max, greaterThan(90));
      expect(high.rules, [SegmentRule.implausible]);
      // HFmax 160, HFRuhe 60, 120 m/min, HF 175: r 1,15, Schätzung 24,4.
      const narrow = HeartRateBasis(maxBpm: 160, restingBpm: 60);
      final low = segment(
        steady(900, bpm: (s) => 175),
        from: 300,
        seconds: 50,
        basis: narrow,
      );
      expect(low.vo2max, lessThan(25));
      expect(low.rules, [SegmentRule.implausible]);
    });
  });

  group('Stufen (PAR-254)', () {
    QualityTier tier(int n, double? se, {bool capped = false}) =>
        SegmentVo2maxEstimator.tierOf(
          segments: n,
          standardError: se,
          capped: capped,
          p: _vp,
        );

    test('Grenzen der Stückzahl und des Standardfehlers', () {
      expect(tier(9, 0.1), QualityTier.notDeterminable);
      expect(tier(10, 0.1), QualityTier.preliminary);
      expect(tier(24, 0.1), QualityTier.preliminary);
      expect(tier(25, 0.1), QualityTier.sufficient);
      expect(tier(39, 0.1), QualityTier.sufficient);
      expect(tier(40, 0.5), QualityTier.good);
      expect(tier(40, 0.51), QualityTier.sufficient);
      expect(tier(40, 0.1, capped: true), QualityTier.preliminary);
      expect(tier(9, 0.1, capped: true), QualityTier.notDeterminable);
    });

    test('9 Stücke: nicht bestimmbar mit eigenem Grund; 10: vorläufig', () {
      final nine = estimateOf(km(950));
      expect(nine.kept, hasLength(9));
      expect(nine.result.value, isNull);
      expect(nine.result.reason, UnavailableReason.tooFewSegments);
      final ten = estimateOf(km(1050));
      expect(ten.kept, hasLength(10));
      expect(ten.tier, QualityTier.preliminary);
    });

    test('Standardfehler ist s/√n mit Stichproben-Standardabweichung', () {
      final e = estimateOf(
        steady(1500, speed: (s) => ((s - 1) ~/ 50).isEven ? 3.3 : 2.7),
      );
      final xs = [for (final s in e.kept) s.vo2max!];
      final m = xs.reduce((a, b) => a + b) / xs.length;
      final sd = math.sqrt(
        xs.fold<double>(0, (a, x) => a + (x - m) * (x - m)) / (xs.length - 1),
      );
      expect(e.result.value, closeTo(m, 1e-9));
      expect(e.standardError, closeTo(sd / math.sqrt(xs.length), 1e-9));
    });

    test('Obergrenze bei geschätzter HFmax', () {
      final e = estimateOf(
        km(5000),
        basis: const HeartRateBasis(
          maxBpm: 190,
          restingBpm: 60,
          maxIsEstimated: true,
        ),
      );
      expect(e.tier, QualityTier.preliminary);
      expect(e.maxIsEstimated, isTrue);
    });

    test('Obergrenze, wenn mehr als die Hälfte 120–134 m/min hat', () {
      bool capped(int kept, int limited) => SegmentVo2maxEstimator.isCapped(
        maxIsEstimated: false,
        treadmill: false,
        kept: kept,
        limitedSpeed: limited,
      );
      expect(capped(40, 20), isFalse);
      expect(capped(40, 21), isTrue);
      expect(capped(41, 20), isFalse);
      expect(capped(41, 21), isTrue);
      expect(
        SegmentVo2maxEstimator.isCapped(
          maxIsEstimated: false,
          treadmill: true,
          kept: 40,
          limitedSpeed: 0,
        ),
        isTrue,
      );
      // Ganzer Lauf bei 2,1 m/s = 126 m/min.
      final slow = estimateOf(steady(2400, speed: (s) => 2.1));
      expect(slow.kept.length, greaterThanOrEqualTo(40));
      expect(slow.kept.every((s) => s.limitedSpeed), isTrue);
      expect(slow.tier, QualityTier.preliminary);
    });
  });

  group('kein Wert (FR-0068, FR-0221)', () {
    test('ohne Herzfrequenzreserve der bisherige Grund, keine Stücke', () {
      final e = estimateOf(
        km(5000),
        basis: const HeartRateBasis(restingBpm: 60),
      );
      expect(e.result.reason, UnavailableReason.missingMaxHeartRate);
      expect(e.segments, isEmpty);
      expect(e.reference, isNull);
    });

    test('ohne Puls: noHeartRate', () {
      final e = estimateOf(km(5000, bpm: (s) => null));
      expect(e.segments, isNotEmpty);
      expect(e.result.reason, UnavailableReason.noHeartRate);
    });

    test('ohne Daten (andere Sportart): keine Stücke, kein Wert', () {
      final e = _est.estimate(
        run: null,
        basis: selBasis,
        p: _p,
        calculatedAt: selAt(600),
        runStart: selT0,
        runEnd: selAt(600),
      );
      expect(e.segments, isEmpty);
      expect(e.result.value, isNull);
      // Grund wie vor den Stücken (FR-0221).
      expect(e.result.reason, UnavailableReason.noValidSection);
    });
  });
}
