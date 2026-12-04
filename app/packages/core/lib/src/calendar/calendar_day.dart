/// Kalendertage: die eine Tagesrechnung für Prognose, Plan, Ziele und
/// Erinnerungen. Blattmodul: hängt nur vom Port [Clock] ab.
///
/// Zwei Arten von Werten, je mit eigener Funktion:
/// - **Datumswert** (Tag ohne Uhrzeit: Zieldatum, Tag einer Referenzleistung,
///   Tag eines Laufs in der Prognose, Ortstag einer Plan-Einheit): immer
///   UTC-Mitternacht `DateTime.utc(j, m, t)`, in jeder Zone derselbe Tag.
///   Gespeichert als Text `JJJJ-MM-TT` ([parseIsoDay], `isoDay`).
/// - **Zeitpunkt** (Lauf, „jetzt“, Anlegezeit): sein Kalendertag kommt aus der
///   Zone der Uhr ([calendarDay], [daysBetween]), nie aus der des Prozesses.
library;

import '../../ports/clock.dart';
import 'local_time.dart' show localCalendarDay;

/// Kalendertag des Zeitpunkts [t] in der Zone von [clock], als
/// UTC-Mitternacht (Datumswert). Tagesdifferenzen sind damit frei von
/// Sommerzeit.
DateTime calendarDay(DateTime t, Clock clock) => localCalendarDay(t, clock);

/// Ganze Kalendertage zwischen den Zeitpunkten [from] und [to] in der Zone
/// von [clock] (negativ, wenn [to] davor liegt). Ganzzahlig auch über einen
/// Zonenwechsel (23- oder 25-Stunden-Tag).
int daysBetween(DateTime from, DateTime to, Clock clock) =>
    daysBetweenDates(calendarDay(from, clock), calendarDay(to, clock));

/// Datumswert (UTC-Mitternacht) aus den Feldern Jahr, Monat und Tag von [d].
/// Nur für Datumswerte gedacht (etwa einen im Kalender gewählten Tag); ein
/// Zeitpunkt bekommt seinen Tag über [calendarDay].
DateTime calendarDate(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// Ganze Tage vom Datumswert [from] bis zum Datumswert [to] (beide
/// UTC-Mitternacht, negativ, wenn [to] davor liegt).
int daysBetweenDates(DateTime from, DateTime to) =>
    calendarDate(to).difference(calendarDate(from)).inDays;

/// Liest einen gespeicherten Tag `JJJJ-MM-TT` als Datumswert
/// (UTC-Mitternacht), in jeder Zone derselbe Tag. Anderes Format:
/// [FormatException].
DateTime parseIsoDay(String day) {
  final m = _isoDay.firstMatch(day);
  if (m == null) throw FormatException('Kein Tag JJJJ-MM-TT', day);
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final out = DateTime.utc(y, mo, d);
  if (out.year != y || out.month != mo || out.day != d) {
    throw FormatException('Kein gültiger Tag', day);
  }
  return out;
}

final _isoDay = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
