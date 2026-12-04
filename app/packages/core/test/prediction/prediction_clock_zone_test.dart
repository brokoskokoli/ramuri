// Referenzwahl und Vorschlag (FR-0129, PAR-185), Alter der Referenz in der
// Prognose und Fenster des 5-km-Test-Hinweises (PAR-117) zählen in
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

/// Ruhiger Lauf mit Datumswert [day] und [seconds] Bewegungszeit.
PredictionRun _easy(String id, DateTime day, {double seconds = 600}) =>
    PredictionRun(id: id, date: day, movingSeconds: seconds);

/// Wettkampf über 10 km mit Datumswert [day].
ReferencePerformance _race(DateTime day) => ReferencePerformance(
  kind: ReferenceKind.race,
  distanceMeters: 10000,
  seconds: 3000,
  date: day,
  createdAt: DateTime.utc(2026),
);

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

    // Läufe alle 3 Tage von heute bis zur Referenz, damit keine Pause die
    // Prognose sperrt; nur das Alter der Referenz entscheidet.
    List<PredictionRun> since(int days) => [
      for (var o = 0; o <= days; o += 3) _easy('l$o', ago(o)),
      _easy('ref', ago(days)),
    ];
    PerformancePrediction predictWith(int age) => predictPerformance(
      now: now,
      clock: clock,
      references: [_race(ago(age))],
      runs: since(age),
    );

    test('$name: Prognose mit Referenz genau ${_p.maxReferenceAgeDays} '
        'Kalendertage alt bestimmbar, einen Tag älter zu alt', () {
      final ok = predictWith(_p.maxReferenceAgeDays);
      expect(ok.metadata.dataTo, today);
      final okTen = ok.of(PredictionDistance.tenKilometers);
      expect(okTen.reason, isNot(PredictionReason.referenceTooOld));
      expect(okTen.seconds, isNotNull);

      final old = predictWith(_p.maxReferenceAgeDays + 1);
      expect(old.metadata.dataTo, today);
      final oldTen = old.of(PredictionDistance.tenKilometers);
      expect(oldTen.reason, PredictionReason.referenceTooOld);
      expect(oldTen.seconds, isNull);
    });

    test('$name: 5-km-Test-Hinweis zählt Lauf vor '
        '${_p.testHintWindowDays - 1} Kalendertagen, vor '
        '${_p.testHintWindowDays} nicht', () {
      // 11 Läufe innerhalb des Fensters (auch nach UTC-Tag), der zwölfte und
      // längste liegt am Rand.
      final base = [for (var i = 1; i <= 11; i++) _easy('b$i', ago(i))];
      bool hint(int edge) {
        final runs = [...base, _easy('rand', ago(edge), seconds: 1800)];
        return showFiveKilometerTestHint(
          prediction: predictPerformance(
            now: now,
            clock: clock,
            references: const [],
            runs: runs,
          ),
          now: now,
          clock: clock,
          runs: runs,
        );
      }

      expect(hint(_p.testHintWindowDays - 1), isTrue);
      expect(hint(_p.testHintWindowDays), isFalse);
    });
  }
}
