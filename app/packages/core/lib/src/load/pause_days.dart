import '../../ports/storage_warning.dart';

/// Bestätigte Pausentage (PAR-202) aus der Antwort „ja“ auf die Pausenfrage:
/// die Tage nach dem letzten Training in [unitDays] bis einschließlich dem Tag
/// der Antwort. [unitDays] enthält nur Trainings, die eine Pause beenden; der
/// Belastungsdienst lässt Krafttraining weg (DEC-0077). Er zählt die Tage als
/// bekannt leer (Last 0, auch ohne Zusage „alles erfasst“); erwartete
/// Einheiten fallen dort weg. Ein Pausentag mit Einheit (Krafttraining) behält
/// deren Last.
///
/// Keine Antwort, Antwort „nein“ oder kein früheres Training: keine Tage (der
/// Anfang der Pause ist dann unbekannt). Ein Training am Tag der Antwort: keine
/// Pausentage. Tage sind Ortstage als UTC-Mitternacht.
Set<DateTime> confirmedPauseDays({
  required PauseAnswer? answer,
  required Iterable<DateTime> unitDays,
}) {
  if (answer == null || !answer.paused) return const {};
  DateTime? last;
  for (final d in unitDays) {
    final day = warningDay(d);
    if (day.isAfter(answer.on)) continue;
    if (last == null || day.isAfter(last)) last = day;
  }
  if (last == null) return const {};
  final days = <DateTime>{};
  for (
    var d = last.add(const Duration(days: 1));
    !d.isAfter(answer.on);
    d = d.add(const Duration(days: 1))
  ) {
    days.add(d);
  }
  return days;
}
