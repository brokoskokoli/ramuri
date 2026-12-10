// Kurzer Lauf (FR-0028, PAR-255): Nach dem Beenden eines Laufs unter einer
// Minute Gesamtzeit fragt die App, ob er gelöscht werden soll. Alle Werte
// sind erfunden.

import 'dart:async';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:adapters/map_testing.dart';
import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/home/home_screen.dart';
import 'package:running_app/features/map/map_services.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';
import 'package:running_app/features/run/live_run_view.dart';
import 'package:running_app/features/run/run_controller.dart';

import 'app_harness.dart';
import 'helpers/fake_recording_service_port.dart';
import 'run_recovery_test.dart' show crash, restart;
import 'run_test.dart' show walk;
import 'sport/other_sport_test.dart' as sport;
import 'start_treadmill_test.dart' as belt;

class _Cache implements MapCacheAdmin {
  @override
  Future<int> sizeBytes() async => 0;
  @override
  Future<void> delete() async {}
}

class _Thumbs implements MapThumbnailStore {
  final List<int> deletedRuns = [];
  @override
  Future<Uint8List?> read(String key) async => null;
  @override
  Future<void> write(String key, Uint8List bytes) async {}
  @override
  Future<void> remove(String key) async {}
  @override
  Future<void> deleteRun(int runId) async => deletedRuns.add(runId);
}

final Uint8List _appKey = Uint8List.fromList(List.filled(32, 7));

/// Mittwoch, 11.11.2026, mittags Ortszeit.
final _now = DateTime(2026, 11, 11, 12);
final _today = DateTime.utc(2026, 11, 11);

/// Einrichtung erledigt; mit [plan] ein Ziel mit Einheiten am Mo, Mi, Fr.
Future<void> _preopen(Device d, {bool plan = false}) async {
  d.clock.set(_now);
  final s = await d.storage.open(_appKey);
  await s.settings.set(SettingKeys.setupDone, '1', at: DateTime.utc(2026));
  if (!plan) return;
  final c = PlanController(
    session: s,
    clock: d.clock,
    reader: PlanDataReader(
      session: s,
      clock: d.clock,
      loadRuns: () async => const [],
    ),
  );
  expect(
    await c.saveGoal(
      TrainingGoal(
        type: GoalType.distance,
        distance: GoalDistance.tenKilometers,
        targetDate: DateTime.utc(2027, 3, 14),
        runDays: const {1, 3, 5},
        maxSessionSeconds: 7200,
        weeklyCapSeconds: 240 * 60.0,
        createdAt: DateTime.utc(2026, 11, 1),
        hardSessionEnabled: false,
        canRun30: ContinuousRun30.yes,
      ),
    ),
    PlanActionResult.done,
  );
  c.dispose();
}

Future<PlanUnit?> _unitToday(StorageSession s) =>
    (s as PlanStorage).plans.unitOn(_today);

RunController _controller(WidgetTester tester) =>
    tester.widget<LiveRunView>(find.byType(LiveRunView)).controller;

/// App starten und über [start] einen GPS-Lauf beginnen.
Future<void> _startRun(
  Device d,
  WidgetTester tester, {
  String start = 'home_start_run',
  Locale locale = const Locale('de'),
}) async {
  await d.start(tester, locale);
  await tester.tap(key(start));
  await tester.pumpAndSettle();
  await tester.tap(key('run_start_ready'));
  await tester.pumpAndSettle();
}

