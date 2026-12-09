import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/measure/morning_trend_screen.dart';
import 'package:running_app/features/readiness/readiness_today.dart';

import 'app_harness.dart';
import 'history_summary_test.dart' show seedRun;
import 'support/settle_storage.dart';

// Verdrahtung der Auslöser „veränderter Erholungszustand“ in der App
// (FR-0157, FR-0158, Teil „3 (Erholung)“): Import neuer Gesundheitsdaten,
// Morgenmessung von „Heute“ und Wochenprüfung beim Öffnen von „Heute“ lockern
// bei „adaptiv“ und niedrigem Wert die harte Einheit von heute. Ziel, Plan
// und Gesundheitsreihen sind ausgedacht.

final Uint8List _appKey = Uint8List.fromList(List.filled(32, 7));

/// Mittwoch, Anlage des Plans (UTC, Versatz 0).
final _d0 = DateTime.utc(2026, 11, 11);
DateTime _day(int n) => _d0.add(Duration(days: n));

TrainingGoal _goal() => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: DateTime.utc(2027, 6, 1),
  runDays: const {2, 4, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.yes,
);

PlanRepository _plans(StorageSession s) => (s as PlanStorage).plans;

DateTime _at(DateTime day, int days, int h) =>
    day.add(Duration(days: days, hours: h));

/// HRV (03:00), Ruhepuls (07:00) und Schlaf (22:00 bis 06:00) für die 28
/// Tage vor [today] und heute; heute HRV niedrig, Ruhepuls hoch, kurze
/// Nacht. [first] und [last] begrenzen die Tage (relativ zu [today]).
List<HealthRecord> _records(DateTime today, {int first = -28, int last = 0}) =>
    [
      for (var day = first; day <= last; day++) ...[
        HealthRecord(
          kind: HealthDataKind.sleep,
          id: 'sleep-${day + 28}',
          origin: 'test.app',
          start: _at(today, day - 1, day == 0 ? 3 : 22),
          end: _at(today, day, 6),
        ),
        HealthRecord(
          kind: HealthDataKind.hrvRmssd,
          id: 'hrv-${day + 28}',
          origin: 'test.app',
          start: _at(today, day, 3),
          end: _at(today, day, 3),
          value: day == 0 ? 30.0 : 46.0 + ((day + 28) % 5) * 2,
          unit: 'ms',
        ),
        HealthRecord(
          kind: HealthDataKind.restingHeartRate,
          id: 'rhr-${day + 28}',
          origin: 'test.app',
          start: _at(today, day, 7),
          end: _at(today, day, 7),
          value: day == 0 ? 66.0 : 54.0 + ((day + 28) % 4),
          unit: 'bpm',
        ),
      ],
    ];

Future<void> _store(StorageSession s, List<HealthRecord> records) async {
  final h = (s as HealthStorage).health;
  await h.upsertSleep([
    for (final r in records)
      if (r.kind == HealthDataKind.sleep) r,
  ]);
  await h.upsertValues([
    for (final r in records)
      if (r.kind != HealthDataKind.sleep) r,
  ]);
}

Future<void> _consent(StorageSession s, Clock c, Set<HealthDataKind> kinds) =>
    Future.wait([
      for (final k in kinds)
        ConsentService(s.consents, c).grant(healthSourceKey(k)),
    ]);

/// Speicher vor dem Start: Einrichtung erledigt, Ziel und Plan vom Mittwoch
/// [_d0], Modus „adaptiv“; die Uhr steht um 09:00 am Tag der ersten harten
/// Einheit ab [from]. Mit [checked] ist die Wochenprüfung heute erledigt.
Future<(StorageSession, DateTime)> _preopen(
  Device d, {
  int from = 1,
  bool checked = true,
}) async {
  d.clock.set(_day(0).add(const Duration(hours: 8)));
  final s = await d.storage.open(_appKey);
  await s.settings.set(SettingKeys.setupDone, '1', at: d.clock.now());
  await (s as GoalStorage).goals.save(_goal(), today: _day(0));
  await recalculatePlan(
    plans: _plans(s),
    settings: s.settings,
    trigger: PlanTrigger.create,
    today: _day(0),
    now: d.clock.now(),
    inputs: PlanInputs.forNewGoal(
      _goal(),
      _day(0),
    ).copyWith(startWeeklyMinutes: 180),
    warning: (s as WarningStorage).warning,
  );
  DateTime? hard;
  for (var n = from; n < from + 28 && hard == null; n++) {
    final u = await _plans(s).unitOn(_day(n));
    if (u != null && u.isHard && recoveryEasable(u)) hard = _day(n);
  }
  d.clock.set(hard!.add(const Duration(hours: 9)));
  if (checked) {
    await s.settings.set(planLastCheckDayKey, isoDay(hard), at: d.clock.now());
  }
  await SettingsPlanAdaptationStore(s.settings)
      .set(PlanAdaptationMode.adaptive, at: d.clock.now());
  return (s, hard);
}

