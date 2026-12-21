import 'package:core/core.dart';
import 'package:test/test.dart';

import 'readiness/readiness_c2_helpers.dart' as h;

void main() {
  final empty = computeReadiness(h.inputs());
  final good = computeReadiness(
    h.inputs(hrvZ: 1.5, rhrZ: 1.5, hours: 9, tsb: 0, wellbeing: 5),
  );
  final regular = [
    for (var i = 1; i <= 5; i++)
      BatterySession(hoursAgo: 96.0 * i, minutes: 40, km: 6, effort: 3),
  ];

  test('Abstandstag verhindert Tempo, ohne den Wert zu ändern', () {
    final normal = estimateBattery(good, regular)!;
    final easy = estimateBattery(good, regular, easyToday: true)!;
    expect(normal.advice, RunAdvice.steady);
    expect(easy.advice, RunAdvice.easy);
    expect(easy.value, normal.value);
  });

  test('Keine Schätzung ohne verwertbare Daten im Zeitfenster', () {
    expect(estimateBattery(empty, []), isNull);
    expect(
      estimateBattery(empty, const [
        BatterySession(hoursAgo: -1, minutes: 30),
        BatterySession(hoursAgo: 28 * 24, minutes: 30),
        BatterySession(hoursAgo: 2, minutes: 0),
      ]),
      isNull,
    );
  });

  test(
    'Ohne Tagesform bleibt die Schätzung vorläufig und das Tempo locker',
    () {
      for (final day in [empty, computeReadiness(h.inputs(hours: 9))]) {
        final result = estimateBattery(day, regular)!;
        expect(result.partial, isTrue);
        expect(result.value, lessThanOrEqualTo(65));
        expect(result.advice, RunAdvice.easy);
        expect(result.minutes, lessThan(40));
      }
    },
  );

  test('Strecke, Dauer und Anstrengung erhöhen den Abzug jeweils einzeln', () {
    int debit({double km = 5, double minutes = 30, double effort = 4}) =>
        estimateBattery(good, [
          BatterySession(hoursAgo: 0, minutes: minutes, km: km, effort: effort),
        ])!.debit;
    expect(debit(km: 8), greaterThan(debit()));
    expect(debit(minutes: 50), greaterThan(debit()));
    expect(debit(effort: 8), greaterThan(debit()));
  });

  test('Der Abzug klingt mit der Zeit ab, bei hoher Last bleibt der Wert positiv oder null', () {
    BodyBattery after(double hours) => estimateBattery(good, [
      BatterySession(hoursAgo: hours, minutes: 30, effort: 4),
    ])!;
    expect(after(18).debit, after(0).debit ~/ 2);
    expect(after(18).hours, lessThan(after(0).hours));
    expect(after(48).hours, 0);
    expect(after(48).value, greaterThan(after(0).value));
    expect(
      estimateBattery(
        good,
        List.filled(
          3,
          const BatterySession(hoursAgo: 1, minutes: 120, effort: 10),
        ),
      )!.value,
      0,
    );
  });

  test(
    'Tempo nur mit Laufpraxis, guter Tagesform und Abstand zur harten Einheit',
    () {
      final steady = estimateBattery(good, regular)!;
      expect(steady.advice, RunAdvice.steady);
      expect(steady.minutes, 40);
      expect(steady.tomorrow, RunAdvice.rest);
      expect(estimateBattery(good, [])!.advice, RunAdvice.easy);
      expect(
        estimateBattery(
          computeReadiness(
            h.inputs(hrvZ: 1.5, rhrZ: 1.5, hours: 9, tsb: 0, wellbeing: 1),
          ),
          regular,
        )!.advice,
        isNot(RunAdvice.steady),
      );
      BodyBattery afterHard(double hours) => estimateBattery(good, [
        ...regular,
        BatterySession(hoursAgo: hours, minutes: 30, effort: 8),
      ])!;
      expect(afterHard(20).advice, RunAdvice.rest);
      expect(afterHard(30).advice, RunAdvice.easy);
      expect(afterHard(49).advice, RunAdvice.steady);
    },
  );

  test('Anderes Training kostet Energie, zählt aber nicht als Lauf', () {
    final result = estimateBattery(good, [
      ...regular,
      const BatterySession(
        hoursAgo: 14,
        minutes: 30,
        today: true,
        isRun: false,
      ),
    ])!;
    expect(result.runCount, regular.length);
    expect(result.debit, greaterThan(estimateBattery(good, regular)!.debit));
    expect(result.advice, RunAdvice.rest);
    expect(result.tomorrow, isNot(RunAdvice.rest));
  });
}
