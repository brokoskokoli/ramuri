import 'package:core/core.dart';
import 'package:test/test.dart';

import '../fitness/section_support.dart';

const _p = FitnessParameters.v6();
const _estimator = SegmentVo2maxEstimator();

Vo2maxRunEstimate _estimate(SelScenario sc, {double? longTerm}) =>
    _estimator.estimate(
      run: buildRun(sc),
      basis: selBasis,
      p: _p,
      calculatedAt: selAt(sc.seconds),
      runStart: selT0,
      runEnd: selAt(sc.seconds),
      longTermVo2max: longTerm,
    );

ComputedValue _valueOf(Vo2maxRunEstimate e) => toComputedValue(
  key: vo2maxRunValueKey,
  unit: vo2maxUnit,
  value: e.result,
  computedAt: selT0,
  sections: segmentRowsOf(e),
);

void main() {
  // 1700 s bei 3 m/s und HF 150 (Schätzung 55,5 je Stück), darin: Stück 10
  // mit HF 135 (Schätzung um 66, Ausreißer), Stück 20 ohne Puls, Stück 30 mit
  // HF 100 (Schätzung über 90, PAR-032), ab Sekunde 1600 langsam (2,1 m/s,
  // 126 m/min, nur eingeschränkt) mit HF 123 (Schätzung um 55,5).
  bool inPiece(int s, int k) =>
      s >= 180 + k * 100 / 3 && s < 180 + (k + 1) * 100 / 3;
  final scenario = steady(
    1700,
    speed: (s) => s > 1600 ? 2.1 : 3.0,
    bpm: (s) => inPiece(s, 30)
        ? 100
        : inPiece(s, 20)
        ? null
        : inPiece(s, 10)
        ? 135
        : s > 1600
        ? 123
        : 150,
  );
  final estimate = _estimate(scenario);
  final rows = segmentRowsOf(estimate);

  test('je Stück eine Zeile, danach die Art des Bezugswerts', () {
    expect(rows, hasLength(estimate.segments.length + 1));
    for (final (i, s) in estimate.segments.indexed) {
      expect(rows[i].start, s.from);
      expect(rows[i].end, s.to);
      expect(rows[i].lateFactor, 1);
      expect(rows[i].weight, 1);
      expect(isSegmentReferenceRow(rows[i]), isFalse);
      expect(rows[i].estimate, s.vo2max);
      expect(rows[i].oxygenDemand, s.oxygenDemand);
      expect(rows[i].gpsMedianAccuracyMeters, s.gpsMedianAccuracyMeters);
    }
    final ref = rows.last;
    expect(isSegmentReferenceRow(ref), isTrue);
    expect(ref.reasons, [segmentReferenceMedianReason]);
    // Nur die Art, keine Zahl (SEC-0004).
    expect(estimate.reference, isNotNull);
    expect(ref.estimate, isNull);
    expect(ref.oxygenDemand, isNull);
    expect(ref.weight, 0);
    expect(ref.start, selT0);
    expect(ref.end, selT0);
  });

  test('Status und Gründe: behalten, eingeschränkt, Ausreißer, nicht '
      'verwertbar', () {
    final byKind = <String, ValueSection>{};
    for (final (i, s) in estimate.segments.indexed) {
      final r = rows[i];
      if (s.outlier) {
        byKind['outlier'] = r;
      } else if (s.rules.contains(SegmentRule.implausible)) {
        byKind['implausible'] = r;
      } else if (s.rules.contains(SegmentRule.heartRateUnavailable)) {
        byKind['noHr'] = r;
      } else if (s.isKept && s.limitedSpeed) {
        byKind['limited'] = r;
      } else if (s.isKept) {
        byKind['kept'] = r;
      }
    }
    expect(
      byKind.keys,
      containsAll(['outlier', 'implausible', 'noHr', 'limited', 'kept']),
    );
    expect(byKind['kept']!.status, SectionStatus.eligible);
    expect(byKind['kept']!.reasons, isEmpty);
    expect(byKind['limited']!.status, SectionStatus.provisional);
    expect(byKind['limited']!.reasons, [segmentLimitedSpeedReason]);
    final outlier = byKind['outlier']!;
    expect(outlier.status, SectionStatus.rejected);
    expect(outlier.reasons, [segmentOutlierReason]);
    expect(outlier.estimate, closeTo(66, 1));
    expect(outlier.weight, 1);
    expect(byKind['implausible']!.discard, EstimateDiscard.implausible);
    expect(byKind['implausible']!.reasons, isNot(contains('implausible')));
    expect(byKind['noHr']!.reasons, contains('heartRateUnavailable'));
    expect(byKind['noHr']!.estimate, isNull);
  });

  test('Zusammenfassung aus den gespeicherten Zeilen', () {
    final v = _valueOf(estimate);
    final s = Vo2maxSegmentSummary.of(v)!;
    expect(s.total, estimate.segments.length);
    expect(s.kept, estimate.kept.length);
    expect(s.outliers, 1);
    expect(s.unusable, s.total - s.kept - s.outliers);
    expect(s.unusableByRule[SegmentRule.heartRateUnavailable], 1);
    expect(s.unusableByRule.values.fold<int>(0, (a, b) => a + b), s.unusable);
    expect(s.referenceIsLongTerm, isFalse);
    expect(s.mean, closeTo(estimate.result.value!, 1e-9));
    expect(s.standardError, closeTo(estimate.standardError!, 1e-9));
  });

  test('Bezugswert Langzeitwert: nur die Art wird gespeichert', () {
    final e = _estimate(scenario, longTerm: 54);
    final v = _valueOf(e);
    final s = Vo2maxSegmentSummary.of(v)!;
    expect(s.referenceIsLongTerm, isTrue);
    expect(v.sections.last.reasons, [segmentReferenceLongTermReason]);
    expect(v.sections.last.estimate, isNull);
  });

  test('ohne Basis: keine Zeilen, kein Bezugswert', () {
    final e = _estimator.estimate(
      run: buildRun(scenario),
      basis: const HeartRateBasis(),
      p: _p,
      calculatedAt: selAt(scenario.seconds),
      runStart: selT0,
      runEnd: selAt(scenario.seconds),
    );
    expect(segmentRowsOf(e), isEmpty);
    final s = Vo2maxSegmentSummary.of(_valueOf(e))!;
    expect(s.total, 0);
    expect(s.referenceIsLongTerm, isNull);
    expect(s.mean, isNull);
  });

  test('Werte bis Parameterversion 5 (andere Methode) haben keine '
      'Zusammenfassung', () {
    final old = ComputedValue(
      key: vo2maxRunValueKey,
      value: 50,
      unit: vo2maxUnit,
      computedAt: selT0,
      measurementCount: 1,
      sources: const [],
      method: 'vo2max-acsm-hrr',
      methodVersion: 1,
      parameterVersion: 5,
      quality: ValueQuality.provisional,
    );
    expect(Vo2maxSegmentSummary.of(old), isNull);
  });
}