/// Health Connect mit Einwilligung für alles; liefert für jede Art die
/// Sätze aus [records].
class _Port implements HealthConnectPort {
  _Port(this.records);
  final List<HealthRecord> records;

  @override
  Future<HealthSdkStatus> sdkStatus() async => HealthSdkStatus.available;

  @override
  Future<Set<HealthDataKind>> grantedKinds() async =>
      HealthDataKind.values.toSet();

  @override
  Future<Set<HealthDataKind>> requestPermissions(
    Set<HealthDataKind> kinds,
  ) async => kinds;

  @override
  Future<bool> openInstall() async => true;

  @override
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  }) async => HealthPage([
    for (final r in records)
      if (r.kind == kind) r,
  ], null);
}

const _allKinds = {
  HealthDataKind.hrvRmssd,
  HealthDataKind.restingHeartRate,
  HealthDataKind.sleep,
};

/// Lässt Speicher und Import zur Ruhe kommen und baut neu, ohne
/// Echtzeit-Pausen ([settleStorage]).
Future<void> _settle(WidgetTester tester) async {
  await settleStorage(tester, what: 'Speicher und Import ruhig');
  await tester.pumpAndSettle();
}

Future<PlanUnit> _unit(WidgetTester tester, StorageSession s, DateTime day) =>
    tester.runAsync(() => _plans(s).unitOn(day)).then((u) => u!);

Future<List<PlanVersionRecord>> _history(
  WidgetTester tester,
  StorageSession s,
) => tester.runAsync(() => _plans(s).history()).then((h) => h!);

/// Kamera-Morgenmessung um 07:[minute] am Tag [day] mit Gerät [model]
/// (Entwicklermodus).
MorningMeasurement _cam(
  Clock clock,
  DateTime day, {
  required double bpm,
  required double rmssd,
  SleepBand? band,
  String model = 'M1',
  int minute = 0,
}) {
  final at = day.add(Duration(hours: 7, minutes: minute));
  return MorningMeasurement(
    measuredAt: at,
    utcOffset: clock.utcOffsetAt(at),
    posture: RestingPosture.lying,
    deviceManufacturer: 'H',
    deviceModel: model,
    method: 'ppg',
    methodVersion: 1,
    quality: PpgQuality.good,
    restingHrBpm: bpm,
    rmssdMs: rmssd,
    timingNoiseMs: 5,
    cameraIntervalsMs: const [],
    beforeValidation: false,
    outsideWindow: false,
    sleepBand: band,
  );
}

/// Morgenmessungen der Kamera an den 28 Tagen vor [today] und heute, ohne
/// Health Connect. Ohne Schlafangabe hat heute keinen Wert; mit „unter 5 h“
/// fällt er auf „erhöhte Belastung“, mit „über 8 h“ bleibt er „normal“.
/// Liefert die Kennung der heutigen Messung.
Future<int> _seedCamera(
  StorageSession s,
  Clock clock,
  DateTime today, {
  SleepBand? band,
}) async {
  final m = (s as MorningStorage).morning;
  for (var n = -28; n < 0; n++) {
    await m.add(
      _cam(
        clock,
        today.add(Duration(days: n)),
        bpm: 54.0 + ((n + 28) % 4),
        rmssd: 46.0 + ((n + 28) % 5) * 2,
      ),
    );
  }
  await SettingsDeveloperModeStore(s.settings, clock).set(true);
  return m.add(_cam(clock, today, bpm: 55, rmssd: 46, band: band));
}

/// Startet die App (Health Connect ohne neue Sätze: kein Import-Auslöser)
/// und öffnet die Detailseite der Erholung von „Heute“.
Future<void> _openDetail(WidgetTester tester, Device d) async {
  d.healthConnect = _Port(const []);
  await d.start(tester, const Locale('de'));
  await _settle(tester);
  await _tapKey(tester, 'readiness_where_from');
  expect(find.byKey(const Key('readiness_detail')), findsOneWidget);
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await _settle(tester);
}

/// Wählt auf der Detailseite über „Schlaf angeben“ bzw. „ändern“ die Stufe
/// [band] und schließt das Blatt.
Future<void> _enterSleep(
  WidgetTester tester,
  SleepBand band, {
  String button = 'readiness_detail_enter_sleep',
}) async {
  await _tapKey(tester, button);
  expect(find.byKey(const Key('readiness_sleep_sheet')), findsOneWidget);
  await _tapKey(tester, 'readiness_sleep_${band.code}');
  await _tapKey(tester, 'readiness_sleep_done');
}

Future<SleepBand?> _band(WidgetTester tester, StorageSession s, int id) =>
    tester
        .runAsync((s as MorningStorage).morning.list)
        .then((l) => l!.singleWhere((e) => e.id == id).value.sleepBand);

/// Meldet der App das Gerät der Kamera-Messungen (Hersteller „H“, Modell
/// „M1“), damit „Morgenwerte“ deren Reihe zeigt; andere Aufrufe des Kanals
/// bleiben ohne Gegenstelle wie sonst im Test.
void _deviceInfo(WidgetTester tester) {
  const channel = MethodChannel('ramuri/permissions');
  final m = tester.binding.defaultBinaryMessenger;
  m.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'deviceInfo') {
      return {'manufacturer': 'H', 'model': 'M1'};
    }
    throw MissingPluginException();
  });
  addTearDown(() => m.setMockMethodCallHandler(channel, null));
}

