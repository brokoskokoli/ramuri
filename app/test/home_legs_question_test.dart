import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/data_changes.dart';
import 'package:running_app/features/home/home_screen.dart';
import 'package:running_app/features/home/legs_question_card.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';
import 'package:running_app/features/plan/plan_recovery_trigger.dart';
import 'package:running_app/features/readiness/readiness_service.dart';
import 'package:running_app/features/readiness/readiness_today.dart';
import 'package:running_app/features/recalculation/recalculation_controller.dart';
import 'package:running_app/features/run/run_ports.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';
import 'package:running_app/features/settings/app_settings.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/l10n/app_localizations_de.dart';
import 'package:running_app/l10n/app_localizations_en.dart';
import 'package:running_app/offload_scope.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';

// Morgenfrage „Beine“ auf „Heute“ (FR-0225, PAR-243): freiwillig, zu jeder
// Uhrzeit des Ortstags, nur mit Plan und ohne Warnsignal; eine Angabe gilt für
// den Ortstag der Uhr beim Tippen, ist bis zum Ende des Tages änderbar und
// abwählbar und ist nie ein Warnsignal (FR-0203). Alle Werte sind erfunden.

final Uint8List _appKey = Uint8List.fromList(List.filled(32, 7));

final _created = DateTime.utc(2026, 11, 2, 12);
final _day = DateTime.utc(2026, 11, 11);

/// Ortszeit am 11.11.2026 (Versatz der Uhr wird abgezogen).
DateTime _at(int hour, int minute, {Duration offset = Duration.zero}) =>
    DateTime.utc(2026, 11, 11, hour, minute).subtract(offset);

TrainingGoal _goal() => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: DateTime.utc(2027, 3, 14),
  runDays: const {1, 3, 5},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.yes,
);

Finder _key(String k) => find.byKey(Key(k));

/// Speicher vor dem Start: Einrichtung erledigt, mit [plan] Ziel und Plan,
/// mit [warning] ein gemeldetes Warnsignal. Uhr danach auf [now].
Future<StorageSession> _preopen(
  Device d, {
  required DateTime now,
  bool plan = true,
  bool warning = false,
  Duration offset = Duration.zero,
}) async {
  d.clock.utcOffset = offset;
  d.clock.set(_created);
  final s = await d.storage.open(_appKey);
  await s.settings.set(SettingKeys.setupDone, '1', at: DateTime.utc(2026));
  if (plan) {
    final c = PlanController(
      session: s,
      clock: d.clock,
      reader: PlanDataReader(
        session: s,
        clock: d.clock,
        loadRuns: () async => const [],
      ),
    );
    expect(await c.saveGoal(_goal()), PlanActionResult.done);
    c.dispose();
  }
  d.clock.set(now);
  if (warning) {
    await (s as WarningStorage).warning.set(
      WarningSignal(reportedOn: _day, source: WarningSource.manual),
    );
  }
  return s;
}

LegFeelingStore _legs(StorageSession s) => (s as LegFeelingStorage).legFeelings;

/// Gewählte Stufe der Karte (1–5) oder `null`.
int? _selected(WidgetTester tester) {
  for (var n = 1; n <= 5; n++) {
    final on = find.descendant(
      of: _key('home_legs_level_$n'),
      matching: find.byType(FilledButton),
    );
    if (on.evaluate().isNotEmpty) return n;
  }
  return null;
}

Future<void> _tapLevel(WidgetTester tester, int n) async {
  await tester.ensureVisible(_key('home_legs_level_$n'));
  await tester.tap(_key('home_legs_level_$n'));
  await tester.pumpAndSettle();
}

/// Neuer Prozess auf demselben Speicher, Uhr auf [now].
Future<void> _restart(Device d, WidgetTester tester, DateTime now) async {
  await d.stop(tester);
  d.clock.set(now);
  await d.start(tester, const Locale('de'));
}

/// Zählt die Prüfungen des Plans statt sie zu rechnen.
class _CountingTrigger extends PlanRecoveryTrigger {
  _CountingTrigger(StorageSession s, Clock clock)
    : super(session: s, clock: clock, readinessToday: (_) async => null);

