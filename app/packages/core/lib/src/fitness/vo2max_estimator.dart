import 'dart:math' as math;

import '../preprocessing/movement_time_processor.dart';
import '../preprocessing/run_preprocessor.dart';
import '../recording/belt_track.dart';
import 'algorithm_variant.dart';
import 'fitness_parameters.dart';
import 'fitness_result.dart';
import 'heart_rate_basis.dart';
import 'heart_rate_reserve.dart';
import 'vo2max_segments.dart';

/// Kennung und Version des VO₂max-Schätzers (ADR-0004 P.3). Kategorie B
/// (Heuristik): Die Formeln sind etabliert, Stücke, Ausreißerfilter und
/// Stufen sind eigene Wahl (NFR-0002).
const String vo2maxSegmentsMethod = 'vo2max-segments';
const int vo2maxSegmentsMethodVersion = 1;

/// Ergebnis eines Laufs: Wert oder „nicht bestimmbar“ mit Grund (FR-0053),
/// dazu die Stücke für Speicherung und Erklärung.
class Vo2maxRunEstimate {
  Vo2maxRunEstimate({
    required this.result,
    required List<Vo2maxSegment> segments,
    required this.reference,
    required this.referenceIsLongTerm,
    required this.standardError,
    required this.maxIsEstimated,
  }) : segments = List.unmodifiable(segments);

  /// Wert mit Stufe, Methode, Methodenversion und Parameterversion.
  final AdvancedFitnessValue<double> result;

  /// Alle Stücke in Zeitreihenfolge, auch die nicht verwertbaren und die
  /// Ausreißer.
  final List<Vo2maxSegment> segments;

  /// Stücke, die in den Laufwert eingehen.
  List<Vo2maxSegment> get kept => [
    for (final s in segments)
      if (s.isKept) s,
  ];

  /// PAR-253: Bezugswert des Ausreißerfilters; `null`, wenn es keinen gab
  /// (kein Stück, kein verwertbares Stück ohne Langzeitwert, oder die Basis
  /// fehlt).
  final double? reference;

  /// Der Bezugswert ist der Langzeitwert vor dem Lauf, sonst der Median der
  /// verwertbaren Stücke.
  final bool referenceIsLongTerm;

  /// PAR-254: Standardfehler des Mittels; `null` unter zwei behaltenen
  /// Stücken.
  final double? standardError;

  /// HFmax war eine Schätzung (OQ-0012).
  final bool maxIsEstimated;

  QualityTier get tier => result.metadata.tier;
}

/// Familie VO₂max-Schätzer (FR-0066). Weitere Verfahren kommen als weitere
/// Varianten (NFR-0005).
abstract class Vo2maxEstimator extends AlgorithmVariant {
  const Vo2maxEstimator();

  /// Schätzt die VO₂max eines Laufs. [run] ist die Fitnesssicht der
  /// Vorverarbeitung (Puls nach PAR-248), `null` ohne verwertbare Daten (Lauf
  /// ohne Dauer, andere Sportart). [paceMismatch] sind die Spannen nach
  /// PAR-247, [belt] die Bandspur eines Laufbandlaufs (FR-0196),
  /// [longTermVo2max] der Langzeitwert, der vor [runStart] galt (FR-0079; nie
  /// dieser Lauf). [calculatedAt] kommt von außen (keine Uhr).
  Vo2maxRunEstimate estimate({
    required RunPreprocessing? run,
    required HeartRateBasis basis,
    required FitnessParameters p,
    required DateTime calculatedAt,
    required DateTime runStart,
    required DateTime runEnd,
    List<TimeSpan> paceMismatch = const [],
    BeltTrack? belt,
    double? longTermVo2max,
    Set<String> dataSources = const {},
  });
}

/// VO₂max aus 100-m-Stücken (FR-0076): ACSM-Laufformel und Hochrechnung über
/// die Herzfrequenzreserve je Stück (FR-0069, FR-0071), grobe Ausreißer gegen
/// einen Bezugswert verwerfen (PAR-253), Mittel der übrigen, Stufe nach
/// Stückzahl und Standardfehler (PAR-254).
class SegmentVo2maxEstimator extends Vo2maxEstimator {
  const SegmentVo2maxEstimator({this.reserve = const HeartRateReserve()});

  /// Verfahren für die Prüfung der Basis (PAR-018, PAR-019).
  final HeartRateReserveModel reserve;

  @override
  String get method => vo2maxSegmentsMethod;
  @override
  int get methodVersion => vo2maxSegmentsMethodVersion;
  @override
  AlgorithmCategory get category => AlgorithmCategory.heuristic;

  /// PAR-253: Ausreißer, wenn unter der Untergrenze oder weiter als der
  /// größte Abstand vom Bezugswert (beide Grenzen gehören noch dazu).
  static bool isOutlier(
    double estimate,
    double reference,
    Vo2maxParameters p,
  ) =>
      estimate < p.outlierFloor ||
      (estimate - reference).abs() > p.outlierMaxDistance;

  /// PAR-254: höchstens „vorläufig“ bei HFmax aus der Altersformel, im
  /// Laufbandmodus (FR-0196) oder wenn mehr als die Hälfte der [kept]
  /// behaltenen Stücke im Tempo nach PAR-031 liegt ([limitedSpeed]).
  static bool isCapped({
    required bool maxIsEstimated,
    required bool treadmill,
    required int kept,
    required int limitedSpeed,
  }) => maxIsEstimated || treadmill || limitedSpeed * 2 > kept;

