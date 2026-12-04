import '../src/subjective/leg_feeling.dart';
import '../src/subjective/manual_training.dart';
import '../src/subjective/run_subjective.dart';
import '../src/subjective/srpe.dart';

/// Angaben zum Lauf (FR-0038): höchstens ein Satz je Lauf. Gelöscht wird mit
/// dem Lauf (`deleteRun`) oder komplett (`deleteAll`); sonst über [save] mit
/// leeren Angaben.
abstract interface class RunSubjectiveStore {
  /// `null`, wenn zum Lauf nichts gespeichert ist.
  Future<StoredRunSubjective?> read(int runId);

  /// Alle gespeicherten Sätze in einer Abfrage, Schlüssel ist die Lauf-ID.
  Future<Map<int, StoredRunSubjective>> readAll();

  /// Ersetzt den Satz des Laufs samt sRPE-Wert. Leere Angaben ohne [srpe]
  /// entfernen den Satz. Unbekannter Lauf: `notFound`. [srpe] ohne passendes
  /// RPE in [subjective]: `rejected`.
  Future<void> save(int runId, RunSubjective subjective, {SrpeLoad? srpe});

  /// Setzt nur die vier sRPE-Spalten des Satzes, alle übrigen Angaben bleiben
  /// unberührt. Greift nur, wenn der Satz existiert und sein RPE noch
  /// [expectedRpe] ist (atomar); sonst bleibt alles wie es ist. Gibt zurück,
  /// ob geschrieben wurde. [srpe] mit anderem RPE als [expectedRpe]: `rejected`.
  Future<bool> setSrpe(int runId, SrpeLoad? srpe, {required int? expectedRpe});
}

/// Nachgetragene Trainings (FR-0199), unabhängig von Läufen.
abstract interface class ManualTrainingStore {
  Future<StoredManualTraining> add(ManualTraining training);

  /// Unbekannte Id: `notFound`.
  Future<void> update(int id, ManualTraining training);

  /// Unbekannte Id: `notFound`.
  Future<void> delete(int id);

  Future<StoredManualTraining?> get(int id);

  /// Neuester Tag zuerst, dann höhere Id zuerst.
  Future<List<StoredManualTraining>> list();
}

/// Angaben der Morgenfrage „Beine“ (FR-0225, PAR-243): höchstens eine je
/// Ortstag. Der Tag zählt nur mit Jahr, Monat und Tag ([legFeelingDay]); den
/// Ortstag der Uhr bestimmt der Aufrufer. Gelöscht wird über [setLegFeeling]
/// mit `null` oder komplett (`deleteAll`).
abstract interface class LegFeelingStore {
  /// `null`, wenn für [day] nichts angegeben ist.
  Future<LegFeeling?> legFeeling(DateTime day);

  /// Setzt die Angabe für [day] (ersetzt eine vorhandene, nie zwei Einträge je
  /// Tag); `null` löscht sie.
  Future<void> setLegFeeling(DateTime day, LegFeeling? value);

  /// Alle Angaben, ältester Tag zuerst. Tage als UTC-Mitternacht.
  Future<List<(DateTime, LegFeeling)>> legFeelings();
}

/// Sitzung mit Angaben der Morgenfrage „Beine“ (FR-0225).
abstract interface class LegFeelingStorage {
  LegFeelingStore get legFeelings;
}