  int calls = 0;

  @override
  Future<bool> recheck() async {
    calls++;
    return false;
  }
}

/// „Heute“ allein, mit einem zählenden Auslöser der Planprüfung.
Future<_CountingTrigger> _pumpHome(
  WidgetTester tester,
  StorageSession s,
  FakeClock clock,
) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final trigger = _CountingTrigger(s, clock);
  final recalculation = RecalculationController(
    RecalculationService(
      session: s,
      clock: clock,
      calculation: ValueCalculationService(
        session: s,
        clock: clock,
        algorithms: AlgorithmRegistry.standard(),
      ),
    ),
  );
  addTearDown(recalculation.dispose);
  final sensors = SensorManager(sensor: FakeHeartRateSensor(), clock: clock);
  addTearDown(sensors.dispose);
  final settings = await AppSettings.load(s.settings, clock);
  final holder = AppSettingsHolder()..attach(settings);
  await tester.pumpWidget(
    AppSettingsScope(
      holder: holder,
      child: MaterialApp(
        theme: RamuriTheme.light,
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OffloadScope(
          offload: inlineOffload,
          child: PlanRecoveryScope(
            trigger: trigger,
            child: Scaffold(
              body: HomeScreen(
                session: s,
                clock: clock,
                permissions: FakePermissionStatus(),
                recalculation: recalculation,
                runPorts: RunPorts(
                  access: FakeLocationAccess(),
                  location: FakeLocationSource(),
                ),
                sensors: sensors,
                changes: DataChanges(),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return trigger;
}

/// Legt sich um den Speicher der Sitzung; mit [fail] wirft `setLegFeeling`,
/// mit [pending] wartet es auf diesen Abschluss.
class _FlakyLegStore implements LegFeelingStore {
  _FlakyLegStore(this._inner);

  final LegFeelingStore _inner;
  bool fail = false;
  Completer<void>? pending;
  int writes = 0;

  @override
  Future<LegFeeling?> legFeeling(DateTime day) => _inner.legFeeling(day);

  @override
  Future<void> setLegFeeling(DateTime day, LegFeeling? value) async {
    writes++;
    final wait = pending;
    if (wait != null) await wait.future;
    if (fail) throw StateError('Speicher nicht erreichbar');
    await _inner.setLegFeeling(day, value);
  }

  @override
  Future<List<(DateTime, LegFeeling)>> legFeelings() => _inner.legFeelings();
}

/// Karte allein auf einem Scaffold (mit ScaffoldMessenger).
Widget _cardApp(
  LegFeelingStore store,
  Clock clock, {
  required VoidCallback onChanged,
  Locale locale = const Locale('de'),
}) => MaterialApp(
  theme: RamuriTheme.light,
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: SingleChildScrollView(
      child: LegsQuestionCard(
        store: store,
        clock: clock,
        onChanged: onChanged,
        onReport: () {},
      ),
    ),
  ),
);

/// Ob Stufe [n] laut Semantics ausgewählt ist.
bool _semanticsSelected(WidgetTester tester, int n) =>
    tester
        .getSemantics(_key('home_legs_level_$n'))
        .getSemanticsData()
        .flagsCollection
        .isSelected ==
    Tristate.isTrue;

/// Entfernt einen sichtbaren Hinweis, damit ein neuer erkennbar ist.
Future<void> _clearSnack(WidgetTester tester) async {
  tester
      .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
      .removeCurrentSnackBar();
  await tester.pumpAndSettle();
}

void main() {
  group('Karte, ganzer Tag', () {
    for (final (h, m) in [(0, 0), (3, 59), (11, 0), (23, 59)]) {
      testWidgets('$h:$m ohne Angabe: Karte steht, ohne Auswahl', (
        tester,
      ) async {
        final d = Device();
        await _preopen(d, now: _at(h, m));
        await d.start(tester, const Locale('de'));
        expect(_key('home_legs_card'), findsOneWidget);
        expect(
          find.text(
            'Wie fühlen sich deine Beine heute an (Muskelkater, Schwere)?',
          ),
          findsOneWidget,
        );
        expect(_selected(tester), isNull);
      });
    }

    testWidgets('Angabe um 07:00 steht um 15:00 und ist änderbar', (
      tester,
    ) async {
      final d = Device();
      await _preopen(d, now: _at(7, 0));
      await d.start(tester, const Locale('de'));
      await _tapLevel(tester, 2);
      await _restart(d, tester, _at(15, 0));
      expect(_selected(tester), 2);
      await _tapLevel(tester, 4);
      expect(_selected(tester), 4);
      expect(await _legs(d.session).legFeeling(_day), LegFeeling.worse);
    });

    testWidgets('Angabe um 23:58, Uhr auf 00:02: Karte ohne Auswahl, '
        'Vortag bleibt gespeichert', (tester) async {
      final d = Device();
      await _preopen(d, now: _at(23, 58));
      await d.start(tester, const Locale('de'));
      await _tapLevel(tester, 5);
      await _restart(d, tester, _at(24, 2));
      expect(_key('home_legs_card'), findsOneWidget);
      expect(_selected(tester), isNull);
      final legs = _legs(d.session);
      expect(await legs.legFeeling(_day), LegFeeling.muchWorse);
      expect(await legs.legFeeling(DateTime.utc(2026, 11, 12)), isNull);
    });

    testWidgets('Prozess über Mitternacht: alte Auswahl zählt nicht, '
        'Tippen gilt für den neuen Tag', (tester) async {
      final d = Device();
      await _preopen(d, now: _at(23, 59));
      await d.start(tester, const Locale('de'));
      await _tapLevel(tester, 3);
      expect(_selected(tester), 3);
      d.clock.set(_at(24, 1));
      // Fortsetzen der App lädt „Heute“ für den neuen Tag.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_selected(tester), isNull);
      // Erneut „wie sonst“: neue Angabe für den 12., keine Löschung des 11.
      await _tapLevel(tester, 3);
      final legs = _legs(d.session);
      expect(await legs.legFeeling(_day), LegFeeling.usual);
      expect(
        await legs.legFeeling(DateTime.utc(2026, 11, 12)),
        LegFeeling.usual,
      );
    });

    testWidgets('gespeicherter Eintrag morning.window 6-9 ändert nichts', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d, now: _at(11, 0));
      await s.settings.set('morning.window', '6-9', at: _at(11, 0));
      await d.start(tester, const Locale('de'));
      expect(_key('home_legs_card'), findsOneWidget);
      await _restart(d, tester, _at(23, 59));
      expect(_key('home_legs_card'), findsOneWidget);
    });
  });

  group('Karte, Bedingungen', () {
    testWidgets('ohne Plan keine Karte', (tester) async {
      final d = Device();
      await _preopen(d, now: _at(11, 0), plan: false);
      await d.start(tester, const Locale('de'));
      expect(_key('home_create_goal'), findsOneWidget);
      expect(_key('home_legs_card'), findsNothing);
    });

    testWidgets('Karte steht unter „Heute geplant“ und dem Startknopf', (
      tester,
    ) async {
      final d = Device();
      await _preopen(d, now: _at(11, 0));
      await d.start(tester, const Locale('de'));
      final card = tester.getTopLeft(_key('home_legs_card')).dy;
      expect(
        card,
        greaterThan(tester.getBottomLeft(_key('home_today_title')).dy),
      );
      expect(
        card,
        greaterThan(tester.getBottomLeft(_key('home_start_run')).dy),
      );
    });

    testWidgets('mit aktivem Warnsignal keine Karte', (tester) async {
      final d = Device();
      await _preopen(d, now: _at(11, 0), warning: true);
      await d.start(tester, const Locale('de'));
      expect(_key('home_legs_card'), findsNothing);
    });

    testWidgets('ohne Morgenmessung, Kamera und Health Connect: Karte steht, '
        'Stufen mit 48 dp und Screenreader-Label', (tester) async {
      final d = Device();
      expect(d.ppgCamera, isNull);
      expect(d.healthConnect, isNull);
      await _preopen(d, now: _at(11, 0));
      await d.start(tester, const Locale('de'));
      expect(_key('home_legs_card'), findsOneWidget);
      const labels = [
        'viel besser als sonst',
        'besser als sonst',
        'wie sonst',
        'schlechter als sonst',
        'viel schlechter als sonst',
      ];
      var lastY = double.negativeInfinity;
      for (var n = 1; n <= 5; n++) {
        final f = _key('home_legs_level_$n');
        expect(tester.getSize(f).height, greaterThanOrEqualTo(48));
        final y = tester.getTopLeft(f).dy;
        expect(y, greaterThan(lastY), reason: 'Reihenfolge 1–5');
        lastY = y;
        expect(
          tester.getSemantics(f).label,
          'Stufe $n von 5: ${labels[n - 1]}',
        );
      }
      expect(
        tester.getSize(_key('home_legs_report')).height,
        greaterThanOrEqualTo(48),
      );
    });
  });

  group('Antworten', () {
    testWidgets('5 speichert, 3 ersetzt, 3 erneut löscht; jede Änderung '
        'prüft den Plan', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final d = Device();
      final s = await _preopen(d, now: _at(11, 0));
      clock.set(_at(11, 0));
      final trigger = await _pumpHome(tester, s, clock);
      final legs = _legs(s);
      expect(_key('home_legs_card'), findsOneWidget);
      expect(trigger.calls, 0, reason: 'ohne Antwort keine Prüfung');
      await _tapLevel(tester, 5);
      expect(await legs.legFeeling(_day), LegFeeling.muchWorse);
      expect(_selected(tester), 5);
      expect(trigger.calls, 1);
      // Stufe 5 allein ist nie ein Warnsignal (FR-0203).
      expect(await (s as WarningStorage).warning.read(), isNull);
      expect(_key('home_legs_card'), findsOneWidget);
      await _tapLevel(tester, 3);
      expect(await legs.legFeeling(_day), LegFeeling.usual);
      expect(_selected(tester), 3);
      expect(trigger.calls, 2);
      await _tapLevel(tester, 3);
      expect(await legs.legFeeling(_day), isNull);
      expect(_selected(tester), isNull);
      expect(trigger.calls, 3);
      expect(await legs.legFeelings(), isEmpty);
    });
  });

  group('Mitternacht und Zeitzone', () {
    testWidgets('Karte allein über Mitternacht, ohne Neuladen: Auswahl des '
        'Vortags zählt nicht, Tippen speichert für den neuen Tag', (
      tester,
    ) async {
      final clock = FakeClock(_at(23, 59));
      final s = await FakeStorage().open(_appKey);
      final legs = _legs(s);
      var changes = 0;
      Widget card() => MaterialApp(
        theme: RamuriTheme.light,
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: LegsQuestionCard(
              store: legs,
              clock: clock,
              onChanged: () => changes++,
              onReport: () {},
            ),
          ),
        ),
      );
      await tester.pumpWidget(card());
      await tester.pumpAndSettle();
      await _tapLevel(tester, 3);
      expect(_selected(tester), 3);
      clock.set(_at(24, 1));
      // Neuer Aufbau ohne Neuladen: die Angabe vom 11. ist nicht die heutige.
      await tester.pumpWidget(card());
      expect(_selected(tester), isNull);
      // „wie sonst“ erneut: neue Angabe für den 12., keine Löschung.
      await _tapLevel(tester, 3);
      expect(await legs.legFeelings(), [
        (_day, LegFeeling.usual),
        (DateTime.utc(2026, 11, 12), LegFeeling.usual),
      ]);
      expect(_selected(tester), 3);
      expect(changes, 2);
    });

    for (final offset in const [Duration(hours: -8), Duration(hours: 14)]) {
      testWidgets('Versatz ${offset.inHours} h: 23:59 gehört zu diesem Tag, '
          'um 00:01 keine Angabe', (tester) async {
        final d = Device();
        await _preopen(
          d,
          now: _at(23, 59, offset: offset),
          offset: offset,
        );
        await d.start(tester, const Locale('de'));
        await _tapLevel(tester, 4);
        final legs = _legs(d.session);
        expect(await legs.legFeelings(), [(_day, LegFeeling.worse)]);
        await _restart(d, tester, _at(24, 1, offset: offset));
        expect(_selected(tester), isNull);
        expect(await legs.legFeeling(DateTime.utc(2026, 11, 12)), isNull);
        expect(await legs.legFeelings(), [(_day, LegFeeling.worse)]);
      });
    }

    testWidgets('nach einem Zonenwechsel gilt der Ortstag der Uhr beim '
        'Antworten', (tester) async {
      final d = Device();
      // 20:00 UTC am 11.: in UTC noch der 11., bei +14 h schon der 12.
      await _preopen(d, now: DateTime.utc(2026, 11, 11, 20));
      await d.start(tester, const Locale('de'));
      expect(_key('home_legs_card'), findsOneWidget);
      d.clock.utcOffset = const Duration(hours: 14);
      await _tapLevel(tester, 1);
      expect(await _legs(d.session).legFeelings(), [
        (DateTime.utc(2026, 11, 12), LegFeeling.muchBetter),
      ]);
    });
  });

  group('Beschwerden', () {
    testWidgets('„Beschwerden melden“ öffnet den Ablauf; Abbrechen meldet '
        'nichts, Angabe 5 allein ist kein Warnsignal', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final d = Device();
      final s = await _preopen(d, now: _at(11, 0));
      final trigger = await _pumpHome(tester, s, clock);
      await _tapLevel(tester, 5);
      expect(await (s as WarningStorage).warning.read(), isNull);
      await tester.ensureVisible(_key('home_legs_report'));
      await tester.tap(_key('home_legs_report'));
      await tester.pumpAndSettle();
      expect(_key('plan_warning_dialog'), findsOneWidget);
      await tester.tap(_key('plan_warning_cancel'));
      await tester.pumpAndSettle();
      expect(_key('plan_warning_dialog'), findsNothing);
      expect(await (s as WarningStorage).warning.read(), isNull);
      expect(_key('home_legs_card'), findsOneWidget);
      expect(trigger.calls, 1, reason: 'nur die Angabe 5');
    });

    testWidgets('Bestätigen meldet das Warnsignal; danach keine Karte', (
      tester,
    ) async {
      final clock = FakeClock(_at(11, 0));
      final d = Device();
      final s = await _preopen(d, now: _at(11, 0));
      await _pumpHome(tester, s, clock);
      await tester.ensureVisible(_key('home_legs_report'));
      await tester.tap(_key('home_legs_report'));
      await tester.pumpAndSettle();
      await tester.tap(_key('plan_warning_confirm'));
      await tester.pumpAndSettle();
      expect(await (s as WarningStorage).warning.read(), isNotNull);
      expect(_key('home_legs_card'), findsNothing);
    });
  });

  // FR-0225, PAR-243: Die Angabe geht in keinen Teil der Readiness ein
  // (PAR-169 bis PAR-171K). Zwei feste Fälle, jeweils ohne und mit Angabe 5
  // für heute: einer mit Zahl und Band, einer mit eingeschränkter
  // Einschätzung. Die Uhr trägt den Versatz der Zone des Prozesses, weil die
  // Readiness die Ortstage in dieser Zone bildet (Zeitzonen-Matrix des Gates).
  group('Keine Readiness', () {
    final now = DateTime(2026, 11, 14, 12).toUtc();
    final offset = now.toLocal().timeZoneOffset;
    final today = DateTime.utc(2026, 11, 14);
    DateTime at(int i, int h) => DateTime(2026, 10, 17 + i, h).toUtc();

    Future<StorageSession> open() => FakeStorage().open(_appKey);

    String snapshotText(ReadinessSnapshot? r) {
      if (r == null) return 'null';
      final x = r.result;
      return [
        r.today,
        x.state,
        x.value,
        x.band,
        x.level,
        x.levelReasons.map((e) => e.code).toList(),
        x.explanation.code,
        x.explanation.drivers,
        x.capped,
        x.factors
            .map((f) => (f.id, f.source, f.weight, f.score, f.mark))
            .toList(),
        x.missing,
        x.blockers,
        x.facts.map((f) => (f.kind, f.source, f.z, f.hours)).toList(),
        x.markedFacts.map((f) => (f.kind, f.source, f.z)).toList(),
        x.missingReasons,
        r.extended,
      ].join('|');
    }

    /// Lädt ohne und mit Angabe 5 für heute; liefert beide Snapshots.
    Future<(ReadinessSnapshot?, ReadinessSnapshot?)> withAndWithout(
      StorageSession s,
      Future<ReadinessSnapshot?> Function() load,
    ) async {
      final before = await load();
      await _legs(s).setLegFeeling(today, LegFeeling.muchWorse);
      expect(await _legs(s).legFeeling(today), LegFeeling.muchWorse);
      final after = await load();
      return (before, after);
    }

    test('Fall mit Zahl (Health Connect, Einwilligung): Wert, Band und '
        'Stufe gleich', () async {
      final clock = FakeClock(now, utcOffset: offset);
      final s = await open();
      final h = (s as HealthStorage).health;
      await h.upsertValues([
        for (var i = 0; i < 29; i++)
          HealthRecord(
            kind: HealthDataKind.hrvRmssd,
            id: 'hrv$i',
            origin: 'app.a',
            start: at(i, 3),
            end: at(i, 3),
            value: 40.0 + (i % 6) * 3,
            unit: 'ms',
          ),
        for (var i = 0; i < 29; i++)
          HealthRecord(
            kind: HealthDataKind.restingHeartRate,
            id: 'rhr$i',
            origin: 'app.a',
            start: at(i, 7),
            end: at(i, 7),
            value: 55.0 + (i % 5) * 2,
            unit: 'bpm',
          ),
      ]);
      await h.upsertSleep([
        for (var i = 0; i < 29; i++)
          HealthRecord(
            kind: HealthDataKind.sleep,
            id: 'sl$i',
            origin: 'app.a',
            start: at(i - 1, 22),
            end: at(i, 6),
          ),
      ]);
      for (final k in const [
        HealthDataKind.hrvRmssd,
        HealthDataKind.restingHeartRate,
        HealthDataKind.sleep,
      ]) {
        await s.consents.set(healthSourceKey(k), ConsentState.granted, at: now);
      }
      final recalculation = RecalculationService(
        session: s,
        clock: clock,
        calculation: ValueCalculationService(
          session: s,
          clock: clock,
          algorithms: AlgorithmRegistry.standard(),
        ),
      );
      final (before, after) = await withAndWithout(
        s,
        () => loadReadinessToday(
          session: s,
          clock: clock,
          recalculation: recalculation,
        ),
      );
      expect(before!.result.state, ReadinessState.number);
      expect(before.result.value, isNotNull);
      expect(before.result.band, isNotNull);
      expect(after!.result.state, ReadinessState.number);
      expect(after.result.value, before.result.value);
      expect(after.result.band, before.result.band);
      expect(after.result.level, before.result.level);
      expect(snapshotText(after), snapshotText(before));
    });

    test('Fall mit eingeschränkter Einschätzung (Kamera, gesperrt): '
        'Tatsachen gleich', () async {
      final clock = FakeClock(now, utcOffset: offset);
      final s = await open();
      for (var i = 0; i < 29; i++) {
        final t = DateTime(2026, 10, 17 + i, 7);
        await (s as MorningStorage).morning.add(
          MorningMeasurement(
            measuredAt: t.toUtc(),
            utcOffset: t.timeZoneOffset,
            posture: RestingPosture.lying,
            deviceManufacturer: 'H',
            deviceModel: 'M1',
            method: 'ppg',
            methodVersion: 1,
            quality: PpgQuality.good,
            restingHrBpm: 55.0 + (i % 5) * 2,
            rmssdMs: 40.0 + (i % 6) * 3,
            timingNoiseMs: 10,
            cameraIntervalsMs: const [],
            beforeValidation: false,
            outsideWindow: false,
          ),
        );
      }
      // Morgenmessung freigeschaltet, aber ohne Opt-in und mit „nicht
      // bestandenem“ Ruhepuls: beide Kamerareihen sind nur markierte
      // Tatsachen (PAR-171K), die Einschätzung bleibt eingeschränkt.
      final service = ReadinessService(
        session: s,
        clock: clock,
        validationState: const {
          ValidationQuantity.restingHr: ValidationState.failed,
          ValidationQuantity.lnRmssdSupine: ValidationState.passed,
        },
      );
      final (before, after) = await withAndWithout(s, service.load);
      expect(before!.result.state, ReadinessState.limited);
      expect(before.result.value, isNull);
      expect(before.result.markedFacts, isNotEmpty);
      expect(after!.result.state, ReadinessState.limited);
      expect(after.result.value, isNull);
      expect(snapshotText(after), snapshotText(before));
    });
  });

  // FR-0225: Scheitert das Speichern, meldet die Karte es ohne Inhalt.
  group('Speicherfehler', () {
    const failedDe = 'Die Angabe konnte nicht gespeichert werden.';

    testWidgets('ohne Angabe: Stufe 4 scheitert, Hinweis, keine Auswahl', (
      tester,
    ) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      final store = _FlakyLegStore(_legs(s))..fail = true;
      var changes = 0;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      await _tapLevel(tester, 4);
      expect(store.writes, 1);
      expect(_key('home_legs_save_failed'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('home_legs_save_failed'),
          matching: find.text(failedDe),
        ),
        findsOneWidget,
      );
      for (var n = 1; n <= 5; n++) {
        expect(_semanticsSelected(tester, n), isFalse, reason: 'Stufe $n');
      }
      expect(_selected(tester), isNull);
      expect(changes, 0);
      expect(await _legs(s).legFeeling(_day), isNull);
    });

    testWidgets('gespeicherte Stufe 2: Abwählen und Ersetzen scheitern, '
        'je ein Hinweis, Stufe 2 bleibt', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      await _legs(s).setLegFeeling(_day, LegFeeling.better);
      final store = _FlakyLegStore(_legs(s))..fail = true;
      var changes = 0;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      expect(_semanticsSelected(tester, 2), isTrue);

      // Abwählen.
      await _tapLevel(tester, 2);
      expect(_key('home_legs_save_failed'), findsOneWidget);
      expect(_semanticsSelected(tester, 2), isTrue);
      expect(_selected(tester), 2);
      await _clearSnack(tester);
      expect(_key('home_legs_save_failed'), findsNothing);

      // Ersetzen.
      await _tapLevel(tester, 5);
      expect(_key('home_legs_save_failed'), findsOneWidget);
      expect(_semanticsSelected(tester, 2), isTrue);
      expect(_semanticsSelected(tester, 5), isFalse);
      expect(_selected(tester), 2);
      expect(store.writes, 2);
      expect(changes, 0);
      expect(await _legs(s).legFeeling(_day), LegFeeling.better);
    });

    testWidgets('nach dem Fehler kein onChanged; danach speichert ein Tippen, '
        'ruft onChanged einmal und zeigt keinen neuen Hinweis', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      final store = _FlakyLegStore(_legs(s))..fail = true;
      var changes = 0;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      await _tapLevel(tester, 4);
      expect(_key('home_legs_save_failed'), findsOneWidget);
      expect(changes, 0);
      await _clearSnack(tester);

      store.fail = false;
      await _tapLevel(tester, 4);
      expect(await _legs(s).legFeeling(_day), LegFeeling.worse);
      expect(_semanticsSelected(tester, 4), isTrue);
      expect(changes, 1);
      expect(_key('home_legs_save_failed'), findsNothing);
    });

    testWidgets('gelingt das Speichern, gibt es keinen Hinweis', (
      tester,
    ) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      final store = _FlakyLegStore(_legs(s));
      var changes = 0;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      await _tapLevel(tester, 1);
      await _tapLevel(tester, 1);
      await _tapLevel(tester, 3);
      expect(store.writes, 3);
      expect(changes, 3);
      expect(_key('home_legs_save_failed'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('scheitert das Speichern erst nach dem Entfernen der Karte, '
        'kein Hinweis und keine Ausnahme', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      final store = _FlakyLegStore(_legs(s))
        ..fail = true
        ..pending = Completer<void>();
      var changes = 0;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () => changes++),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(_key('home_legs_level_4'));
      await tester.tap(_key('home_legs_level_4'));
      await tester.pump();
      expect(store.writes, 1);
      // Karte aushängen, der ScaffoldMessenger bleibt.
      await tester.pumpWidget(
        MaterialApp(
          theme: RamuriTheme.light,
          locale: const Locale('de'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: SizedBox()),
        ),
      );
      expect(find.byType(LegsQuestionCard), findsNothing);
      store.pending!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_key('home_legs_save_failed'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(changes, 0);
    });

    testWidgets('englischer Hinweis', (tester) async {
      final clock = FakeClock(_at(11, 0));
      final s = await FakeStorage().open(_appKey);
      final store = _FlakyLegStore(_legs(s))..fail = true;
      await tester.pumpWidget(
        _cardApp(store, clock, onChanged: () {}, locale: const Locale('en')),
      );
      await tester.pumpAndSettle();
      await _tapLevel(tester, 4);
      expect(
        find.descendant(
          of: _key('home_legs_save_failed'),
          matching: find.text('Your answer could not be saved.'),
        ),
        findsOneWidget,
      );
      expect(
        AppLocalizationsEn().homeLegsSaveFailed,
        'Your answer could not be saved.',
      );
      expect(AppLocalizationsDe().homeLegsSaveFailed, failedDe);
    });
  });

  // FR-0225, PAR-243: Wortlaut der Frage und der Stufen; keine Wörter aus
  // PAR-174 und keine Diagnose (FR-0118, FR-0163).
  group('Texte', () {
    final forbidden = RegExp(
      r'erholt|ermüdet|erholungszustand|sicher|verletz|überlastung|'
      r'muskelschaden|diagnos|krank|bereit|'
      r'recovered|rested|fatigued|\bsafe|injur|overload|muscle damage|'
      r'\bfit\b|\bready\b|\bill\b',
      caseSensitive: false,
    );
    List<String> texts(AppLocalizations l) => [
      l.homeLegsQuestion,
      l.homeLegsLevel1,
      l.homeLegsLevel2,
      l.homeLegsLevel3,
      l.homeLegsLevel4,
      l.homeLegsLevel5,
      l.homeLegsLevelSemantics(3, l.homeLegsLevel3),
      l.homeLegsComplaints,
    ];

    test('de: Frage und Stufen wie PAR-243', () {
      final l = AppLocalizationsDe();
      expect(texts(l).take(6).toList(), [
        'Wie fühlen sich deine Beine heute an (Muskelkater, Schwere)?',
        'viel besser als sonst',
        'besser als sonst',
        'wie sonst',
        'schlechter als sonst',
        'viel schlechter als sonst',
      ]);
    });

    test('en: Frage und Stufen', () {
      final l = AppLocalizationsEn();
      expect(texts(l).take(6).toList(), [
        'How do your legs feel today (soreness, heaviness)?',
        'much better than usual',
        'better than usual',
        'as usual',
        'worse than usual',
        'much worse than usual',
      ]);
    });

    for (final l in <AppLocalizations>[
      AppLocalizationsDe(),
      AppLocalizationsEn(),
    ]) {
      test('${l.localeName}: keine Wörter aus PAR-174, keine Diagnose', () {
        for (final t in texts(l)) {
          expect(forbidden.hasMatch(t), isFalse, reason: t);
        }
        // Die Prüfung greift.
        expect(forbidden.hasMatch('Das ist eine Diagnose.'), isTrue);
        expect(forbidden.hasMatch('Injury risk is high.'), isTrue);
      });
    }
  });
}
