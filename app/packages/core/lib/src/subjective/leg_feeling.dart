/// Angabe der Morgenfrage „Beine“ (FR-0225, PAR-243): wie sich die Beine heute
/// anfühlen (Muskelkater, Schwere), relativ zu sonst, in 5 Stufen mit der Mitte
/// [usual]. Freiwillig; sie geht in keinen Teil der Readiness ein (PAR-169) und
/// ist kein Warnsignal (FR-0203).
enum LegFeeling {
  muchBetter(1),
  better(2),
  usual(3),
  worse(4),
  muchWorse(5);

  const LegFeeling(this.level);

  /// Speicherwert in Datenbank und Archiv (1 bis 5).
  final int level;

  /// Kleinster und größter Speicherwert.
  static const int minLevel = 1;
  static const int maxLevel = 5;

  /// `null` bei einem Wert außerhalb 1 bis 5.
  static LegFeeling? fromLevel(int? level) {
    for (final v in values) {
      if (v.level == level) return v;
    }
    return null;
  }
}

/// Ortstag einer Angabe als UTC-Mitternacht: nur Jahr, Monat und Tag von [day]
/// zählen (Kalendertag ohne Zeitzone, wie `ManualTraining.day`).
DateTime legFeelingDay(DateTime day) =>
    DateTime.utc(day.year, day.month, day.day);

/// Tag als `JJJJ-MM-TT` (Spalte `morning_legs.day`).
String legFeelingIsoDay(DateTime day) {
  final d = legFeelingDay(day);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}
