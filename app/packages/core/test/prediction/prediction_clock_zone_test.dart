// Referenzwahl und Vorschlag (FR-0129, PAR-185) zählen ihr Fenster in
// Kalendertagen der Zone der Uhr, nicht der des Prozesses. Die Uhren haben
// einen festen Versatz von +14 h bzw. −11 h, der von jeder Zone der
// Zeitzonen-Matrix des Gates abweicht; „jetzt“ liegt kurz nach bzw. kurz vor
// Mitternacht der Uhr-Zone, wo der UTC-Tag ein anderer ist.
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

const _east = Duration(hours: 14);
const _west = Duration(hours: -11);

const _p = PredictionParameters();

/// Lauf mit Datumswert [day] (UTC-Mitternacht seines Ortstags), wie ihn der
/// Leser liefert; hart und gleichmäßig, damit er als Vorschlag in Frage kommt.
PredictionRun _run(String id, DateTime day) => PredictionRun(
  id: id,
  date: day,
  movingSeconds: 1500,
  distanceMeters: 5000,
  rpe: 9,
  paceSamples: List.filled(10, 3.3),
);

List<String> _ids(Iterable<PredictionRun> runs) => [for (final r in runs) r.id];

void main() {
  // Ortstag der Uhr ist jeweils der 11.11.2026; der UTC-Tag von „jetzt“
  // ist ein anderer (10.11. bzw. 12.11.).
  final today = DateTime.utc(2026, 11, 11);
  for (final (name, offset, now) in [
    // 00:30 des 11.11. bei +14 h = 10.11. 10:30 UTC.
    ('+14 h, kurz nach Mitternacht', _east, DateTime.utc(2026, 11, 10, 10, 30)),
    // 23:30 des 11.11. bei −11 h = 12.11. 10:30 UTC.
    ('−11 h, kurz vor Mitternacht', _west, DateTime.utc(2026, 11, 12, 10, 30)),
  ]) {
    final clock = FakeClock(now, utcOffset: offset);
    DateTime ago(int days) => today.subtract(Duration(days: days));

    test('$name: heute ist der Ortstag der Uhr', () {
      expect(calendarDay(now, clock), today);
    });

    test('$name: Referenzwahl bis genau ${_p.runPickerWindowDays} '
        'Kalendertage zurück, nicht danach und nicht morgen', () {
      final runs = [
        _run('heute', ago(0)),
        _run('morgen', ago(-1)),
        _run('grenze', ago(_p.runPickerWindowDays)),
        _run('draussen', ago(_p.runPickerWindowDays + 1)),
      ];
      expect(_ids(referenceRunChoices(runs: runs, now: now, clock: clock)), [
        'heute',
        'grenze',
      ]);
    });

    test('$name: Vorschlag bis genau ${_p.maxReferenceAgeDays} '
        'Kalendertage zurück, nicht danach', () {
      final runs = [
        _run('grenze', ago(_p.maxReferenceAgeDays)),
        _run('draussen', ago(_p.maxReferenceAgeDays + 1)),
      ];
      expect(
        _ids([
          for (final s in suggestReferences(
            runs: runs,
            now: now,
            clock: clock,
            activeReference: null,
          ))
            s.run,
        ]),
        ['grenze'],
      );
    });
  }
}
