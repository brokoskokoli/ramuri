import '../../ports/storage_runs.dart';
import '../../ports/storage_values.dart';
import '../fitness/banister_trimp.dart';
import '../fitness/edwards_trimp.dart' show LoadModel, TrimpResult;
import '../fitness/fitness_parameters.dart';
import '../fitness/fitness_result.dart';
import '../fitness/heart_rate_basis.dart';
import '../fitness/heart_rate_reserve.dart';
import '../fitness/load_profile.dart';
import '../fitness/reserve_zones.dart';
import '../preprocessing/heart_rate_processor.dart';
import '../preprocessing/run_preprocessor.dart';
import 'run_analysis.dart' show snapshotOf;

/// Zonenzeiten und Trainingsbelastung eines Laufs als Laufwerte (Entscheidung
/// 2026-11-06, FR-0061, OQ-0065 „alte Läufe behalten ihre Zonenzeiten“). Sie
/// werden einmal nach dem Lauf mit den Zonengrenzen und der Herzfrequenzbasis
/// zum Laufende gerechnet und gespeichert. Die Neuberechnung nach einer
/// Profil- oder Zonenänderung (WP09) fasst sie NICHT an (L11).

/// Wertschlüssel der Zeit in Zone [zone] (1 bis [zoneValueCount]).
String zoneTimeValueKey(int zone) => 'zone_time_$zone';

/// Zeit unter Zone 1.
const String zoneBelowValueKey = 'zone_time_below_1';

/// Edwards-TRIMP-Punkte. TRIMP rechnet mit festen Anteilen an HFmax, nicht mit
/// den Zonengrenzen des Editors; aus den Zonenzeiten ist er nicht ableitbar.
const String trimpRunValueKey = 'trimp_run';

const int zoneValueCount = 5;
const String secondsUnit = 's';
const String pointsUnit = 'points';

/// Alle Schlüssel dieser Werte (für die gebündelte Abfrage).
final Set<String> runLoadValueKeys = Set.unmodifiable({
  for (var z = 1; z <= zoneValueCount; z++) zoneTimeValueKey(z),
  zoneBelowValueKey,
  trimpRunValueKey,
});

