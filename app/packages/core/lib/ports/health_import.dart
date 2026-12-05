/// Port zu Health Connect (ADR-0007, WP32 Teil A): nur Lesen, je Datenart getrennt, aufgeteilt in Rechte
/// ([HealthConnectPermissions]) und Lesen ([HealthConnectReader]). Reine Schnittstelle ohne Logik; Einwilligung und
/// Import liegen in `src/health/health_import.dart`, der Wächter vor dem Lesen in
/// `src/consent/consented_health_reader.dart`. Der Port liegt in `core`, damit der Import ohne Flutter testbar ist;
/// der Adapter in `adapters` implementiert ihn.
library;

/// Die sieben Datenarten aus ADR-0007 Punkt 2; [key] ist der Wert im Kanal (`HealthKind` in `HealthConnectLogic.kt`).
/// [plannedExercise] (geplante Trainingseinheiten) gibt es nur auf Geräten mit der Funktion
/// ([HealthConnectPermissions.supportedKinds]).
enum HealthDataKind {
  exercise('exercise'),
  heartRate('heart_rate'),
  restingHeartRate('resting_heart_rate'),
  hrvRmssd('hrv_rmssd'),
  sleep('sleep'),
  vo2Max('vo2_max'),
  plannedExercise('planned_exercise');

  const HealthDataKind(this.key);
  final String key;
}

/// Die Arten, die jedes Gerät mit Health Connect unterstützt (alle außer [HealthDataKind.plannedExercise]).
const Set<HealthDataKind> alwaysSupportedHealthKinds = {
  HealthDataKind.exercise,
  HealthDataKind.heartRate,
  HealthDataKind.restingHeartRate,
  HealthDataKind.hrvRmssd,
  HealthDataKind.sleep,
  HealthDataKind.vo2Max,
};

/// Zustand von Health Connect auf dem Gerät (`getSdkStatus`).
enum HealthSdkStatus { available, updateRequired, unavailable }

/// Fehlercodes des Adapters; sie tragen nie Inhalte.
enum HealthReadError {
  permissionMissing,
  badArguments,
  rateLimited,
  unavailable,
  busy,
  other,
}

class HealthReadException implements Exception {
  const HealthReadException(this.error);
  final HealthReadError error;

  @override
  String toString() => 'HealthReadException(${error.name})';
}

/// Ein Datensatz in der Form des Kanals. [id] ist die Health-Connect-ID, [origin] das Paket der Quell-App
/// (`metadata.dataOrigin.packageName`), Zeiten sind UTC. Je Art liegen die Werte so:
/// Ruhepuls, HRV und VO₂max in [value] und [unit]; Pulsverlauf in [samples]; Schlaf in [stages]; Trainingseinheit in
/// [exerciseType] (Zahl von Health Connect), [title], [notes], [rpe] (0 bis 10) und [segments] (ADR-0007, Nachtrag
/// 2026-12-04); geplante Einheit in [exerciseType], [notes], [hasExplicitTime], [completedId] und [plannedSteps].
/// [title] und [notes] sind freier Text der Quell-App: nie in Logs oder Fehlermeldungen (SEC-0001).
class HealthRecord {
  const HealthRecord({
    required this.kind,
    required this.id,
    required this.origin,
    required this.start,
    required this.end,
    this.offsetSeconds,
    this.value,
    this.unit,
    this.exerciseType,
    this.samples = const [],
    this.stages = const [],
    this.title,
    this.notes,
    this.rpe,
    this.segments = const [],
    this.hasExplicitTime = true,
    this.completedId,
    this.plannedSteps = const [],
  });

  final HealthDataKind kind;
  final String id;
  final String origin;
  final DateTime start;
  final DateTime end;
  final int? offsetSeconds;
  final double? value;
  final String? unit;
  final int? exerciseType;
  final List<HealthHeartRateSample> samples;
  final List<HealthSleepStage> stages;
  final String? title;
  final String? notes;

  /// RPE der Einheit (0 bis 10); `null`, wenn nicht geliefert oder ungültig.
  final double? rpe;

  /// Übungsabschnitte in der Reihenfolge von Health Connect.
  final List<HealthExerciseSegment> segments;

  /// Geplante Einheit: `false`, wenn nur das Datum geplant ist (die Uhrzeit ist dann ein Platzhalter).
  final bool hasExplicitTime;

