import '../subjective/manual_training.dart';
import 'plan_parameters.dart';
import 'weekly_time.dart' show planDay;

/// Ursache eines Abstandstags (PAR-239): Kalendertag und Stufe des
/// Beintrainings, das ihn auslöst. Keine Messwerte, nur die Angabe des
/// Nutzers (FR-0224).
class LegRestCause {
  LegRestCause({required DateTime trainingDay, required this.level})
    : trainingDay = planDay(trainingDay);

  /// Kalendertag des Nachtrags „Kraft Beine/Hüfte“.
  final DateTime trainingDay;

  /// Stufe des Nachtrags (PAR-238), nur [LegTrainingLevel.moderate] oder
  /// [LegTrainingLevel.hard].
  final LegTrainingLevel level;

  @override
  bool operator ==(Object other) =>
      other is LegRestCause &&
      other.trainingDay == trainingDay &&
      other.level == level;

  @override
  int get hashCode => Object.hash(trainingDay, level);

  @override
  String toString() =>
      'LegRestCause(${trainingDay.toIso8601String()}, '
      '${level.name})';
}

/// Ein Abstandstag nach Beintraining (PAR-239).
class LegRestDay {
  LegRestDay({
    required DateTime day,
    required this.cause,
    required this.firstAfterHard,
  }) : day = planDay(day);

  /// Der Kalendertag ohne harte Laufeinheit.
  final DateTime day;

  /// Das jüngste Beintraining, das den Tag auslöst; am selben Tag die
  /// stärkere Stufe.
  final LegRestCause cause;

  /// Der Tag ist der erste Kalendertag nach einem Beintraining der Stufe
  /// „hart“ (PAR-240). Gilt auch, wenn [cause] ein jüngeres Training ist.
  final bool firstAfterHard;
}

/// Abstandstage nach Beintraining (PAR-239, FR-0224), die einzige Rechnung
/// dafür: Ein Nachtrag [ManualTrainingKind.strengthLegs] am Kalendertag T mit
/// Stufe „mittel“ macht T+1 zum Abstandstag
/// ([PlanParameters.legRestModerateDays]), „hart“ T+1 und T+2
/// ([PlanParameters.legRestHardDays]), „leicht“ keinen. T selbst ist nie
/// Abstandstag. Es zählt immer die gewählte Stufe, keine automatische
/// Einstufung.
///
/// Mehrere Beintrainings: Die Tage vereinigen sich; je Tag zählt das jüngste
/// auslösende Training, am selben Tag die stärkere Stufe. Andere Arten zählen
/// nicht. Ergebnis nach Tag (UTC-Mitternacht des Kalendertags); es wird bei
/// jedem Aufruf aus den Nachträgen neu bestimmt, nichts gespeichert.
Map<DateTime, LegRestDay> legRestDays(
  Iterable<ManualTraining> trainings, {
  PlanParameters parameters = const PlanParameters(),
}) {
  final causes = <DateTime, LegRestCause>{};
  final firstAfterHard = <DateTime>{};
  for (final t in trainings) {
    final level = t.legLevel;
    if (t.kind != ManualTrainingKind.strengthLegs || level == null) continue;
    final n = switch (level) {
      LegTrainingLevel.light => 0,
      LegTrainingLevel.moderate => parameters.legRestModerateDays,
      LegTrainingLevel.hard => parameters.legRestHardDays,
    };
    if (n <= 0) continue;
    final cause = LegRestCause(trainingDay: t.day, level: level);
    for (var i = 1; i <= n; i++) {
      final day = _addDays(cause.trainingDay, i);
      if (level == LegTrainingLevel.hard && i == 1) firstAfterHard.add(day);
      final old = causes[day];
      if (old == null || _stronger(cause, old)) causes[day] = cause;
    }
  }
  return {
    for (final e in causes.entries)
      e.key: LegRestDay(
        day: e.key,
        cause: e.value,
        firstAfterHard: firstAfterHard.contains(e.key),
      ),
  };
}

/// Jüngerer Tag gewinnt, am selben Tag die stärkere Stufe.
bool _stronger(LegRestCause a, LegRestCause b) =>
    a.trainingDay.isAfter(b.trainingDay) ||
    (a.trainingDay == b.trainingDay && a.level.index > b.level.index);

/// Kalendertag + [n] (UTC-Rechnung, ohne Zeitumstellung).
DateTime _addDays(DateTime day, int n) =>
    DateTime.utc(day.year, day.month, day.day + n);