/// Öffnet „Morgenwerte“ über die Karte auf „Heute“.
Future<void> _openValues(WidgetTester tester) async {
  await _tapKey(tester, 'morning_card_history');
  expect(find.byType(MorningTrendScreen), findsOneWidget);
}

/// Wählt auf „Morgenwerte“ die Messung um [at] als gültige des Tages.
Future<void> _chooseOnValues(WidgetTester tester, DateTime at) async {
  await _tapKey(tester, 'morning_choose_${at.millisecondsSinceEpoch}');
  await _tapKey(tester, 'morning_choose_confirm');
}

/// Absolvierte Einheit vor [today]: ordnet der ersten Einheit seit [_d0] einen
/// Lauf zu und liefert sie.
Future<PlanUnit> _doneBefore(StorageSession s, DateTime today) async {
  final unit = (await _plans(
    s,
  ).unitsBetween(_d0, today)).firstWhere((u) => u.day.isBefore(today));
  final run = await seedRun(s, unit.day.add(const Duration(hours: 7)));
  await _plans(s).assignRun(unit.id!, run, expectedRunId: null);
  return (await _plans(s).unitOn(unit.day))!;
}

/// Zweite Messung desselben Geräts um 07:30 am Tag [day] mit hohem Ruhepuls
/// und niedriger RMSSD: als gültige gewählt senkt sie den Wert.
MorningMeasurement _low(Clock clock, DateTime day) =>
    _cam(clock, day, bpm: 70, rmssd: 26, minute: 30);