  /// Geplante Einheit: Health-Connect-ID der verknüpften erledigten Einheit; `null`, wenn keine.
  final String? completedId;

  /// Geplante Einheit: die Schritte aller Blöcke in der Reihenfolge von Health Connect.
  final List<HealthPlannedStep> plannedSteps;
}

/// Schritt einer geplanten Einheit. [type] ist der Übungstyp von Health Connect (wie `ExerciseSegment.segmentType`),
/// [rpeTarget] die RPE-Vorgabe des Schritts; `null`, wenn keine.
class HealthPlannedStep {
  const HealthPlannedStep(this.type, [this.rpeTarget]);
  final int type;
  final int? rpeTarget;

  @override
  bool operator ==(Object other) =>
      other is HealthPlannedStep &&
      other.type == type &&
      other.rpeTarget == rpeTarget;

  @override
  int get hashCode => Object.hash(type, rpeTarget);

  @override
  String toString() => 'HealthPlannedStep($type, $rpeTarget)';
}

/// Übungsabschnitt einer Trainingseinheit. [type] ist `ExerciseSegment.segmentType` von Health Connect. [setIndex],
/// [weightKg] und [rpe] sind `null`, wenn die Quell-App sie nicht liefert oder das Gerät sie nicht kennt.
class HealthExerciseSegment {
  const HealthExerciseSegment({
    required this.start,
    required this.end,
    required this.type,
    required this.repetitions,
    this.setIndex,
    this.weightKg,
    this.rpe,
  });

  final DateTime start;
  final DateTime end;
  final int type;
  final int repetitions;
  final int? setIndex;
  final double? weightKg;
  final double? rpe;
}

class HealthHeartRateSample {
  const HealthHeartRateSample(this.time, this.beatsPerMinute);
  final DateTime time;
  final int beatsPerMinute;
}

/// [stage] ist der Wert `SleepSessionRecord.STAGE_TYPE_*` von Health Connect.
class HealthSleepStage {
  const HealthSleepStage(this.start, this.end, this.stage);
  final DateTime start;
  final DateTime end;
  final int stage;
}

class HealthPage {
  const HealthPage(this.records, this.nextToken);
  final List<HealthRecord> records;

  /// Null, wenn es keine weitere Seite gibt.
  final String? nextToken;
}

/// Rechte und Zustand von Health Connect, ohne Lesen. Das bekommt, wer nur Zustand und Rechte zeigt oder anfragt
/// (Seite „Health Connect“).
abstract interface class HealthConnectPermissions {
  Future<HealthSdkStatus> sdkStatus();

  /// Die Arten, deren Leserecht Health Connect jetzt erteilt hat.
  Future<Set<HealthDataKind>> grantedKinds();

  /// Die Arten, die das Gerät unterstützt: die sechs bisherigen immer, [HealthDataKind.plannedExercise] nur, wenn
  /// Health Connect die Funktion meldet (ADR-0007, Nachtrag 2026-12-04).
  Future<Set<HealthDataKind>> supportedKinds();

  /// Zeigt den Berechtigungsdialog von Health Connect für [kinds]; liefert die danach erteilten Arten.
  Future<Set<HealthDataKind>> requestPermissions(Set<HealthDataKind> kinds);

  /// Öffnet die Installationsseite von Health Connect im Play Store (ohne Netzzugriff der App). `false`, wenn sich
  /// nichts öffnen ließ; wirft nie.
  Future<bool> openInstall();
}

/// Lesen von Health Connect. Nur der Import bekommt es, und zwar nur über den Einwilligungs-Wächter
/// `ConsentedHealthReader` (SEC-0001, SEC-0002); niemand sonst hält diesen Typ.
abstract interface class HealthConnectReader {
  /// Liest eine Seite einer Art im Zeitfenster [from, to]. Fehlt das Recht dieser Art, wirft der Adapter
  /// [HealthReadError.permissionMissing] und liest nichts. Pulsverlauf nur für Fenster bis 24 h.
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  });
}

/// Der ganze Port, wie ihn der Adapter (Kanal `ramuri/health`) umsetzt. Nur die Verdrahtung hält ihn und reicht die
/// Teile getrennt weiter: [HealthConnectPermissions] an die Seite, [HealthConnectReader] nur in den Wächter.
abstract interface class HealthConnectPort
    implements HealthConnectPermissions, HealthConnectReader {}
