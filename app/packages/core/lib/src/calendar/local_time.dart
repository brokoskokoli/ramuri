/// Ortszeit über die Uhr ([Clock.utcOffsetAt]): die eine Quelle der Zeitzone
/// für Fachlogik in `core` (statt der Ortszeit oder `DateTime(…)` in der Zone
/// des Prozesses). Blattmodul: hängt nur vom Port [Clock] ab.
library;

import '../../ports/clock.dart';

/// Wanduhrzeit von [t] in der Zone von [clock], als UTC-Wert mit den Feldern
/// der Ortszeit (Jahr, Monat, Tag, Stunde, Minute …). Kein Zeitpunkt, nur zum
/// Ablesen der Felder.
DateTime localWallTime(DateTime t, Clock clock) {
  final u = t.toUtc();
  return u.add(clock.utcOffsetAt(u));
}

/// Ortstag von [t] in der Zone von [clock] als UTC-Mitternacht (wie
/// `calendarDay`, aber mit der Zone der Uhr).
DateTime localCalendarDay(DateTime t, Clock clock) {
  final w = localWallTime(t, clock);
  return DateTime.utc(w.year, w.month, w.day);
}

/// Zeitpunkt (UTC) der Ortszeit [year]-[month]-[day] [hour]:[minute] in der
/// Zone von [clock]. Überlauf wird wie bei `DateTime` normalisiert (Tag 32 ist
/// der Erste des Folgemonats). Bei einem Zonenwechsel gilt wie bei
/// `DateTime(…)` der Versatz vor dem Wechsel: eine Ortszeit in der Lücke
/// (Vorstellen) rückt um die Lücke nach vorn, eine doppelte Ortszeit
/// (Zurückstellen) ist die erste.
DateTime localInstant(
  Clock clock,
  int year,
  int month,
  int day, [
  int hour = 0,
  int minute = 0,
]) {
  final wall = DateTime.utc(year, month, day, hour, minute);
  const probe = Duration(hours: 24);
  final before = clock.utcOffsetAt(wall.subtract(probe));
  final early = wall.subtract(before);
  if (clock.utcOffsetAt(early) == before) return early;
  final after = clock.utcOffsetAt(wall.add(probe));
  final late = wall.subtract(after);
  if (clock.utcOffsetAt(late) == after) return late;
  // Lücke: keine Ortszeit passt; Versatz vor dem Wechsel.
  return early;
}