/// [running] s laufen, pausieren, [paused] s Pause, dann „Beenden“ bestätigen.
Future<void> _finish(
  Device d,
  WidgetTester tester, {
  required int running,
  int paused = 0,
}) async {
  await walk(d, tester, running);
  await tester.tap(key('run_pause'));
  await tester.pump();
  for (var i = 0; i < paused; i++) {
    d.clock.advance(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }
  await tester.tap(key('run_finish'));
  await tester.pumpAndSettle();
  await tester.tap(key('run_finish_confirm'));
  await tester.pumpAndSettle();
}

void main() {
  group('Frage nach dem Beenden (PAR-255)', () {
    for (final (seconds, asked) in [(59, true), (60, false), (61, false)]) {
      testWidgets('Gesamtzeit $seconds s: ${asked ? '' : 'keine '}Frage', (
        tester,
      ) async {
        final d = Device();
        await _preopen(d);
        await _startRun(d, tester);
        await _finish(d, tester, running: seconds);
        expect(
          _controller(tester).snapshot.totalTime,
          Duration(seconds: seconds),
        );
        expect(key('short_run_dialog'), asked ? findsOneWidget : findsNothing);
        if (asked) {
          // Die Frage steht vor der Zusammenfassung: Sie baut erst nach der
          // Antwort auf, obwohl die Berechnung schon durch ist.
          expect(_controller(tester).calculationSettled, isTrue);
          expect(key('sum_header'), findsNothing);
          expect(key('run_done_title'), findsOneWidget);
          await tester.tap(key('short_run_keep'));
          await tester.pumpAndSettle();
        }
        expect(key('sum_header'), findsOneWidget);
        expect((await d.session.runs.list()).single.state, RunState.finished);
      });
    }

    for (final (running, asked) in [(40, false), (20, true)]) {
      testWidgets('Gesamtzeit mit Pause zählt: $running s Laufen + 30 s Pause '
          '(FR-0052)', (tester) async {
        final d = Device();
        await _preopen(d);
        await _startRun(d, tester);
        await _finish(d, tester, running: running, paused: 30);
        final s = _controller(tester).snapshot;
        expect(s.totalTime, Duration(seconds: running + 30));
        expect(s.movingTime! < const Duration(minutes: 1), isTrue);
        expect(key('short_run_dialog'), asked ? findsOneWidget : findsNothing);
      });
    }

    for (final (locale, title, body, keep, delete) in [
      (
        'de',
        'Kurzer Lauf',
        'Der Lauf ist kürzer als eine Minute. Möchtest du ihn löschen?',
        'Nein',
        'Ja, löschen',
      ),
      (
        'en',
        'Short run',
        'This run is shorter than one minute. Do you want to delete it?',
        'No',
        'Yes, delete',
      ),
    ]) {
      testWidgets('Texte $locale; Tippen daneben schließt nicht', (
        tester,
      ) async {
        final d = Device();
        await _preopen(d);
        await _startRun(d, tester, locale: Locale(locale));
        await _finish(d, tester, running: 10);
        expect(find.text(title), findsOneWidget);
        expect(find.text(body), findsOneWidget);
        expect(
          find.descendant(of: key('short_run_keep'), matching: find.text(keep)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('short_run_delete'),
            matching: find.text(delete),
          ),
          findsOneWidget,
        );
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(key('short_run_dialog'), findsOneWidget);
      });
    }
  });

  group('Antwort', () {
    testWidgets('„Nein“: Lauf bleibt, Zusammenfassung, Zuordnung zur '
        'Einheit wie bisher', (tester) async {
      final d = Device();
      await _preopen(d, plan: true);
      await _startRun(d, tester, start: 'home_start_unit');
      await _finish(d, tester, running: 30);
      await tester.tap(key('short_run_keep'));
      await tester.pumpAndSettle();
      expect(key('sum_header'), findsOneWidget);
      await tester.tap(key('run_done_close'));
      await tester.pumpAndSettle();
      final run = (await d.session.runs.list()).single;
      expect(run.state, RunState.finished);
      expect((await _unitToday(d.session))!.runId, run.id);
    });

    testWidgets('Zurück wirkt wie „Nein“', (tester) async {
      final d = Device();
      await _preopen(d, plan: true);
      await _startRun(d, tester, start: 'home_start_unit');
      await _finish(d, tester, running: 30);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(key('short_run_dialog'), findsNothing);
      expect(key('sum_header'), findsOneWidget);
      await tester.tap(key('run_done_close'));
      await tester.pumpAndSettle();
      final run = (await d.session.runs.list()).single;
      expect((await _unitToday(d.session))!.runId, run.id);
    });

    testWidgets('„Ja, löschen“: Lauf samt Rohdaten und Werten weg, '
        'Startbildschirm, „Gelöscht.“, keine Zuordnung (SEC-0004)', (
      tester,
    ) async {
      final d = Device();
      await _preopen(d, plan: true);
      await _startRun(d, tester, start: 'home_start_unit');
      final id = (await d.session.runs.list()).single.id;
      await _finish(d, tester, running: 30);
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(key('short_run_dialog'), findsNothing);
      expect(key('sum_header'), findsNothing);
      expect(find.byType(LiveRunView), findsNothing);
      expect(key('home_screen'), findsOneWidget);
      expect(find.text('Gelöscht.'), findsOneWidget);
      expect(await d.session.runs.list(), isEmpty);
      expect(await d.session.runs.get(id), isNull);
      expect(await d.session.values.read(ValueOwner.run(id)), isEmpty);
      // Tageswerte neu angelegt: kein Merker steht mehr.
      expect(
        await d.session.settings.get(ValueCalculationService.refreshPendingKey),
        anyOf(isNull, isEmpty),
      );
      expect((await _unitToday(d.session))!.runId, isNull);
      expect(
        await d.session.settings.get(SettingKeys.planStartedUnit),
        anyOf(isNull, isEmpty),
      );
      expect(key('home_assign_failed'), findsNothing);
    });

    testWidgets('„Ja, löschen“ während die Berechnung ansteht: Löschen '
        'wartet, kein Fehler, kein verwaister Wert', (tester) async {
      final d = Device();
      await _preopen(d);
      await d.start(tester, const Locale('de'));
      final home = tester.widget<HomeScreen>(
        find.byType(HomeScreen, skipOffstage: false),
      );
      final gate = Completer<void>();
      unawaited(home.recalculation.exclusive(() => gate.future));
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      final id = (await d.session.runs.list()).single.id;
      await walk(d, tester, 30);
      await tester.tap(key('run_pause'));
      await tester.pump();
      await tester.tap(key('run_finish'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_finish_confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(key('short_run_dialog'), findsOneWidget);
      expect(_controller(tester).calculationSettled, isFalse);
      await tester.tap(key('short_run_delete'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Die Berechnung steht noch an; gelöscht ist noch nichts.
      expect((await d.session.runs.list()).single.id, id);
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(await d.session.runs.list(), isEmpty);
      expect(await d.session.values.read(ValueOwner.run(id)), isEmpty);
      expect(await d.session.preprocessing.read(id), isNull);
      expect(key('home_screen'), findsOneWidget);
      expect(find.text('Gelöscht.'), findsOneWidget);
    });

    for (final leave in ['Fertig', 'Details', 'Zurück']) {
      testWidgets('„Ja, löschen“ mit festgehaltener Neuberechnung: „$leave“ '
          'verlässt die Seite nicht; danach Startbildschirm, keine Zuordnung', (
        tester,
      ) async {
        final d = Device();
        await _preopen(d, plan: true);
        await d.start(tester, const Locale('de'));
        final home = tester.widget<HomeScreen>(
          find.byType(HomeScreen, skipOffstage: false),
        );
        final gate = Completer<void>();
        unawaited(home.recalculation.exclusive(() => gate.future));
        await tester.tap(key('home_start_unit'));
        await tester.pumpAndSettle();
        await tester.tap(key('run_start_ready'));
        await tester.pumpAndSettle();
        await walk(d, tester, 30);
        await tester.tap(key('run_pause'));
        await tester.pump();
        await tester.tap(key('run_finish'));
        await tester.pumpAndSettle();
        await tester.tap(key('run_finish_confirm'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(key('short_run_delete'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        switch (leave) {
          case 'Fertig':
            await tester.tap(key('run_done_close'), warnIfMissed: false);
          case 'Details':
            await tester.tap(key('run_done_details'), warnIfMissed: false);
          default:
            await tester.binding.handlePopRoute();
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(LiveRunView), findsOneWidget);
        expect(key('detail_delete'), findsNothing);
        expect((await d.session.runs.list()), hasLength(1));
        gate.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(LiveRunView), findsNothing);
        expect(key('home_screen'), findsOneWidget);
        expect(find.text('Gelöscht.'), findsOneWidget);
        expect(await d.session.runs.list(), isEmpty);
        expect((await _unitToday(d.session))!.runId, isNull);
        expect(
          await d.session.settings.get(SettingKeys.planStartedUnit),
          anyOf(isNull, isEmpty),
        );
        expect(key('home_assign_failed'), findsNothing);
      });
    }

    testWidgets('„Ja, löschen“ nimmt Kartenminiatur und Exporte mit', (
      tester,
    ) async {
      final thumbs = _Thumbs();
      final d = Device()
        ..map = MapServices(
          gate: (consent) => MapGate(
            provider: MapProvider.openFreeMap,
            consent: consent,
            inner: FakeInner(),
          ),
          cache: _Cache(),
          thumbnails: thumbs,
          attribution: 'Quelle-Test',
        );
      await _preopen(d);
      await _startRun(d, tester);
      final id = (await d.session.runs.list()).single.id;
      await _finish(d, tester, running: 30);
      expect(d.fileHandoff.clearCalls, isEmpty);
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(await d.session.runs.list(), isEmpty);
      expect(thumbs.deletedRuns, [id]);
      expect(d.fileHandoff.clearCalls, isNotEmpty);
    });

    testWidgets('Gelöscht, aber nicht bereinigt: Hinweis und Startbildschirm', (
      tester,
    ) async {
      final d = Device();
      await _preopen(d);
      d.storage.checkpointIncomplete = true;
      await _startRun(d, tester);
      await _finish(d, tester, running: 30);
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(await d.session.runs.list(), isEmpty);
      expect(find.byType(LiveRunView), findsNothing);
      expect(key('home_screen'), findsOneWidget);
      expect(find.textContaining('Gelöscht, aber'), findsOneWidget);
    });

    testWidgets('Löschen scheitert: Hinweis, Zusammenfassung wie bei „Nein“', (
      tester,
    ) async {
      final d = Device();
      await _preopen(d);
      d.storage.deleteRunFailure = StorageFailure.failed;
      await _startRun(d, tester);
      await _finish(d, tester, running: 30);
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(
        find.text('Das Löschen ist fehlgeschlagen. Es wurde nichts gelöscht.'),
        findsOneWidget,
      );
      expect(key('sum_header'), findsOneWidget);
      ScaffoldMessenger.of(tester.element(key('sum_header')))
          .removeCurrentSnackBar();
      await tester.pumpAndSettle();
      // Die Seite lässt sich wie bei „Nein“ verlassen.
      await tester.tap(key('run_done_close'));
      await tester.pumpAndSettle();
      expect(find.byType(LiveRunView), findsNothing);
      expect(key('home_screen'), findsOneWidget);
      expect((await d.session.runs.list()).single.state, RunState.finished);
    });

    testWidgets('Löschen wirft einen anderen Fehler: Seite nicht gesperrt, '
        'Zusammenfassung, Verlassen möglich', (tester) async {
      final d = Device();
      await _preopen(d);
      d.storage.deleteRunError = StateError('kaputt');
      await _startRun(d, tester);
      await walk(d, tester, 30);
      await tester.tap(key('run_pause'));
      await tester.pump();
      // Der Fehler geht wie in der App an die Fehlerbehandlung der Zone, in der
      // „Beenden“ angetippt wurde.
      final errors = <Object>[];
      await runZonedGuarded(
        () => tester.tap(key('run_finish')),
        (e, _) => errors.add(e),
      );
      await tester.pumpAndSettle();
      await tester.tap(key('run_finish_confirm'));
      await tester.pumpAndSettle();
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(errors.single, isA<StateError>());
      expect(_controller(tester).deletingShortRun, isFalse);
      expect(key('sum_header'), findsOneWidget);
      await tester.tap(key('run_done_close'));
      await tester.pumpAndSettle();
      expect(find.byType(LiveRunView), findsNothing);
      expect(key('home_screen'), findsOneWidget);
      expect((await d.session.runs.list()).single.state, RunState.finished);
    });
  });

  group('Laufarten', () {
    testWidgets('Laufband unter 60 s: Frage', (tester) async {
      final d = Device();
      await belt.openStart(d, tester);
      await belt.chooseBelt(tester);
      await belt.enterSpeed(tester, '10');
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 20; i++) {
        d.clock.advance(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.tap(key('run_pause'));
      await tester.pump();
      await tester.tap(key('run_finish'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_finish_confirm'));
      await tester.pumpAndSettle();
      expect(_controller(tester).runMode, RunMode.treadmill);
      expect(key('short_run_dialog'), findsOneWidget);
    });

    testWidgets('andere Sportart unter 60 s: Frage, „Ja“ löscht', (
      tester,
    ) async {
      final d = await sport.launch(
        tester,
        device: Device()..recordingService = FakeRecordingServicePort(),
      );
      await sport.openStart(tester);
      await sport.chooseSport(tester);
      await sport.go(tester);
      await sport.beat(d, tester, 20);
      await tester.tap(key('run_pause'));
      await tester.pump();
      await tester.tap(key('run_finish'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_finish_confirm'));
      await tester.pumpAndSettle();
      expect(key('short_run_dialog'), findsOneWidget);
      await tester.tap(key('short_run_delete'));
      await tester.pumpAndSettle();
      expect(await d.session.runs.list(), isEmpty);
      expect(key('home_screen'), findsOneWidget);
    });
  });

  testWidgets('„Als beendet speichern“ nach einem Abbruch fragt nicht '
      '(FR-0193)', (tester) async {
    final d = Device();
    await crash(d, tester);
    await restart(d, tester);
    expect(key('recover_dialog'), findsOneWidget);
    await tester.tap(key('recover_save'));
    await tester.pumpAndSettle();
    expect(key('short_run_dialog'), findsNothing);
    expect((await d.session.runs.list()).single.state, RunState.finished);
  });
}
