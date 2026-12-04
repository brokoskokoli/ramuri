// Ortszeit nur über die Uhr: Jede Stelle, die Ortstage oder Ortszeiten bildet,
// folgt dem Versatz der Uhr, nicht der Zone des Prozesses. Die Uhren haben
// einen festen Versatz von +14 h bzw. −11 h, der von jeder Zone der
// Zeitzonen-Matrix des Gates abweicht (UTC, America/Los_Angeles,
// Pacific/Auckland); die Erwartungen sind UTC-Zeitpunkte.
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:core/fakes/fake_storage_goals.dart';
import 'package:core/fakes/fake_storage_settings.dart';
import 'package:test/test.dart';

import '../support/process_zone_clock.dart';

const _east = Duration(hours: 14);
const _west = Duration(hours: -11);

FakeClock _clock(DateTime now, Duration offset) =>
    FakeClock(now, utcOffset: offset);

PlanUnit _unit(DateTime day, PlanUnitKind kind) => PlanUnit(
  day: day,
  kind: kind,
  phase: PlanPhase.build,
  weekIndex: 0,
  minutes: 45,
  segments: const [],
);

class _Plans implements PlanRepository {
  _Plans(this.units);
  final List<PlanUnit> units;
  final asked = <(DateTime, DateTime)>[];