/// Rechnet die Laufwerte für Zonen und TRIMP nach einem Lauf. Fehlt ein
/// Ergebnis (Basis oder Daten), steht jeder Wert ohne Zahl mit
/// [ComputedValue.unavailableReason], nie 0. [pre] ist `null` bei einem Lauf
/// ohne Dauer. [fitness] trägt die Zonengrenzen zum Laufende, [basis] die
/// Herzfrequenzbasis (wird als Schnappschuss an jeden Wert geschrieben).
/// [loadProfile] ist das aufgelöste Belastungsprofil (FR-0197). Ist es nicht
/// anwendbar, steht der TRIMP „nicht verfügbar“ mit Grund, nie mit einem
/// anderen Modell gerechnet (kein stiller Wechsel); sonst rechnet
/// [buildRunTrimpValue] ihn. [preprocessingVersion] ist die Kettenversion der
/// Vorverarbeitung an jedem Wert (ADR-0004).
/// [trimpHeartRate]: Puls für den TRIMP (Fitnesssicht nach PAR-247 und
/// PAR-248, [RunAnalysis.fitnessHeartRate]); ohne Angabe der aus [pre].
/// Zonenzeiten nehmen immer den Puls aus [pre]. [zones] und [reserve] sind
/// die aktiven Varianten von `reserveZonesFamily` und
/// `heartRateReserveFamily` (ADR-0004, NFR-0005); [reserve] liefert den
/// Grund, wenn Banister an der Reserve scheitert. Die Neuberechnung ruft
/// diese Funktion nicht auf: sie rechnet nur den TRIMP
/// ([buildRunTrimpValue]), Zonenzeiten nie (L11).
List<ComputedValue> buildRunLoadValues({
  required StoredRun run,
  required RunPreprocessing? pre,
  required HeartRateBasis basis,
  required FitnessParameters fitness,
  required Set<String> sources,
  required DateTime computedAt,
  required String preprocessingVersion,
  required LoadProfileResolution loadProfile,
  required ReserveZoneModel zones,
  required HeartRateReserveModel reserve,
  HeartRateResult? trimpHeartRate,
}) {
  final snapshot = snapshotOf(basis);
  final sorted = (sources.toList()..sort());
  final LoadModel? model = loadProfile.model;
  final FitnessResult<ReserveZoneTimes> zoneTimes = pre == null
      ? _unavailable(
          UnavailableReason.noMovingTime,
          zones.method,
          zones.methodVersion,
          fitness,
          basis,
        )
      : zones.timeInZones(
          basis: basis,
          heartRate: pre.heartRate,
          movement: pre.movement,
          p: fitness,
        );
  final count = pre?.heartRate.acceptedValues.length ?? 0;
  double seconds(int micros) => micros / Duration.microsecondsPerSecond;
  final z = zoneTimes is FitnessAvailable<ReserveZoneTimes>
      ? zoneTimes.value
      : null;
  ComputedValue zoneValue(String key, double? value) => _makeValue(
    run: run,
    key: key,
    unit: secondsUnit,
    result: zoneTimes,
    value: value,
    measurements: count,
    snapshot: snapshot,
    sources: sorted,
    computedAt: computedAt,
    preprocessingVersion: preprocessingVersion,
  );
  return [
    for (var i = 0; i < zoneValueCount; i++)
      zoneValue(
        zoneTimeValueKey(i + 1),
        z == null ? null : seconds(z.zoneMicros[i]),
      ),
    zoneValue(
      zoneBelowValueKey,
      z == null ? null : seconds(z.belowZone1Micros),
    ),
    if (model == null)
      _makeValue(
        run: run,
        key: trimpRunValueKey,
        unit: pointsUnit,
        result: _unavailable<TrimpResult>(
          switch (loadProfile.issues) {
            final i when i.contains(LoadProfileIssue.missingRestingHeartRate) =>
              UnavailableReason.missingRestingHeartRate,
            final i when i.contains(LoadProfileIssue.missingCoefficients) =>
              UnavailableReason.missingLoadCoefficients,
            // Ruhepuls und Angabe da, aber die Reserve unbrauchbar: der Grund
            // des Reservemodells (fehlende HFmax, PAR-018, PAR-019).
            _ =>
              reserve.check(basis, fitness) ??
                  UnavailableReason.reserveTooSmall,
          },
          BanisterTrimp.methodIdUnresolved,
          1,
          fitness,
          basis,
        ),
        measurements: count,
        snapshot: snapshot,
        sources: sorted,
        computedAt: computedAt,
        preprocessingVersion: preprocessingVersion,
      )
    else
      buildRunTrimpValue(
        run: run,
        pre: pre,
        basis: basis,
        fitness: fitness,
        sources: sources,
        computedAt: computedAt,
        preprocessingVersion: preprocessingVersion,
        model: model,
        trimpHeartRate: trimpHeartRate,
      ),
  ];
}

/// Der Laufwert [trimpRunValueKey] mit dem anwendbaren Lastmodell [model]
/// (FR-0197), ohne Zonenzeiten. Ohne Bewegungszeit ([pre] `null`) steht er
/// „nicht verfügbar“ (`noMovingTime`) mit Methode und Version von [model],
/// sonst rechnet [model]; reicht die Pulsabdeckung nicht für die volle
/// Bewegungszeit, ist er vorläufig. Die übrigen Parameter wie bei
/// [buildRunLoadValues]. Die Neuberechnung nach einer Basisänderung rechnet
/// je Lauf nur diesen Wert neu, Zonenzeiten nie (L11, FR-0006, FR-0061).
ComputedValue buildRunTrimpValue({
  required StoredRun run,
  required RunPreprocessing? pre,
  required HeartRateBasis basis,
  required FitnessParameters fitness,
  required Set<String> sources,
  required DateTime computedAt,
  required String preprocessingVersion,
  required LoadModel model,
  HeartRateResult? trimpHeartRate,
}) {
  final FitnessResult<TrimpResult> trimp = pre == null
      ? _unavailable(
          UnavailableReason.noMovingTime,
          model.method,
          model.methodVersion,
          fitness,
          basis,
        )
      : model.compute(
          basis: basis,
          heartRate: trimpHeartRate ?? pre.heartRate,
          movement: pre.movement,
          p: fitness,
        );
  final t = trimp is FitnessAvailable<TrimpResult> ? trimp.value : null;
  return _makeValue(
    run: run,
    key: trimpRunValueKey,
    unit: pointsUnit,
    result: trimp,
    value: t?.points,
    // Zu wenig Pulsabdeckung für die volle Bewegungszeit: vorläufig.
    quality: t != null && t.incomplete ? ValueQuality.provisional : null,
    measurements: pre?.heartRate.acceptedValues.length ?? 0,
    snapshot: snapshotOf(basis),
    sources: (sources.toList()..sort()),
    computedAt: computedAt,
    preprocessingVersion: preprocessingVersion,
  );
}

