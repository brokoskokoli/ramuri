/// Datentypen des Speichers importierter und geplanter Trainingseinheiten aus
/// Health Connect (Schema 22, FR-0023, FR-0199): Bereich und Stufe einer
/// Krafteinheit, Stand der automatischen Übernahme, gespeicherte Einheit und
/// geplante Einheit. Wer die Angaben bestimmt, regeln die Aufrufer; hier
/// stehen nur Form und Wertemengen, wie sie Datenbank und Archiv prüfen.
library;

import '../../ports/health_import.dart';
import '../subjective/manual_training.dart';

/// Bereich einer Krafteinheit: [legs] Beine/Hüfte, [upper] Oberkörper/Rumpf.
enum StrengthArea {
  legs,
  upper;

  /// Wert in Datenbank und Archiv.
  String get wire => name;

  /// `null` bei unbekanntem Text.
  static StrengthArea? fromWire(String? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// Bereich einer Krafteinheit mit der Stufe beim Beintraining (PAR-238). Die
/// Stufe gibt es nur bei [StrengthArea.legs]; sonst [ArgumentError].
class StrengthClass {
  StrengthClass(this.area, {this.legLevel}) {
    if (legLevel != null && area != StrengthArea.legs) {
      throw ArgumentError.value(legLevel!.wire, 'legLevel', 'nur bei legs');
    }
  }

  final StrengthArea area;

  /// `null`: keine Stufe angegeben.
  final LegTrainingLevel? legLevel;

  @override
  bool operator ==(Object other) =>
      other is StrengthClass &&
      other.area == area &&
      other.legLevel == legLevel;

  @override
  int get hashCode => Object.hash(area, legLevel);

  @override
  String toString() => 'StrengthClass(${area.wire}, ${legLevel?.wire})';
}

/// Stand der automatischen Übernahme einer importierten Einheit (FR-0199):
/// übernommen und noch nicht gesehen, übernommen und gesehen, abgelehnt.
/// Keine Angabe (`null`) heißt: nicht automatisch behandelt.
enum HealthAutoState {
  adoptedUnseen('adopted_unseen'),
  adoptedSeen('adopted_seen'),
  declined('declined');

  const HealthAutoState(this.wire);

  /// Wert in Datenbank und Archiv.
  final String wire;

  /// `null` bei unbekanntem Text.
  static HealthAutoState? fromWire(String? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// Kalendertag als UTC-Mitternacht (nur Jahr, Monat und Tag zählen).
DateTime _calendarDay(DateTime day) =>
    DateTime.utc(day.year, day.month, day.day);

/// Eine gespeicherte importierte Trainingseinheit. [record] trägt Art, Zeiten,
/// Typ und die RPE der Einheit ([HealthRecord.rpe]); Titel, Notiz und
/// Übungsabschnitte speichert ramuri nicht (SEC-0001), sie fehlen hier.
/// [strength] ist Bereich und Stufe, [autoState] und [autoDay] (Ortstag als
/// UTC-Mitternacht) der Stand der automatischen Übernahme.
class StoredHealthExercise {
  StoredHealthExercise({
    required this.record,
    this.strength,
    this.autoState,
    DateTime? autoDay,
  }) : autoDay = autoDay == null ? null : _calendarDay(autoDay);

  final HealthRecord record;
  final StrengthClass? strength;
  final HealthAutoState? autoState;
  final DateTime? autoDay;
}

/// Eine geplante Trainingseinheit aus Health Connect. [id] ist die
/// Health-Connect-ID, [origin] das Paket der Quell-App, [day] der Ortstag der
/// Einheit (UTC-Mitternacht; den Tag bestimmt der Aufrufer, z. B. aus [start]
/// und [offsetSeconds]). [hasExplicitTime] ist `false`, wenn nur ein Datum
/// geplant ist. [completedId] ist die Health-Connect-ID der erledigten
/// Einheit, `null`, solange sie offen ist. Leere IDs oder Herkunft und ein
/// Ende vor dem Beginn: [ArgumentError] (ohne Werte im Text).
class HealthPlannedExercise {
  HealthPlannedExercise({
    required this.id,
    required this.origin,
    required DateTime day,
    required this.start,
    required this.end,
    this.offsetSeconds,
    required this.hasExplicitTime,
    required this.exerciseType,
    this.strength,
    this.completedId,
  }) : day = _calendarDay(day) {
    if (id.isEmpty) throw ArgumentError('leer', 'id');
    if (origin.isEmpty) throw ArgumentError('leer', 'origin');
    if (end.isBefore(start)) throw ArgumentError('vor dem Beginn', 'end');
    if (completedId != null && completedId!.isEmpty) {
      throw ArgumentError('leer', 'completedId');
    }
  }

  final String id;
  final String origin;
  final DateTime day;
  final DateTime start;
  final DateTime end;
  final int? offsetSeconds;
  final bool hasExplicitTime;
  final int exerciseType;
  final StrengthClass? strength;
  final String? completedId;

  @override
  bool operator ==(Object other) =>
      other is HealthPlannedExercise &&
      other.id == id &&
      other.origin == origin &&
      other.day == day &&
      other.start.isAtSameMomentAs(start) &&
      other.end.isAtSameMomentAs(end) &&
      other.offsetSeconds == offsetSeconds &&
      other.hasExplicitTime == hasExplicitTime &&
      other.exerciseType == exerciseType &&
      other.strength == strength &&
      other.completedId == completedId;

  @override
  int get hashCode => Object.hash(
    id,
    origin,
    day,
    start.microsecondsSinceEpoch,
    end.microsecondsSinceEpoch,
    offsetSeconds,
    hasExplicitTime,
    exerciseType,
    strength,
    completedId,
  );

  @override
  String toString() => 'HealthPlannedExercise(…)';
}