void main() {
  test('die Reihen ergeben heute einen niedrigen Wert', () async {
    final d = Device();
    final (s, today) = await _preopen(d);
    await _store(s, _records(today));
    await _consent(s, d.clock, _allKinds);
    final snap = await loadReadinessToday(
      session: s,
      clock: d.clock,
      recalculation: RecalculationService(
        session: s,
        clock: d.clock,
        calculation: ValueCalculationService(
          algorithms: AlgorithmRegistry.standard(),
          session: s,
          clock: d.clock,
        ),
      ),
    );
    expect(snap?.today, today);
    expect(snap?.result.band, ReadinessBand.elevatedLoad);
  });

  group('Import neuer Gesundheitsdaten (ReadyRoot)', () {
    testWidgets('„adaptiv“, Import bringt einen niedrigen Wert: die harte '
        'Einheit von heute wird locker (feedback, Grund readiness)', (
      tester,
    ) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        await _consent(r.$1, d.clock, _allKinds);
        return r;
      }))!;
      final hard = await _unit(tester, s, today);
      final versions = (await _history(tester, s)).length;
      d.healthConnect = _Port(_records(today));
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      final history = await _history(tester, s);
      expect(history.length, greaterThan(versions));
      expect(history.last.trigger, PlanTrigger.feedback);
      expect(history.last.reason, planReasonReadiness);
      final now = await _unit(tester, s, today);
      expect(now.kind, PlanUnitKind.easy);
      expect(now.minutes, hard.minutes);
      await d.stop(tester);
    });

    testWidgets('„adaptiv“, Import ohne neue Sätze: die Einheit bleibt hart', (
      tester,
    ) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        await _consent(r.$1, d.clock, _allKinds);
        return r;
      }))!;
      final versions = (await _history(tester, s)).length;
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await d.stop(tester);
    });
  });

  testWidgets('Morgenmessung über „Erholung“ auf „Heute“: nach dem Schließen '
      'wird die harte Einheit von heute locker', (tester) async {
    final d = Device();
    // Heute fehlen noch alle Werte; die Detailseite bietet dafür die
    // Morgenmessung an (Kamera im Entwicklermodus).
    final (s, today) = (await tester.runAsync(() async {
      final r = await _preopen(d);
      await _store(r.$1, _records(r.$2, last: -1));
      await _consent(r.$1, d.clock, _allKinds);
      await SettingsDeveloperModeStore(r.$1.settings, d.clock).set(true);
      return r;
    }))!;
    d.ppgCamera = FakePpgCamera();
    // Health Connect erreichbar, aber ohne neue Sätze: kein Auslöser.
    d.healthConnect = _Port(const []);
    await d.start(tester, const Locale('de'));
    await _settle(tester);
    // Ohne Auslöser bleibt die Einheit hart.
    expect((await _unit(tester, s, today)).isHard, isTrue);
    await tester.ensureVisible(find.byKey(const Key('readiness_where_from')));
    await tester.tap(find.byKey(const Key('readiness_where_from')));
    await _settle(tester);
    final start = find.byKey(const Key('readiness_detail_start_morning_hrv'));
    await tester.ensureVisible(start);
    await tester.tap(start);
    await _settle(tester);
    expect(
      find.byKey(const Key('readiness_detail')).hitTestable(),
      findsNothing,
    );
    expect((await _unit(tester, s, today)).isHard, isTrue);
    // Während die Messseite offen ist, kommen die Werte von heute dazu (der
    // Wert fällt); die Messseite schließen, ohne zu messen.
    await tester.runAsync(() => _store(s, _records(today, first: 0)));
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await _settle(tester);
    final history = await _history(tester, s);
    expect(history.last.trigger, PlanTrigger.feedback);
    expect(history.last.reason, planReasonReadiness);
    expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
    await d.stop(tester);
  });

  testWidgets('Wochenprüfung beim Öffnen von „Heute“ (FR-0158): bei '
      '„adaptiv“ und niedrigem Wert wird die harte Einheit von heute locker', (
    tester,
  ) async {
    final d = Device();
    final (s, today) = (await tester.runAsync(() async {
      final r = await _preopen(d, checked: false);
      await _store(r.$1, _records(r.$2));
      await _consent(r.$1, d.clock, _allKinds);
      expect(
        weeklyCheckDue(await r.$1.settings.get(planLastCheckDayKey), r.$2),
        isTrue,
      );
      return r;
    }))!;
    await d.start(tester, const Locale('de'));
    await _settle(tester);
    final history = await _history(tester, s);
    expect(history.last.trigger, PlanTrigger.feedback);
    expect(history.last.reason, planReasonReadiness);
    expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
    expect(
      await tester.runAsync(() => s.settings.get(planLastCheckDayKey)),
      isoDay(today),
    );
    await d.stop(tester);
  });
  group('Schlafangabe über „Erholung“ auf „Heute“ (PAR-164K)', () {
    testWidgets('„adaptiv“, die Stufe senkt den Wert auf „erhöhte '
        'Belastung“: die harte Einheit von heute wird locker', (tester) async {
      final d = Device();
      final (s, today, id) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        final id = await _seedCamera(r.$1, d.clock, r.$2);
        return (r.$1, r.$2, id);
      }))!;
      final hard = await _unit(tester, s, today);
      final versions = (await _history(tester, s)).length;
      await _openDetail(tester, d);
      // Ohne Schlafangabe kein Wert, keine Lockerung.
      expect((await _unit(tester, s, today)).isHard, isTrue);
      expect((await _history(tester, s)).length, versions);
      await _enterSleep(tester, SleepBand.under5);
      expect(await _band(tester, s, id), SleepBand.under5);
      final history = await _history(tester, s);
      expect(history.length, versions + 1);
      expect(history.last.trigger, PlanTrigger.feedback);
      expect(history.last.reason, planReasonReadiness);
      final now = await _unit(tester, s, today);
      expect(now.kind, PlanUnitKind.easy);
      expect(now.minutes, hard.minutes);
      // Die Detailseite bleibt offen und lädt wie bisher neu.
      expect(find.byKey(const Key('readiness_detail')), findsOneWidget);
      await d.stop(tester);
    });

    testWidgets('„fix“, gleiche Stufe: der Plan bleibt unverändert', (
      tester,
    ) async {
      final d = Device();
      final (s, today, id) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        await SettingsPlanAdaptationStore(r.$1.settings)
            .set(PlanAdaptationMode.fixed, at: d.clock.now());
        final id = await _seedCamera(r.$1, d.clock, r.$2);
        return (r.$1, r.$2, id);
      }))!;
      final versions = (await _history(tester, s)).length;
      await _openDetail(tester, d);
      await _enterSleep(tester, SleepBand.under5);
      expect(await _band(tester, s, id), SleepBand.under5);
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await d.stop(tester);
    });

    testWidgets('„adaptiv“, die Stufe hält den Wert „normal“: die Einheit '
        'bleibt hart; danach geändert auf „unter 5 h“: locker', (tester) async {
      final d = Device();
      final (s, today, id) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        final id = await _seedCamera(r.$1, d.clock, r.$2);
        return (r.$1, r.$2, id);
      }))!;
      final versions = (await _history(tester, s)).length;
      await _openDetail(tester, d);
      await _enterSleep(tester, SleepBand.over8);
      expect(await _band(tester, s, id), SleepBand.over8);
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      // Angabe ändern: dieselbe Prüfung läuft nach dem Ändern.
      await _enterSleep(
        tester,
        SleepBand.under5,
        button: 'readiness_detail_change_sleep',
      );
      expect(await _band(tester, s, id), SleepBand.under5);
      final history = await _history(tester, s);
      expect(history.length, versions + 1);
      expect(history.last.reason, planReasonReadiness);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      await d.stop(tester);
    });

    testWidgets('zwei Geräte mit Stufe: Abwählen auf „Heute“ entfernt die '
        'Stufe an beiden, die spätere rückt nicht nach', (tester) async {
      final d = Device();
      // Gerät M1 um 7:00 mit „über 8 h“ (zählt, Wert „normal“), Gerät M2 um
      // 7:30 mit „unter 5 h“ (würde den Wert senken).
      final (s, today, a, b) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        final a = await _seedCamera(r.$1, d.clock, r.$2, band: SleepBand.over8);
        final b = await (r.$1 as MorningStorage).morning.add(
          _cam(
            d.clock,
            r.$2,
            bpm: 55,
            rmssd: 46,
            band: SleepBand.under5,
            model: 'M2',
            minute: 30,
          ),
        );
        return (r.$1, r.$2, a, b);
      }))!;
      await _openDetail(tester, d);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await _enterSleep(
        tester,
        SleepBand.over8,
        button: 'readiness_detail_change_sleep',
      );
      expect(await _band(tester, s, a), isNull);
      expect(await _band(tester, s, b), isNull);
      expect(
        find.byKey(const Key('readiness_detail_missing_sleep')),
        findsOneWidget,
      );
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await d.stop(tester);
    });

    testWidgets('Speichern scheitert: keine Prüfung, das Blatt meldet den '
        'Fehler wie bisher', (tester) async {
      final d = Device();
      // Die heutige Messung trägt schon „unter 5 h“: der Wert ist niedrig,
      // aber seit dem Start lief keine Prüfung. Jede Prüfung würde die
      // Einheit darum lockern, auch nach dem Fehler unten.
      final (s, today, id) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        final id = await _seedCamera(
          r.$1,
          d.clock,
          r.$2,
          band: SleepBand.under5,
        );
        return (r.$1, r.$2, id);
      }))!;
      final versions = (await _history(tester, s)).length;
      await _openDetail(tester, d);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await _tapKey(tester, 'readiness_detail_change_sleep');
      // Die Messung liegt jetzt unter einer anderen Kennung: der Wert bleibt,
      // das Speichern an der alten Kennung scheitert.
      final data = d.storage.data;
      final moved = data.nextMorningId++;
      data.morning[moved] = data.morning.remove(id)!;
      await _tapKey(tester, 'readiness_sleep_${SleepBand.over8.code}');
      expect(find.byKey(const Key('readiness_sleep_failed')), findsOneWidget);
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      // Gegenprobe im selben Blatt: mit der alten Kennung speichert die
      // nächste Auswahl, und die Prüfung läuft genau einmal (neue Fassung).
      data.morning[id] = data.morning.remove(moved)!;
      await _tapKey(tester, 'readiness_sleep_${SleepBand.from5to6.code}');
      expect(find.byKey(const Key('readiness_sleep_failed')), findsNothing);
      await _tapKey(tester, 'readiness_sleep_done');
      expect(find.byKey(const Key('readiness_detail')), findsOneWidget);
      expect(await _band(tester, s, id), SleepBand.from5to6);
      expect((await _history(tester, s)).length, versions + 1);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      await d.stop(tester);
    });
  });

  group('Wahl der gültigen Morgenmessung auf „Morgenwerte“ (PAR-160K)', () {
    /// Speicher mit Plan, 28 Tagen Kamera-Messungen und heute zwei Messungen:
    /// 07:00 „über 8 h“ (zählt, Wert „normal“) und 07:30 [_low]; dazu eine
    /// absolvierte Einheit vor heute.
    Future<(StorageSession, DateTime, PlanUnit)> seed(
      WidgetTester tester,
      Device d, {
      PlanAdaptationMode mode = PlanAdaptationMode.adaptive,
    }) async => (await tester.runAsync(() async {
      final r = await _preopen(d, from: 3);
      await SettingsPlanAdaptationStore(r.$1.settings)
          .set(mode, at: d.clock.now());
      await _seedCamera(r.$1, d.clock, r.$2, band: SleepBand.over8);
      await (r.$1 as MorningStorage).morning.add(_low(d.clock, r.$2));
      final done = await _doneBefore(r.$1, r.$2);
      return (r.$1, r.$2, done);
    }))!;

    Future<void> start(WidgetTester tester, Device d) async {
      _deviceInfo(tester);
      d.ppgCamera = FakePpgCamera();
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
    }

    DateTime at(DateTime day, int minute) =>
        day.add(Duration(hours: 7, minutes: minute));

    testWidgets('„adaptiv“: Umwahl auf die niedrige Messung lockert die harte '
        'Einheit von heute genau einmal; zurück bleibt die Lockerung', (
      tester,
    ) async {
      final d = Device();
      final (s, today, done) = await seed(tester, d);
      final versions = (await _history(tester, s)).length;
      final hard = await _unit(tester, s, today);
      await start(tester, d);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      expect((await _history(tester, s)).length, versions);
      await _openValues(tester);
      await _chooseOnValues(tester, at(today, 30));
      var history = await _history(tester, s);
      expect(history.length, versions + 1);
      expect(history.last.trigger, PlanTrigger.feedback);
      expect(history.last.reason, planReasonReadiness);
      final eased = await _unit(tester, s, today);
      expect(eased.kind, PlanUnitKind.easy);
      expect(eased.minutes, hard.minutes);
      // Zurück zur ersten: keine weitere Fassung, die Lockerung bleibt.
      await _chooseOnValues(tester, at(today, 0));
      history = await _history(tester, s);
      expect(history.length, versions + 1);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      // Die absolvierte Einheit bleibt, wie sie war.
      final after = await _unit(tester, s, done.day);
      expect(after.kind, done.kind);
      expect(after.minutes, done.minutes);
      expect(after.runId, done.runId);
      await d.stop(tester);
    });

    testWidgets('„fix“: Umwahl schreibt keine Fassung', (tester) async {
      final d = Device();
      final (s, today, _) = await seed(
        tester,
        d,
        mode: PlanAdaptationMode.fixed,
      );
      final versions = (await _history(tester, s)).length;
      await start(tester, d);
      await _openValues(tester);
      await _chooseOnValues(tester, at(today, 30));
      expect(
        find.descendant(
          of: find.byKey(
            Key('morning_row_${at(today, 30).millisecondsSinceEpoch}'),
          ),
          matching: find.text('zählt'),
        ),
        findsOneWidget,
      );
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await d.stop(tester);
    });

    testWidgets('„adaptiv“: Umwahl an einem vergangenen Tag schreibt keine '
        'Fassung', (tester) async {
      final d = Device();
      final (s, today, done) = await seed(tester, d);
      final yesterday = today.subtract(const Duration(days: 1));
      await tester.runAsync(
        () => (s as MorningStorage).morning.add(_low(d.clock, yesterday)),
      );
      final versions = (await _history(tester, s)).length;
      await start(tester, d);
      await _openValues(tester);
      await _chooseOnValues(tester, at(yesterday, 30));
      expect(
        find.descendant(
          of: find.byKey(
            Key('morning_row_${at(yesterday, 30).millisecondsSinceEpoch}'),
          ),
          matching: find.text('zählt'),
        ),
        findsOneWidget,
      );
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      expect((await _unit(tester, s, done.day)).runId, done.runId);
      await d.stop(tester);
    });
  });

  group('Nachtrag „Kraft Beine/Hüfte“ (PAR-241, FR-0157 „zusätzliches '
      'Training“)', () {
    Future<void> openHistory(WidgetTester tester) async {
      await _tapKey(tester, 'home_history');
    }

    /// Formular: Art, Stufe (nur Beine) und Anstrengung, dann speichern.
    Future<void> fill(
      WidgetTester tester, {
      required String kind,
      String? level,
      bool minutes = false,
    }) async {
      await _tapKey(tester, 'manual_kind_$kind');
      if (level != null) await _tapKey(tester, 'manual_leg_level_$level');
      if (minutes) {
        await tester.enterText(find.byKey(const Key('manual_minutes')), '45');
        await tester.pump();
        await _tapKey(tester, 'manual_rpe_7');
      }
      await _tapKey(tester, 'manual_save');
    }

    Future<int> storedId(WidgetTester tester, StorageSession s) =>
        tester.runAsync(s.manualTrainings.list).then((l) => l!.single.id);

    testWidgets('Anlegen (Tag gestern), Ändern und Löschen im Verlauf: der '
        'Plan zeigt ohne Neustart den neuen Stand; unveränderter Stand '
        'schreibt keine Fassung', (tester) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() => _preopen(d)))!;
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await openHistory(tester);
      // Anlegen mit Tag gestern.
      await _tapKey(tester, 'manual_add');
      await _tapKey(tester, 'manual_date');
      await tester.tap(find.text('${today.day - 1}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await _settle(tester);
      await fill(
        tester,
        kind: 'strength_legs',
        level: 'moderate',
        minutes: true,
      );
      await _settle(tester);
      var history = await _history(tester, s);
      expect(history.last.reason, planReasonLegTraining);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      final id = await storedId(tester, s);
      Future<void> edit({required String kind, String? level}) async {
        await _tapKey(tester, 'manual_training_$id');
        await fill(tester, kind: kind, level: level);
        await _settle(tester);
      }

      // Unverändert (gleiche Stufe gespeichert): keine Fassung.
      final versions = history.length;
      await edit(kind: 'strength_legs', level: 'moderate');
      expect(await _history(tester, s), hasLength(versions));
      // Ändern auf „leicht“: die harte Einheit kommt zurück.
      await edit(kind: 'strength_legs', level: 'light');
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await edit(kind: 'strength_legs', level: 'hard');
      expect((await _unit(tester, s, today)).isHard, isFalse);
      // Art „Kraft Oberkörper/Rumpf“: zurück.
      await edit(kind: 'strength_upper');
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await edit(kind: 'strength_legs', level: 'hard');
      expect((await _unit(tester, s, today)).isHard, isFalse);
      // Löschen: zurück.
      await _tapKey(tester, 'manual_delete_$id');
      await _tapKey(tester, 'manual_delete_confirm');
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      history = await _history(tester, s);
      expect(history.last.reason, planReasonLegTraining);
      await d.stop(tester);
    });

    testWidgets('Stufe im Verlauf von „hart“ auf „mittel“ geändert, gleiche '
        'Tage gelockert: die Karte auf der Plan-Seite nennt ohne Neustart '
        'das mittlere Beintraining', (tester) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() => _preopen(d)))!;
      d.healthConnect = _Port(const []);
      // Morgen keine harte Einheit: „hart“ und „mittel“ von gestern lockern
      // dieselben Tage, nur die Begründung ändert sich.
      final tomorrow = await tester.runAsync(
        () => _plans(s).unitOn(today.add(const Duration(days: 1))),
      );
      expect(tomorrow?.isHard, isNot(isTrue));
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      await openHistory(tester);
      await _tapKey(tester, 'manual_add');
      await _tapKey(tester, 'manual_date');
      await tester.tap(find.text('${today.day - 1}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await _settle(tester);
      await fill(tester, kind: 'strength_legs', level: 'hard', minutes: true);
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isFalse);
      final versions = (await _history(tester, s)).length;
      final id = await storedId(tester, s);
      await _tapKey(tester, 'manual_training_$id');
      await fill(tester, kind: 'strength_legs', level: 'moderate');
      await _settle(tester);
      final history = await _history(tester, s);
      expect(history, hasLength(versions + 1));
      expect(history.last.reason, planReasonLegTraining);
      expect((await _unit(tester, s, today)).isHard, isFalse);
      await _tapKey(tester, 'home_plan');
      await _settle(tester);
      expect(find.byKey(const Key('plan_change_card')), findsOneWidget);
      final reason = tester
          .widget<Text>(find.byKey(const Key('plan_change_reason')))
          .data!;
      expect(reason, startsWith('Nach deinem mittleren Beintraining am '));
      expect(reason, isNot(contains('harten')));
      await d.stop(tester);
    });

    testWidgets('Nachtrag aus dem Lauf-Ablauf („Andere Sportart“ ohne '
        'Pulssensor) als Beintraining von gestern: die harte Einheit von '
        'heute wird locker', (tester) async {
      final d = Device()..runViaSensors = true;
      final (s, today) = (await tester.runAsync(() => _preopen(d)))!;
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await _tapKey(tester, 'home_start_run');
      await _tapKey(tester, 'treadmill_mode_sport');
      await tester.ensureVisible(
        find.byKey(const Key('other_sport_manual_entry')),
      );
      await _tapKey(tester, 'other_sport_manual_entry');
      await _tapKey(tester, 'manual_date');
      await tester.tap(find.text('${today.day - 1}'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await _settle(tester);
      await fill(
        tester,
        kind: 'strength_legs',
        level: 'moderate',
        minutes: true,
      );
      await _settle(tester);
      expect((await _history(tester, s)).last.reason, planReasonLegTraining);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      await d.stop(tester);
    });

    testWidgets('„Als Training übernehmen“ aus Health Connect als Beintraining '
        'von gestern: die harte Einheit von heute wird locker', (tester) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() async {
        final r = await _preopen(d);
        final start = r.$2.subtract(const Duration(hours: 6));
        await (r.$1 as HealthStorage).health.upsertExercises([
          HealthRecord(
            kind: HealthDataKind.exercise,
            id: 'hc-legs-1',
            origin: 'com.example.fitness',
            start: start,
            end: start.add(const Duration(minutes: 40)),
            exerciseType: 70,
          ),
        ]);
        return r;
      }))!;
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await openHistory(tester);
      await _tapKey(tester, 'hc_hc-legs-1');
      await _tapKey(tester, 'health_take');
      await _tapKey(tester, 'manual_rpe_7');
      await fill(tester, kind: 'strength_legs', level: 'moderate');
      await _settle(tester);
      expect((await _history(tester, s)).last.reason, planReasonLegTraining);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      await d.stop(tester);
    });
  });

  group('Morgenfrage „Beine“ auf „Heute“ (PAR-244, FR-0225)', () {
    Future<void> tapLevel(WidgetTester tester, int n) async {
      await tester.ensureVisible(find.byKey(Key('home_legs_level_$n')));
      await tester.tap(find.byKey(Key('home_legs_level_$n')));
      await _settle(tester);
    }

    testWidgets('Setzen auf 5, Ändern auf 3, wieder 5 und Löschen: der Plan '
        'zeigt ohne Neustart den neuen Stand; Grund legFeeling', (
      tester,
    ) async {
      final d = Device();
      final (s, today) = (await tester.runAsync(() => _preopen(d)))!;
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await tapLevel(tester, 5);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      expect((await _history(tester, s)).last.reason, planReasonLegFeeling);
      await tapLevel(tester, 3);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      expect((await _history(tester, s)).last.reason, planReasonLegFeeling);
      await tapLevel(tester, 5);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      // Erneutes Tippen auf die gewählte Stufe löscht die Angabe.
      await tapLevel(tester, 5);
      expect(
        await tester.runAsync(
          () => (s as LegFeelingStorage).legFeelings.legFeeling(today),
        ),
        isNull,
      );
      expect((await _unit(tester, s, today)).isHard, isTrue);
      // Angabe 4: keine Fassung.
      final versions = (await _history(tester, s)).length;
      await tapLevel(tester, 4);
      expect(await _history(tester, s), hasLength(versions));
      expect((await _unit(tester, s, today)).isHard, isTrue);
      await d.stop(tester);
    });
  });

  // FR-0157, FR-0216, PAR-173: Tagesmessung über die Karte auf „Heute“
  // („Jetzt messen“). Nach der Rückkehr zeigt „Heute“ ohne Bereichswechsel
  // den neuen Stand; die Prüfung des Plans läuft genau einmal.
  group('Tagesmessung über die Karte auf „Heute“', () {
    /// Plan mit harter Einheit heute, Modus [mode], 28 Tage Kamera-Messungen
    /// vor heute, keine von heute.
    Future<(StorageSession, DateTime)> seed(
      WidgetTester tester,
      Device d,
      PlanAdaptationMode mode,
    ) async => (await tester.runAsync(() async {
      final r = await _preopen(d);
      await SettingsPlanAdaptationStore(r.$1.settings)
          .set(mode, at: d.clock.now());
      final m = (r.$1 as MorningStorage).morning;
      for (var n = -28; n < 0; n++) {
        await m.add(
          _cam(
            d.clock,
            r.$2.add(Duration(days: n)),
            bpm: 54.0 + ((n + 28) % 4),
            rmssd: 46.0 + ((n + 28) % 5) * 2,
          ),
        );
      }
      return r;
    }))!;

    Future<void> start(WidgetTester tester, Device d) async {
      d.ppgCamera = FakePpgCamera();
      d.healthConnect = _Port(const []);
      await d.start(tester, const Locale('de'));
      await _settle(tester);
    }

    /// „Jetzt messen“; bei offener Messseite speichert der Test die Messung
    /// von heute mit „unter 5 h“ (Wert „erhöhte Belastung“), dann zurück.
    Future<void> measureLow(
      WidgetTester tester,
      Device d,
      StorageSession s,
      DateTime today,
    ) async {
      await _tapKey(tester, 'morning_card_start');
      expect(find.byKey(const Key('morning_start')), findsOneWidget);
      await tester.runAsync(
        () => (s as MorningStorage).morning.add(
          _cam(d.clock, today, bpm: 55, rmssd: 46, band: SleepBand.under5),
        ),
      );
      await _tapKey(tester, 'measure_back');
      expect(find.byKey(const Key('morning_start')), findsNothing);
    }

    String? value() {
      final f = find.byKey(const Key('readiness_value'));
      return f.evaluate().isEmpty
          ? null
          : (f.evaluate().single.widget as Text).data;
    }

    testWidgets('„fix“, harte Einheit: nach der Rückkehr steht die '
        'Empfehlung ohne Bereichswechsel, keine neue Fassung', (tester) async {
      final d = Device();
      final (s, today) = await seed(tester, d, PlanAdaptationMode.fixed);
      final versions = (await _history(tester, s)).length;
      await start(tester, d);
      expect(find.byKey(const Key('plan_adapt_recommendation')), findsNothing);
      expect(find.byKey(const Key('readiness_value')), findsNothing);

      await measureLow(tester, d, s, today);
      expect(
        find.byKey(const Key('plan_adapt_recommendation')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('readiness_card_case_number')),
        findsOneWidget,
      );
      expect((await _history(tester, s)).length, versions);
      expect((await _unit(tester, s, today)).isHard, isTrue);
      final shown = value();

      // Frischer Aufbau mit denselben Daten: derselbe Stand.
      await d.stop(tester);
      await start(tester, d);
      expect(
        find.byKey(const Key('plan_adapt_recommendation')),
        findsOneWidget,
      );
      expect(value(), shown);
      expect((await _history(tester, s)).length, versions);
      await d.stop(tester);
    });

    testWidgets('„adaptiv“: genau eine neue Fassung, danach „Plan angepasst“ '
        'und die Erholung mit der heutigen Messung', (tester) async {
      final d = Device();
      final (s, today) = await seed(tester, d, PlanAdaptationMode.adaptive);
      final versions = (await _history(tester, s)).length;
      await start(tester, d);
      expect(find.byKey(const Key('plan_change_card')), findsNothing);
      expect(find.byKey(const Key('readiness_value')), findsNothing);

      await measureLow(tester, d, s, today);
      final history = await _history(tester, s);
      expect(history.length, versions + 1);
      expect(history.last.trigger, PlanTrigger.feedback);
      expect(history.last.reason, planReasonReadiness);
      expect((await _unit(tester, s, today)).kind, PlanUnitKind.easy);
      expect(find.byKey(const Key('plan_change_card')), findsOneWidget);
      expect(
        find.byKey(const Key('readiness_card_case_number')),
        findsOneWidget,
      );
      final shown = value();
      expect(shown, isNotNull);

      // Frischer Aufbau: derselbe Wert, keine weitere Fassung.
      await d.stop(tester);
      await start(tester, d);
      expect(find.byKey(const Key('plan_change_card')), findsOneWidget);
      expect(value(), shown);
      expect((await _history(tester, s)).length, versions + 1);
      await d.stop(tester);
    });
  });
}