FitnessUnavailable<T> _unavailable<T>(
  UnavailableReason reason,
  String method,
  int version,
  FitnessParameters fitness,
  HeartRateBasis basis,
) => FitnessUnavailable(
  reason: reason,
  method: method,
  methodVersion: version,
  parameterVersion: fitness.parameterVersion,
  maxIsEstimated: basis.maxIsEstimated,
);

/// Ein Laufwert aus [result]: ohne Zahl mit Grund, wenn [result] nicht
/// verfügbar ist (Qualität „nicht bestimmbar“), sonst [value] mit [quality]
/// (Standard „gut“).
ComputedValue _makeValue({
  required StoredRun run,
  required String key,
  required String unit,
  required FitnessResult<Object?> result,
  required HeartRateBasis snapshot,
  required List<String> sources,
  required DateTime computedAt,
  required String preprocessingVersion,
  double? value,
  ValueQuality? quality,
  int measurements = 0,
}) {
  final reason = result is FitnessUnavailable ? result.reason : null;
  return ComputedValue(
    key: key,
    value: reason == null ? value : null,
    unavailableReason: reason,
    heartRateBasis: snapshot,
    preprocessingVersion: preprocessingVersion,
    unit: unit,
    computedAt: computedAt,
    dataFrom: run.startedAt,
    dataTo: run.endedAt,
    measurementCount: measurements,
    sources: sources,
    method: result.method,
    methodVersion: result.methodVersion,
    parameterVersion: result.parameterVersion,
    quality: reason != null
        ? ValueQuality.undeterminable
        : (quality ?? ValueQuality.good),
  );
}

/// Zonenzeiten und TRIMP eines Laufs, wie sie am Lauf gespeichert sind. Ein
/// Lauf ohne diese Werte (vor dieser Entscheidung gespeichert) ist
/// „nicht gespeichert“; dort steht nichts, nie 0.
class StoredRunLoad {
  const StoredRunLoad({
    this.zoneTimes,
    this.belowZone1Time,
    this.zonesReason,
    this.zonesStored = false,
    this.trimpPoints,
    this.trimpIncomplete = false,
    this.trimpReason,
    this.trimpStored = false,
  });

  /// Kein Wert gespeichert.
  static const StoredRunLoad none = StoredRunLoad();

  /// Aus dem `current` der Werte eines Laufs (Schlüssel aus
  /// [runLoadValueKeys], andere werden ignoriert).
  factory StoredRunLoad.fromValues(Map<String, ComputedValue> v) {
    final zoneValues = [
      for (var z = 1; z <= zoneValueCount; z++) v[zoneTimeValueKey(z)],
      v[zoneBelowValueKey],
    ];
    final present = zoneValues.whereType<ComputedValue>().toList();
    Duration? time(ComputedValue c) => c.value == null
        ? null
        : Duration(
            microseconds: (c.value! * Duration.microsecondsPerSecond).round(),
          );
    final complete =
        present.length == zoneValues.length &&
        present.every((c) => c.value != null);
    final trimp = v[trimpRunValueKey];
    return StoredRunLoad(
      zonesStored: present.isNotEmpty,
      zoneTimes: complete
          ? [for (final c in present.take(zoneValueCount)) time(c)!]
          : null,
      belowZone1Time: complete ? time(present.last) : null,
      zonesReason: present
          .map((c) => c.unavailableReason)
          .whereType<UnavailableReason>()
          .firstOrNull,
      trimpStored: trimp != null,
      trimpPoints: trimp?.value,
      trimpIncomplete:
          trimp != null &&
          trimp.value != null &&
          trimp.quality == ValueQuality.provisional,
      trimpReason: trimp?.unavailableReason,
    );
  }

  /// Zeit je Zone (Index 0 = Zone 1) und unter Zone 1; `null`, wenn nicht
  /// gespeichert oder nicht verfügbar ([zonesReason]).
  final List<Duration>? zoneTimes;
  final Duration? belowZone1Time;

  /// Grund, warum die Zonenzeiten fehlen, wenn sie gespeichert als „nicht
  /// verfügbar“ stehen; `null` bei verfügbar und bei nicht gespeichert.
  final UnavailableReason? zonesReason;
  final bool zonesStored;

  final double? trimpPoints;

  /// Die Pulsabdeckung reichte nicht für die volle Bewegungszeit.
  final bool trimpIncomplete;
  final UnavailableReason? trimpReason;
  final bool trimpStored;
}
