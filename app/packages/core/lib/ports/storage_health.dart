import '../src/health/health_exercise_store.dart';
import 'health_import.dart';

/// Speicher der aus Health Connect importierten Daten (WP32 Teil B/C). Gleiche
/// Health-Connect-ID: überschreiben, nie doppelt speichern.
abstract interface class HealthImportStore {
  Future<void> upsertSleep(List<HealthRecord> records);
  Future<void> upsertValues(List<HealthRecord> records);

  /// Trainingseinheiten schreiben, mit der RPE der Einheit ([HealthRecord.rpe])
  /// und Bereich und Stufe aus [strength] (Health-Connect-ID → Angabe; fehlt
  /// eine ID dort, ist der Bereich leer). Bei gleicher ID werden Zeiten, Typ,
  /// RPE, Bereich und Stufe überschrieben; Stand und Tag der automatischen
  /// Übernahme und die Pulswerte bleiben. Titel, Notiz und Übungsabschnitte
  /// werden nicht gespeichert (SEC-0001).
  Future<void> upsertExercises(
    List<HealthRecord> records, {
    Map<String, StrengthClass> strength = const {},
  });

  /// Setzt Stand und Ortstag der automatischen Übernahme der Einheit [hcId]
  /// (beide `null`: zurück auf „nicht automatisch behandelt“). Eine unbekannte
  /// ID ändert nichts und ist kein Fehler; das Ergebnis sagt, ob es die
  /// Einheit gab.
  Future<bool> setExerciseAuto(
    String hcId, {
    required HealthAutoState? state,
    required DateTime? day,
  });

  /// Ersetzt die Pulswerte einer Einheit; `false`, wenn die Einheit fehlt.
  Future<bool> replaceExerciseHeartRate(
    String exerciseHcId,
    List<HealthHeartRateSample> samples,
  );

  /// Einzelwerte einer Art (HRV, Ruhepuls, VO₂max) mit Zeit im Fenster
  /// [from, to), nach Zeit. Nur zur Anzeige und für Aufbereitungen.
  Future<List<HealthRecord>> values(
    HealthDataKind kind,
    DateTime from,
    DateTime to,
  );

  /// Schlafsitzungen, die das Fenster [from, to) berühren, nach Beginn, mit
  /// Phasen (Readiness, WP34 Teil D1).
  Future<List<HealthRecord>> sleepSessions(DateTime from, DateTime to);

  /// Trainingseinheiten, die das Fenster [from, to) berühren, nach Beginn
  /// (ohne Pulswerte, siehe [exerciseHeartRate]).
  /// Je Einheit mit RPE, Bereich, Stufe und Stand der automatischen Übernahme.
  Future<List<StoredHealthExercise>> exercises(DateTime from, DateTime to);

  /// Pulswerte der Einheit [exerciseHcId] nach Zeit (leer, wenn unbekannt).
  Future<List<HealthHeartRateSample>> exerciseHeartRate(String exerciseHcId);

  /// Anzahl gespeicherter Sätze der Art ([HealthDataKind.plannedExercise]:
  /// wie [countPlannedExercises]).
  Future<int> count(HealthDataKind kind);

  /// Löscht die importierten Daten genau dieser Art
  /// ([HealthDataKind.plannedExercise]: alle geplanten Einheiten, wie
  /// [deletePlannedExercises]); nachgetragene Trainings bleiben immer stehen.
  Future<void> deleteKind(HealthDataKind kind);

  /// Ersetzt die geplanten Einheiten im Fenster [from, to) durch [planned], in
  /// einer Transaktion: gleiche ID wird überschrieben, gespeicherte mit Beginn
  /// im Fenster, die in [planned] fehlen, werden gelöscht, ebenso alle mit
  /// einem Ortstag vor [fromDay]. [fromDay] ist der Ortstag von [from] (nur
  /// Jahr, Monat und Tag zählen; den Ortstag bestimmt der Aufrufer).
  Future<void> replacePlannedExercises(
    DateTime from,
    DateTime to, {
    required DateTime fromDay,
    required List<HealthPlannedExercise> planned,
  });

  /// Geplante Einheiten mit Beginn im Fenster [from, to), nach Beginn.
  Future<List<HealthPlannedExercise>> plannedExercises(
    DateTime from,
    DateTime to,
  );

  /// Löscht alle geplanten Einheiten.
  Future<void> deletePlannedExercises();

  /// Anzahl gespeicherter geplanter Einheiten.
  Future<int> countPlannedExercises();
}

/// Optionaler Zugriff der Sitzung auf die importierten Gesundheitsdaten (wie
/// `PredictionStorage`): Sitzungen ohne ihn gelten als ohne Importdaten.
abstract interface class HealthStorage {
  HealthImportStore get health;
}
