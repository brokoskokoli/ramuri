import 'dart:math' as math;

import '../../ports/storage_values.dart';
import '../fitness/vo2max_estimator.dart';
import '../fitness/vo2max_segments.dart';
import '../fitness/vo2max_section_types.dart';

/// Gespeicherte Gründe der Stückzeilen neben den Namen von [SegmentRule].
const String segmentOutlierReason = 'outlier';
const String segmentLimitedSpeedReason = 'limitedSpeed';

/// Gründe der Zeile mit der Art des Bezugswerts (PAR-253): Langzeitwert vor
/// dem Lauf bzw. Median der verwertbaren Stücke. Die Zahl selbst wird nicht
/// gespeichert: Der Langzeitwert stammt aus früheren Läufen, und nach dem
/// Löschen eines Laufs darf kein Wert von ihm in anderen Läufen bleiben
/// (SEC-0004); der Median folgt aus den Zeilen.
const String segmentReferenceLongTermReason = 'referenceLongTerm';
const String segmentReferenceMedianReason = 'referenceMedian';

/// Die EINE Stelle, die die Stücke eines Laufs in die Speicherform wandelt
/// (PAR-252, PAR-253): je Stück eine Zeile in Zeitreihenfolge, danach, wenn es
/// einen Bezugswert gab, eine Zeile mit seiner Art ([isSegmentReferenceRow]).
///
/// Stückzeile: Gewicht 1 und Spätfaktor 1 für jedes Stück; ob es einging,
/// sagt der Status.
/// Behalten: Status `eligible`, bei 120–134 m/min `provisional` mit Grund
/// `limitedSpeed`. Ausreißer: `rejected` mit Grund `outlier`, Schätzung bleibt.
/// Nicht verwertbar: `rejected` mit den Namen der Regeln; eine unplausible
/// Schätzung (PAR-032) steht in `discard`.
///
/// Bezugswertzeile: Zeitraum = Laufbeginn (Dauer 0), Gewicht 0, `rejected`,
/// Grund [segmentReferenceLongTermReason] bzw. [segmentReferenceMedianReason],
/// ohne Schätzung.
List<ValueSection> segmentRowsOf(Vo2maxRunEstimate estimate) {
  final from = estimate.result.metadata.dataFrom;
  return [
    for (final s in estimate.segments) _rowOf(s),
    if (estimate.reference != null)
      ValueSection(
        start: from,
        end: from,
        weight: 0,
        lateFactor: 1,
        status: SectionStatus.rejected,
        reasons: [
          estimate.referenceIsLongTerm
              ? segmentReferenceLongTermReason
              : segmentReferenceMedianReason,
        ],
      ),
  ];
}

/// `true` für die Zeile mit der Art des Bezugswerts (keine Stückzeile).
bool isSegmentReferenceRow(ValueSection row) =>
    row.end == row.start &&
    (row.reasons.contains(segmentReferenceLongTermReason) ||
        row.reasons.contains(segmentReferenceMedianReason));

ValueSection _rowOf(Vo2maxSegment s) {
  final implausible = s.rules.contains(SegmentRule.implausible);
  final max = s.vo2max;
  return ValueSection(
    start: s.from,
    end: s.to,
    weight: 1,
    lateFactor: 1,
    status: !s.isKept
        ? SectionStatus.rejected
        : s.limitedSpeed
        ? SectionStatus.provisional
        : SectionStatus.eligible,
    reasons: [
      for (final r in s.rules)
        if (r != SegmentRule.implausible) r.name,
      if (s.outlier) segmentOutlierReason,
      if (s.isKept && s.limitedSpeed) segmentLimitedSpeedReason,
    ],
    gpsMedianAccuracyMeters: s.gpsMedianAccuracyMeters,
    discard: implausible ? EstimateDiscard.implausible : null,
    oxygenDemand: s.oxygenDemand.isFinite ? s.oxygenDemand : null,
    estimate: max != null && max.isFinite ? max : null,
  );
}

/// Zusammenfassung der Stücke eines gespeicherten VO₂max-Laufwerts für die
/// Erklärung (FR-0059): Anzahl, davon verwendet, Ausreißer, nicht verwertbar
/// nach Grund, Art des Bezugswerts, Mittel und Standardfehler.
class Vo2maxSegmentSummary {
  Vo2maxSegmentSummary._({
    required this.total,
    required this.kept,
    required this.outliers,
    required this.unusable,
    required Map<SegmentRule, int> unusableByRule,
    required this.referenceIsLongTerm,
    required this.mean,
    required this.standardError,
  }) : unusableByRule = Map.unmodifiable(unusableByRule);

  /// `null`, wenn [v] nicht mit diesem Verfahren gerechnet wurde (etwa ein
  /// gespeicherter Wert bis Parameterversion 5).
  static Vo2maxSegmentSummary? of(ComputedValue v) {
    if (v.method != vo2maxSegmentsMethod) return null;
    final rules = SegmentRule.values.asNameMap();
    var total = 0;
    var outliers = 0;
    var unusable = 0;
    final byRule = <SegmentRule, int>{};
    final keptValues = <double>[];
    bool? longTerm;
    for (final row in v.sections) {
      if (isSegmentReferenceRow(row)) {
        longTerm = row.reasons.contains(segmentReferenceLongTermReason);
        continue;
      }
      total++;
      if (row.reasons.contains(segmentOutlierReason)) {
        outliers++;
      } else if (row.status != SectionStatus.rejected) {
        if (row.estimate case final e?) keptValues.add(e);
      } else {
        unusable++;
        // Je Stück der erste Grund in der Reihenfolge von PAR-252.
        final found = {
          for (final name in row.reasons) ?rules[name],
          if (row.discard == EstimateDiscard.implausible)
            SegmentRule.implausible,
        };
        for (final r in SegmentRule.values) {
          if (found.contains(r)) {
            byRule[r] = (byRule[r] ?? 0) + 1;
            break;
          }
        }
      }
    }
    final n = keptValues.length;
    final mean = n == 0 ? null : keptValues.reduce((a, b) => a + b) / n;
    double? se;
    if (n >= 2) {
      final ss = keptValues.fold<double>(
        0,
        (a, x) => a + (x - mean!) * (x - mean),
      );
      se = math.sqrt(ss / (n - 1) / n);
    }
    return Vo2maxSegmentSummary._(
      total: total,
      kept: n,
      outliers: outliers,
      unusable: unusable,
      unusableByRule: {for (final r in SegmentRule.values) r: ?byRule[r]},
      referenceIsLongTerm: longTerm,
      mean: mean,
      standardError: se,
    );
  }

  /// Alle Stücke des Laufs.
  final int total;

  /// Behaltene Stücke (gehen in den Wert ein).
  final int kept;

  /// Verwertbare Stücke, die als Ausreißer verworfen wurden (PAR-253).
  final int outliers;

  /// Nicht verwertbare Stücke (PAR-252).
  final int unusable;

  /// Nicht verwertbare Stücke je erstem Grund, in der Reihenfolge von
  /// [SegmentRule]; ein Stück mit nur unbekannten Gründen zählt in [unusable],
  /// aber hier nicht.
  final Map<SegmentRule, int> unusableByRule;

  /// `true`: Langzeitwert vor dem Lauf, `false`: Median der Stücke, `null`
  /// ohne Bezugswert.
  final bool? referenceIsLongTerm;

  /// Mittel der behaltenen Stücke; `null` ohne behaltenes Stück.
  final double? mean;

  /// Standardfehler des Mittels (PAR-254); `null` unter zwei Stücken.
  final double? standardError;
}