  @override
  Future<List<PlanUnit>> unitsBetween(DateTime from, DateTime to) async {
    asked.add((from, to));
    return [
      for (final u in units)
        if (!u.day.isBefore(from) && !u.day.isAfter(to)) u,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Texts implements ReminderTexts, MorningReminderTexts {
  @override
  String get channelName => 'Erinnerungen';
  @override
  String get title => 'Geplantes Training';
  @override
  String body(PlanUnitKind kind, int minuteOfDay) => kind.name;
  @override
  MorningReminderLabels get morningLabels => const MorningReminderLabels(
    channelName: 'Morgenmessung',
    title: 'Morgenmessung',
    body: 'Zeit für die Messung am Morgen.',
  );
}

/// Uhr mit Sommerzeit wie in Mitteleuropa 2026: +2 h vom 29.03. 01:00 UTC
/// bis 25.10. 01:00 UTC, sonst +1 h (Tage mit 23 h und 25 h).
class _DstClock extends FakeClock {
  _DstClock() : super(DateTime.utc(2026));

  @override
  Duration utcOffsetAt(DateTime at) {
    final u = at.toUtc();
    final summer =
        !u.isBefore(DateTime.utc(2026, 3, 29, 1)) &&
        u.isBefore(DateTime.utc(2026, 10, 25, 1));
    return Duration(hours: summer ? 2 : 1);
  }
}

void main() {
  group('Kalendertag von Zeitpunkten (calendar_day)', () {
    for (final (name, offset, midnight) in [
      // Mitternacht des 11.11. der Uhr-Zone als UTC-Zeitpunkt.
      ('+14 h', _east, DateTime.utc(2026, 11, 10, 10)),
      ('−11 h', _west, DateTime.utc(2026, 11, 11, 11)),
    ]) {
      test('$name: calendarDay kurz vor und nach Mitternacht der Uhr-Zone', () {
        final clock = _clock(midnight, offset);
        final before = midnight.subtract(const Duration(minutes: 1));
        expect(calendarDay(before, clock), DateTime.utc(2026, 11, 10));
        expect(calendarDay(midnight, clock), DateTime.utc(2026, 11, 11));
        expect(calendarDay(midnight, clock).isUtc, isTrue);
      });

      test('$name: daysBetween zählt Kalendertage der Uhr-Zone', () {
        final clock = _clock(midnight, offset);
        final before = midnight.subtract(const Duration(minutes: 1));
        // Zwei Minuten, aber ein Tageswechsel der Uhr-Zone.
        expect(
          daysBetween(before, midnight.add(const Duration(minutes: 1)), clock),
          1,
        );
        expect(daysBetween(midnight, before, clock), -1);
        // 23 h 58 min innerhalb desselben Ortstags: kein Tageswechsel.
        expect(
          daysBetween(
            midnight.add(const Duration(minutes: 1)),
            midnight.add(const Duration(hours: 23, minutes: 59)),
            clock,
          ),
          0,
        );
        expect(
          daysBetween(before, before.add(const Duration(days: 30)), clock),
          30,
        );
      });
    }

    test('Sommerzeit: 23-h-Tag (29.03.) und 25-h-Tag (25.10.) zählen je '
        'einen Kalendertag, ganzzahlig', () {
      final clock = _DstClock();
      // 00:30 Ortszeit am 29.03. (+1 h) und am 30.03. (+2 h): 23 h dazwischen.
      final a = DateTime.utc(2026, 3, 28, 23, 30);
      final b = DateTime.utc(2026, 3, 29, 22, 30);
      expect(calendarDay(a, clock), DateTime.utc(2026, 3, 29));
      expect(calendarDay(b, clock), DateTime.utc(2026, 3, 30));
      expect(daysBetween(a, b, clock), 1);
      // 00:30 Ortszeit am 25.10. (+2 h) und 23:30 am 25.10. (+1 h): 24 h
      // dazwischen, derselbe Kalendertag.
      final c = DateTime.utc(2026, 10, 24, 22, 30);
      final d = DateTime.utc(2026, 10, 25, 22, 30);
      expect(calendarDay(c, clock), DateTime.utc(2026, 10, 25));
      expect(calendarDay(d, clock), DateTime.utc(2026, 10, 25));
      expect(daysBetween(c, d, clock), 0);
      // Über beide Wechsel: Kalendertage, nicht Stunden / 24.
      expect(daysBetween(a, d, clock), 210);
    });
  });

  group('Ortszeit-Hilfen', () {
    test('Wanduhrzeit und Ortstag in der Zone der Uhr', () {
      final t = DateTime.utc(2026, 11, 10, 12);
      expect(localWallTime(t, _clock(t, _east)), DateTime.utc(2026, 11, 11, 2));
      expect(localCalendarDay(t, _clock(t, _east)), DateTime.utc(2026, 11, 11));
      expect(
        localCalendarDay(DateTime.utc(2026, 11, 10, 10), _clock(t, _west)),
        DateTime.utc(2026, 11, 9),
      );
    });

    test('localInstant: Ortszeit der Uhr als UTC-Zeitpunkt, mit Überlauf', () {
      final c = _clock(DateTime.utc(2026), _west);
      expect(
        localInstant(c, 2026, 11, 10, 6, 30),
        DateTime.utc(2026, 11, 10, 17, 30),
      );
      expect(localInstant(c, 2026, 12, 32), DateTime.utc(2027, 1, 1, 11));
    });

    test('localInstant in der Prozesszone wie DateTime(…) in allen '
        '30-min-Schritten der Tage mit Zonenwechsel und ihrer Nachbartage', () {
      final days = <DateTime>[
        DateTime.utc(2026, 1, 1),
        DateTime.utc(2026, 7, 1),
      ];
      for (
        var d = DateTime.utc(2026, 1, 1);
        d.year == 2026;
        d = d.add(const Duration(days: 1))
      ) {
        final a = DateTime(d.year, d.month, d.day).timeZoneOffset;
        final b = DateTime(d.year, d.month, d.day + 1).timeZoneOffset;
        if (a != b) {
          days.addAll([
            d.subtract(const Duration(days: 1)),
            d,
            d.add(const Duration(days: 1)),
          ]);
        }
      }
      var checked = 0;
      for (final d in days) {
        for (var m = 0; m < 24 * 60; m += 30) {
          final h = m ~/ 60, mi = m % 60;
          expect(
            localInstant(processZone, d.year, d.month, d.day, h, mi),
            DateTime(d.year, d.month, d.day, h, mi).toUtc(),
            reason: '$d $h:$mi',
          );
          checked++;
        }
      }
      expect(checked, greaterThanOrEqualTo(2 * 48));
    });
  });

  group('Tagesgrenzen (health_day_values)', () {
    test('localDayStart: Mitternacht der Uhr-Zone, auch kurz vor dem '
        'Tageswechsel', () {
      final now = DateTime.utc(2026, 11, 10, 12);
      expect(
        localDayStart(now, _clock(now, _east)),
        DateTime.utc(2026, 11, 10, 10),
      );
      expect(
        localDayStart(now, _clock(now, _west)),
        DateTime.utc(2026, 11, 10, 11),
      );
      // 10:30 UTC ist bei −11 h noch 23:30 des Vortags.
      final late = DateTime.utc(2026, 11, 10, 10, 30);
      expect(
        localDayStart(late, _clock(late, _west)),
        DateTime.utc(2026, 11, 9, 11),
      );
    });

    for (final (name, offset, first) in [
      ('+14 h', _east, DateTime.utc(2026, 11, 9, 10)),
      ('−11 h', _west, DateTime.utc(2026, 11, 9, 11)), // 22:00 des 9.11.
    ]) {
      test('localDayRanges $name: 24-h-Tage ab Mitternacht der Uhr-Zone', () {
        final now = DateTime.utc(2026, 11, 10, 9);
        final r = localDayRanges(now, 3, _clock(now, offset));
        expect(r.length, 3);
        expect(r.first.start, first);
        for (final d in r) {
          expect(d.end.difference(d.start), const Duration(hours: 24));
        }
        expect(r[1].start, r[0].end);
      });
    }
  });

  group('Readiness: Ortstag der Reihe (readiness_series)', () {
    const p = HealthProcessing();
    for (final (name, offset, today) in [
      ('+14 h', _east, DateTime.utc(2026, 11, 15)),
      ('−11 h', _west, DateTime.utc(2026, 11, 14)),
    ]) {
      test('$name: Tagesschlüssel und heute in der Zone der Uhr', () {
        final now = DateTime.utc(2026, 11, 14, 12);
        final clock = _clock(now, offset);
        final days = localDayRanges(
          now.subtract(const Duration(days: 28)),
          29,
          clock,
        );
        final samples = [
          for (var i = 0; i < days.length; i++)
            HealthSample(
              time: days[i].start.add(const Duration(hours: 7)),
              value: 55.0 + (i % 5) * 2,
              origin: 'app.a',
            ),
        ];
        final r = healthConnectRestingHrDeviation(
          processing: p,
          samples: samples,
          days: days,
          clock: clock,
        );
        expect(r.byDay.keys.last, today);
        expect(r.byDay.keys.first, today.subtract(const Duration(days: 28)));
        expect(r.z, isNotNull);
        final hrv = healthConnectHrvDeviation(
          processing: p,
          samples: [
            for (final d in days)
              HealthSample(
                time: d.start.add(const Duration(hours: 3)),
                value: 40,
                origin: 'app.a',
              ),
          ],
          sessions: [
            for (final d in days)
              SleepSession(
                origin: 'app.a',
                start: d.start.subtract(const Duration(hours: 2)),
                end: d.start.add(const Duration(hours: 6)),
              ),
          ],
          days: days,
          clock: clock,
        );
        expect(hrv.byDay.keys.last, today);
      });
    }
  });

  group('Morgen-Erinnerung (morning_reminder)', () {
    for (final (name, offset, now, expected) in [
      // 02:00 Ortszeit: heute 06:30.
      (
        '+14 h',
        _east,
        DateTime.utc(2026, 11, 10, 12),
        DateTime.utc(2026, 11, 10, 16, 30),
      ),
      // 01:00 Ortszeit: heute 06:30.
      (
        '−11 h',
        _west,
        DateTime.utc(2026, 11, 10, 12),
        DateTime.utc(2026, 11, 10, 17, 30),
      ),
      // 07:00 Ortszeit: morgen 06:30 (Tageswechsel).
      (
        '−11 h nach 06:30',
        _west,
        DateTime.utc(2026, 11, 10, 18),
        DateTime.utc(2026, 11, 11, 17, 30),
      ),
      // 23:30 Ortszeit des 10.11.: 06:30 des 11.11.
      (
        '+14 h vor Mitternacht',
        _east,
        DateTime.utc(2026, 11, 10, 9, 30),
        DateTime.utc(2026, 11, 10, 16, 30),
      ),
    ]) {
      test('$name: 06:30 in der Zone der Uhr', () {
        expect(
          nextMorningReminderAt(now, 6 * 60 + 30, _clock(now, offset)),
          expected,
        );
      });
    }

    test('Synchronisierung plant 06:30 der Uhr-Zone', () async {
      final session = await FakeStorage().open(Uint8List(32));
      final scheduler = FakeReminderScheduler(granted: true);
      final clock = _clock(DateTime.utc(2026, 11, 10, 12), _east);
      await const MorningReminderSettings(enabled: true)
          .save(session.settings, at: clock.now());
      await SettingsDeveloperModeStore(session.settings, clock).set(true);
      await syncMorningReminder(
        settings: session.settings,
        clock: clock,
        scheduler: scheduler,
        texts: _Texts(),
      );
      expect(scheduler.morningAt, DateTime.utc(2026, 11, 10, 16, 30));
    });
  });

  group('Trainings-Erinnerungen (training_reminders)', () {
    const s = ReminderSettings(enabled: true); // 18:00, Vorlauf 30 min
    final day = DateTime.utc(2026, 11, 12);

    for (final (name, offset, training) in [
      ('+14 h', _east, DateTime.utc(2026, 11, 12, 4)),
      ('−11 h', _west, DateTime.utc(2026, 11, 13, 5)),
    ]) {
      test('$name: Trainingszeit in der Zone der Uhr', () {
        final now = DateTime.utc(2026, 11, 1);
        final r = planTrainingReminders(
          units: [_unit(day, PlanUnitKind.long)],
          settings: s,
          now: now,
          clock: _clock(now, offset),
        );
        expect(r.single.trainingAt, training);
        expect(r.single.at, training.subtract(const Duration(minutes: 30)));
      });
    }

    // FR-0174: Erinnerungen bis zum Zieldatum. Das Zieldatum ist ein
    // Datumswert (UTC-Mitternacht, wie aus dem Speicher) und zählt als Tag,
    // nicht über eine Zone; „jetzt“ liegt so, dass Ortstag der Uhr und
    // UTC-Tag verschieden sind. Läse der Code das Zieldatum in der Zone des
    // Prozesses, fiele es nur westlich von UTC auf den Vortag; deshalb läuft
    // diese Datei in der Zeitzonen-Stufe des Gates auch unter einer Zone
    // westlich von UTC.
    for (final (name, offset, now) in [
      // 00:30 des 12.11. bei +14 h = 11.11. 10:30 UTC.
      ('+14 h', _east, DateTime.utc(2026, 11, 11, 10, 30)),
      // 23:30 des 12.11. bei −11 h = 13.11. 10:30 UTC.
      ('−11 h', _west, DateTime.utc(2026, 11, 13, 10, 30)),
    ]) {
      test('$name: Zieldatum 14.11.: Einheit am 14.11. mit Erinnerung, '
          'am 15.11. ohne', () {
        final r = planTrainingReminders(
          units: [
            _unit(DateTime.utc(2026, 11, 14), PlanUnitKind.long),
            _unit(DateTime.utc(2026, 11, 15), PlanUnitKind.easy),
          ],
          settings: s,
          now: now,
          planEnd: DateTime.utc(2026, 11, 14),
          clock: _clock(now, offset),
        );
        expect([for (final x in r) x.day], [DateTime.utc(2026, 11, 14)]);
      });
    }

    test('Vorlauf über Mitternacht: 00:15 minus 30 min ist 23:45 des '
        'Vortags der Uhr-Zone', () {
      final now = DateTime.utc(2026, 11, 1);
      final r = planTrainingReminders(
        units: [_unit(day, PlanUnitKind.long)],
        settings: const ReminderSettings(enabled: true, minuteOfDay: 15),
        now: now,
        clock: _clock(now, _west),
      );
      expect(r.single.trainingAt, DateTime.utc(2026, 11, 12, 11, 15));
      expect(r.single.at, DateTime.utc(2026, 11, 12, 10, 45));
    });

    for (final (name, offset, now, today, remindAt) in [
      // 02:00 des 12.11.; Einheit am 14.11. 18:00 − 30 min Ortszeit.
      (
        '+14 h',
        _east,
        DateTime.utc(2026, 11, 11, 12),
        DateTime.utc(2026, 11, 12),
        DateTime.utc(2026, 11, 14, 3, 30),
      ),
      // 18:00 des 10.11.; Einheit am 12.11. 18:00 − 30 min Ortszeit.
      (
        '−11 h',
        _west,
        DateTime.utc(2026, 11, 11, 5),
        DateTime.utc(2026, 11, 10),
        DateTime.utc(2026, 11, 13, 4, 30),
      ),
    ]) {
      test('$name: heute und Planungsfenster aus der Uhr-Zone', () {
        final last = today.add(const Duration(days: reminderHorizonDays));
        final r = planTrainingReminders(
          units: [
            _unit(last, PlanUnitKind.long),
            _unit(last.add(const Duration(days: 1)), PlanUnitKind.easy),
          ],
          settings: s,
          now: now,
          clock: _clock(now, offset),
        );
        expect([for (final x in r) x.day], [last]);
      });

      test('$name: Synchronisierung fragt den Plan ab dem Ortstag der Uhr '
          'und plant die Trainingszeit der Uhr-Zone', () async {
        final data = FakeStorageData()..goal = _goal();
        final settings = FakeSettingsStore(data);
        await s.save(settings, at: now);
        final scheduler = FakeReminderScheduler(granted: true);
        final unitDay = today.add(const Duration(days: 2));
        final plans = _Plans([_unit(unitDay, PlanUnitKind.long)]);
        await syncTrainingReminders(
          settings: settings,
          goals: FakeGoalStore(data),
          plans: plans,
          scheduler: scheduler,
          clock: _clock(now, offset),
          texts: _Texts(),
        );
        expect(plans.asked.single.$1, today);
        expect(scheduler.scheduled.single.at, remindAt);
      });
    }
  });
}

TrainingGoal _goal() => TrainingGoal(
  type: GoalType.open,
  runDays: const {1, 3, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.yes,
);