  /// PAR-254: Stufe aus [segments] behaltenen Stücken und dem Standardfehler
  /// [standardError]; [capped] begrenzt auf „vorläufig“.
  static QualityTier tierOf({
    required int segments,
    required double? standardError,
    required bool capped,
    required Vo2maxParameters p,
  }) {
    if (segments < p.preliminaryMinSegments) return QualityTier.notDeterminable;
    if (capped || segments < p.sufficientMinSegments) {
      return QualityTier.preliminary;
    }
    if (segments >= p.goodMinSegments &&
        standardError != null &&
        standardError <= p.goodMaxStandardError) {
      return QualityTier.good;
    }
    return QualityTier.sufficient;
  }

  @override
  Vo2maxRunEstimate estimate({
    required RunPreprocessing? run,
    required HeartRateBasis basis,
    required FitnessParameters p,
    required DateTime calculatedAt,
    required DateTime runStart,
    required DateTime runEnd,
    List<TimeSpan> paceMismatch = const [],
    BeltTrack? belt,
    double? longTermVo2max,
    Set<String> dataSources = const {},
  }) {
    if (run != null && run.parameterVersion != p.parameterVersion) {
      throw ArgumentError(
        'Parameterversionen weichen ab: Vorverarbeitung '
        '${run.parameterVersion}, Fitness ${p.parameterVersion}',
      );
    }
    final vp = p.vo2max;
    AdvancedFitnessValue<double> make(
      QualityTier tier, {
      double? value,
      UnavailableReason? reason,
      int measurements = 0,
    }) => AdvancedFitnessValue<double>(
      value: value,
      reason: reason,
      metadata: FitnessValueMetadata(
        calculatedAt: calculatedAt,
        dataFrom: runStart,
        dataTo: runEnd,
        usableMeasurements: measurements,
        dataSources: dataSources,
        method: method,
        methodVersion: methodVersion,
        parameterVersion: p.parameterVersion,
        tier: tier,
      ),
    );

    // FR-0068, OQ-0012, PAR-018, PAR-019: fehlende Basis, kein Wert.
    final basisReason = reserve.check(basis, p);
    if (basisReason != null) {
      return Vo2maxRunEstimate(
        result: make(QualityTier.notDeterminable, reason: basisReason),
        segments: const [],
        reference: null,
        referenceIsLongTerm: false,
        standardError: null,
        maxIsEstimated: basis.maxIsEstimated,
      );
    }

    // Ohne auswertbaren Lauf (andere Sportart, FR-0221) der Grund wie vor
    // den Stücken.
    if (run == null) {
      return Vo2maxRunEstimate(
        result: make(
          QualityTier.notDeterminable,
          reason: UnavailableReason.noValidSection,
        ),
        segments: const [],
        reference: null,
        referenceIsLongTerm: false,
        standardError: null,
        maxIsEstimated: basis.maxIsEstimated,
      );
    }
    var segments = !runEnd.isAfter(runStart)
        ? <Vo2maxSegment>[]
        : [
            for (final span in segmentSpans(
              run: run,
              runStart: runStart,
              until: runEnd,
              parameters: p,
              belt: belt,
              paceMismatch: paceMismatch,
            ))
              evaluateSegment(
                span: span,
                run: run,
                basis: basis,
                runStart: runStart,
                parameters: p,
                belt: belt,
              ),
          ];

    // PAR-253: Bezugswert nie aus diesem Lauf, außer dem Median seiner Stücke
    // ohne Langzeitwert.
    final usable = [
      for (final s in segments)
        if (s.isUsable) s.vo2max!,
    ];
    final reference = segments.isEmpty
        ? null
        : longTermVo2max ?? (usable.isEmpty ? null : medianOf(usable));
    if (reference != null) {
      segments = [
        for (final s in segments)
          s.isUsable && isOutlier(s.vo2max!, reference, vp) ? s.asOutlier() : s,
      ];
    }
    final kept = [
      for (final s in segments)
        if (s.isKept) s,
    ];
    final values = [for (final s in kept) s.vo2max!];
    final n = values.length;
    final mean = n == 0 ? null : values.reduce((a, b) => a + b) / n;
    double? standardError;
    if (n >= 2) {
      final ss = values.fold<double>(0, (a, x) => a + (x - mean!) * (x - mean));
      standardError = math.sqrt(ss / (n - 1)) / math.sqrt(n);
    }
    final capped = isCapped(
      maxIsEstimated: basis.maxIsEstimated,
      treadmill: belt != null,
      kept: n,
      limitedSpeed: kept.where((s) => s.limitedSpeed).length,
    );
    final tier = tierOf(
      segments: n,
      standardError: standardError,
      capped: capped,
      p: vp,
    );
    final AdvancedFitnessValue<double> result;
    if (tier == QualityTier.notDeterminable) {
      final noHeartRate =
          segments.isNotEmpty &&
          segments.every(
            (s) => s.rules.contains(SegmentRule.heartRateUnavailable),
          );
      result = make(
        tier,
        reason: noHeartRate
            ? UnavailableReason.noHeartRate
            : UnavailableReason.tooFewSegments,
      );
    } else {
      result = make(tier, value: mean, measurements: n);
    }
    return Vo2maxRunEstimate(
      result: result,
      segments: segments,
      reference: reference,
      referenceIsLongTerm: longTermVo2max != null,
      standardError: standardError,
      maxIsEstimated: basis.maxIsEstimated,
    );
  }
}

const vo2maxEstimatorFamily = AlgorithmFamily<Vo2maxEstimator>(
  'vo2max-estimator',
);
