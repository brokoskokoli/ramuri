import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart:typed_data';

import 'app_harness.dart';
import 'run_test.dart' show openRun, walk;
import 'helpers/fake_recording_service_port.dart';
import 'helpers/short_run.dart';

/// Speicher, dessen Lauf sich nicht als beendet speichern lässt, solange
/// [failFinish] gesetzt ist. Zusätzlich steuerbar: Lesen eines Laufs
/// ([failGet]), Lesen der Rohdaten ([failRead]) und
/// Anlegen eines Laufs ([failCreate]).
class _FinishFailStorage implements Storage {
  _FinishFailStorage(this.inner);
  final Storage inner;
  bool failFinish = false;
  bool failGet = false;
  bool failRead = false;
  bool failCreate = false;
  @override
  Future<StorageSession> open(Uint8List key) async =>
      _Session(this, await inner.open(key));
}

class _Session implements StorageSession {
  _Session(this.o, this.s);
  final _FinishFailStorage o;
  final StorageSession s;
  @override
  RunStore get runs => _Runs(o, s.runs);
  @override
  RawDataStore get rawData => _Raw(o, s.rawData);
  @override
  SettingsStore get settings => s.settings;
  @override
  ProfileStore get profile => s.profile;
  @override
  RunMarkerStore get markers => s.markers;
  @override
  PreprocessingStore get preprocessing => s.preprocessing;
  @override
  RatedSectionStore get sections => s.sections;
  @override
  ComputedValueStore get values => s.values;
  @override
  KnownDeviceStore get devices => s.devices;
  @override
  ConsentStore get consents => s.consents;
  @override
  RunSubjectiveStore get subjective => s.subjective;
  @override
  ManualTrainingStore get manualTrainings => s.manualTrainings;
  @override
  Future<void> deleteRun(int runId) => s.deleteRun(runId);
  @override
  Future<void> deleteAll() => s.deleteAll();
  @override
  Future<void> close() => s.close();
}

class _Runs implements RunStore {
  _Runs(this.o, this.inner);
  final _FinishFailStorage o;
  final RunStore inner;
  @override
  Future<StoredRun> create({
    required DateTime startedAt,
    RunMode mode = RunMode.gps,
    OtherSport? sport,
  }) {
    if (o.failCreate) {
      return Future.error(const StorageException(StorageFailure.failed));
    }
    return inner.create(startedAt: startedAt, mode: mode, sport: sport);
  }

  @override
  Future<void> setState(
    int runId,
    RunState state, {
    DateTime? endedAt,
    Duration? endedUtcOffset,
  }) {
    if (o.failFinish && state == RunState.finished) {
      return Future.error(const StorageException(StorageFailure.failed));
    }
    return inner.setState(
      runId,
      state,
      endedAt: endedAt,
      endedUtcOffset: endedUtcOffset,
    );
  }

  @override
  Future<StoredRun?> get(int runId) {
    if (o.failGet) {
      return Future.error(const StorageException(StorageFailure.failed));
    }
    return inner.get(runId);
  }

  @override
  Future<List<StoredRun>> list() => inner.list();
  @override
  Future<List<StoredRun>> finishedBetween(DateTime from, DateTime to) =>
      inner.finishedBetween(from, to);

  @override
  Future<List<StoredRun>> unfinished() => inner.unfinished();
}

class _Raw implements RawDataStore {
  _Raw(this.o, this.inner);
  final _FinishFailStorage o;
  final RawDataStore inner;
  @override
  Future<void> append(int runId, RawBatch batch) => inner.append(runId, batch);
  @override
  Future<StoredRawData> read(int runId) {
    if (o.failRead) {
      return Future.error(const StorageException(StorageFailure.failed));
    }
    return inner.read(runId);
  }
}

const _resumeFailedDe =
    'Fortsetzen hat nicht geklappt. Der bisher aufgezeichnete Teil ist '
    'gespeichert. Versuche es erneut.';

/// Ein Lauf, den der Prozess nicht mehr beendet: App zu, Lauf bleibt aktiv.
Future<int> crash(Device d, WidgetTester tester) async {
  await openRun(d, tester);
  await walk(d, tester, 20);
  final id = (await d.session.runs.list()).single.id;
  await d.stop(tester);
  return id;
}

Future<void> restart(Device d, WidgetTester tester) async {
  await d.start(tester, const Locale('de'));
}

/// Ein Punkt je Sekunde und je Gerät in [bpm] ein Pulswert der
/// Sensorverwaltung.
Future<void> walkWithPulse(
  Device d,
  WidgetTester tester,
  int seconds,
  Map<String, int> bpm, {
  int from = 0,
}) async {
  for (var i = from; i < from + seconds; i++) {
    d.clock.advance(const Duration(seconds: 1));
    d.location.emit(
      LocationSample(
        time: d.clock.now(),
        latitude: 50 + i * 0.000027,
        longitude: 8,
        accuracyMeters: 5,
      ),
    );
    bpm.forEach((id, v) => d.sensorFake.emitReading(id, d.clock.now(), v));
    await tester.pump(const Duration(seconds: 1));
  }
}

/// Lauf mit Puls aus der Sensorverwaltung (Geräte [ids], [preferred]
/// bevorzugt, Bluetooth-Rechte erteilt), der Prozess endet mitten im Lauf.
Future<int> crashWithSensors(
  Device d,
  WidgetTester tester, {
  required List<String> ids,
  String? preferred,
  required Map<String, int> bpm,
}) async {
  d.runViaSensors = true;
  d.permissions.states[AppPermission.bluetooth] = PermissionState.granted;
  await openRun(
    d,
    tester,
    before: () async {
      for (final id in ids) {
        await d.sensors.connect(id, name: 'Gurt $id');
        await tester.pump();
      }
      if (preferred != null) await d.sensors.setPreferred(preferred);
      await tester.pump();
    },
  );
  await walkWithPulse(d, tester, 10, bpm);
  final id = (await d.session.runs.list()).single.id;
  expect(
    (await d.session.rawData.read(id)).heartRates,
    isNotEmpty,
    reason: 'vor dem Abbruch kommt Puls an',
  );
  await d.stop(tester);
  expect(d.sensorFake.connectedIds, isEmpty, reason: 'Prozess beendet');
  return id;
}

/// Setzt den unfertigen Lauf fort, läuft mit Puls [bpm] weiter, beendet ihn
/// und liefert die Pulswerte, die nach dem Fortsetzen aufgezeichnet wurden.
Future<List<RawHeartRate>> resumeAndRecord(
  Device d,
  WidgetTester tester,
  int id,
  Map<String, int> bpm,
) async {
  d.clock.advance(const Duration(minutes: 5));
  await restart(d, tester);
  final resumedAt = d.clock.now();
  await tester.tap(key('recover_resume'));
  await tester.pumpAndSettle();
  expect(key('run_pause'), findsOneWidget);
  await walkWithPulse(d, tester, 10, bpm, from: 10);
  await tester.tap(key('run_pause'));
  await tester.pump();
  await tester.tap(key('run_finish'));
  await tester.pumpAndSettle();
  await tester.tap(key('run_finish_confirm'));
  await tester.pumpAndSettle();
  final raw = await d.session.rawData.read(id);
  return [
    for (final r in raw.heartRates)
      if (r.value.time.isAfter(resumedAt)) r.value,
  ];
}

void main() {
  group('Wiederaufnahme (FR-0193)', () {
    testWidgets('ohne unfertigen Lauf kein Angebot', (tester) async {
      final d = Device();
      await d.start(tester, const Locale('de'));
      await d.skipSetup(tester);
      expect(key('recover_dialog'), findsNothing);
    });

    testWidgets('nach normalem Ende kein Angebot', (tester) async {
      final d = Device();
      await openRun(d, tester);
      await walk(d, tester, 10);
      await tester.tap(key('run_pause'));
      await tester.pump();
      await tester.tap(key('run_finish'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_finish_confirm'));
      await tester.pumpAndSettle();
      await keepShortRun(tester);
      expect((await d.session.runs.list()).single.state, RunState.finished);
      await d.stop(tester);
      await restart(d, tester);
      expect(key('recover_dialog'), findsNothing);
    });

    testWidgets('unfertiger Lauf: Angebot; Speichern beendet ihn, danach '
        'kein Angebot mehr', (tester) async {
      final d = Device();
      await crash(d, tester);
      d.clock.advance(const Duration(hours: 1));
      await restart(d, tester);
      expect(key('recover_dialog'), findsOneWidget);
      await tester.tap(key('recover_save'));
      await tester.pumpAndSettle();
      expect(key('recover_dialog'), findsNothing);
      final runs = await d.session.runs.list();
      expect(runs.single.state, RunState.finished);
      expect(runs.single.endedAt, isNot(d.clock.now()));
      expect(runs.single.endedUtcOffset, isNotNull);
      await d.stop(tester);
      await restart(d, tester);
      expect(key('recover_dialog'), findsNothing);
    });

    testWidgets('Fortsetzen nach 400 Tagen: gleicher Lauf, Lücke markiert', (
      tester,
    ) async {
      final d = Device();
      final id = await crash(d, tester);
      d.clock.advance(const Duration(days: 400));
      await restart(d, tester);
      expect(key('recover_dialog'), findsOneWidget);
      await tester.tap(key('recover_resume'));
      await tester.pumpAndSettle();
      expect(key('recover_dialog'), findsNothing);
      final runs = await d.session.runs.list();
      expect(runs.single.id, id);
      expect(runs.single.state, RunState.active);
      final gaps = await d.session.markers.gaps(id);
      expect(gaps.map((g) => g.kind), contains(RunGapKind.interruption));
      // Lauf läuft weiter: der Bildschirm zeigt die Steuerung.
      expect(key('run_pause'), findsOneWidget);
    });

    testWidgets('mit laufendem Dienst kein Angebot', (tester) async {
      final d = Device();
      await crash(d, tester);
      d.recordingService = FakeRecordingServicePort()..running = true;
      await restart(d, tester);
      expect(key('recover_dialog'), findsNothing);
    });

    testWidgets('ohne Standortrecht: Fortsetzen blockiert, zurück, das '
        'Angebot kommt im selben Prozess wieder, Speichern geht', (
      tester,
    ) async {
      final d = Device();
      await crash(d, tester);
      d.locationAccess.current = LocationAccess.denied;
      await restart(d, tester);
      await tester.tap(key('recover_resume'));
      await tester.pumpAndSettle();
      expect(key('run_block_permissionDenied'), findsOneWidget);
      expect((await d.session.runs.list()).single.state, RunState.active);
      // Zurück aus dem Block-Bildschirm.
      Navigator.of(tester.element(key('run_block_permissionDenied'))).pop();
      await tester.pumpAndSettle();
      expect(key('recover_dialog'), findsOneWidget);
      await tester.tap(key('recover_save'));
      await tester.pumpAndSettle();
      expect(key('recover_dialog'), findsNothing);
      expect((await d.session.runs.list()).single.state, RunState.finished);
    });

    testWidgets(
      'Speichern scheitert: Hinweis, Angebot bleibt, danach geht es',
      (tester) async {
        final d = Device();
        final id = await crash(d, tester);
        final flaky = _FinishFailStorage(d.storage)..failFinish = true;
        d.storageOverride = flaky;
        await restart(d, tester);
        await tester.tap(key('recover_save'));
        await tester.pumpAndSettle();
        expect(
          find.text('Der Lauf konnte nicht gespeichert werden.'),
          findsOne,
        );
        expect(key('recover_dialog'), findsOneWidget);
        expect((await d.session.runs.get(id))!.state, RunState.active);
        flaky.failFinish = false;
        await tester.tap(key('recover_save'));
        await tester.pumpAndSettle();
        expect(key('recover_dialog'), findsNothing);
        expect((await d.session.runs.get(id))!.state, RunState.finished);
      },
    );

    testWidgets('nach Speichern hat der Lauf Werte (FR-0006)', (tester) async {
      final d = Device();
      final id = await crash(d, tester);
      expect(await d.session.values.read(ValueOwner.run(id)), isEmpty);
      await restart(d, tester);
      await tester.tap(key('recover_save'));
      await tester.pumpAndSettle();
      expect(await d.session.values.read(ValueOwner.run(id)), isNotEmpty);
    });

    testWidgets('mehrere unfertige Läufe: ältester zuerst, dann der nächste', (
      tester,
    ) async {
      final d = Device();
      final first = await crash(d, tester);
      // Ein zweiter, späterer unfertiger Lauf (Prozess ist beendet).
      final other = await d.storage.open(
        Uint8List.fromList(List.filled(32, 7)),
      );
      final second = (await other.runs.create(
        startedAt: d.clock.now().add(const Duration(hours: 1)),
      )).id;
      await other.close();
      await restart(d, tester);
      await tester.tap(key('recover_save'));
      await tester.pumpAndSettle();
      final runs = {for (final r in await d.session.runs.list()) r.id: r};
      expect(runs[first]!.state, RunState.finished);
      expect(runs[second]!.state, RunState.active);
      // Das Angebot für den zweiten Lauf kommt im selben Prozess.
      expect(key('recover_dialog'), findsOneWidget);
      await tester.tap(key('recover_save'));
      await tester.pumpAndSettle();
      expect(key('recover_dialog'), findsNothing);
      expect((await d.session.runs.get(second))!.state, RunState.finished);
    });

    testWidgets('Uhr vor dem letzten Zeitpunkt: Hinweis im Dialog', (
      tester,
    ) async {
      final d = Device();
      await crash(d, tester);
      await restart(d, tester);
      expect(key('recover_dialog'), findsOneWidget);
      expect(find.textContaining('Uhr des Geräts'), findsNothing);
      await d.stop(tester);
      d.clock.advance(const Duration(days: -1));
      await restart(d, tester);
      expect(find.textContaining('Uhr des Geräts'), findsOneWidget);
      await tester.tap(key('recover_resume'));
      await tester.pumpAndSettle();
      expect(key('run_pause'), findsOneWidget);
    });
  });
  group('Puls nach dem Fortsetzen (FR-0193, FR-0019)', () {
    testWidgets('bevorzugter Sensor liefert wieder Puls in den Lauf', (
      tester,
    ) async {
      final d = Device();
      final id = await crashWithSensors(
        d,
        tester,
        ids: ['h1', 'h2'],
        preferred: 'h2',
        bpm: {'h1': 99, 'h2': 150},
      );
      // Nach dem Fortsetzen verbindet „Automatisch“ genau einen Gurt, den
      // bevorzugten (FR-0227); nur er sendet.
      final after = await resumeAndRecord(d, tester, id, {'h2': 151});
      expect(d.sensorFake.connectedIds, {'h2'});
      expect(after, isNotEmpty);
      expect(after.map((s) => s.source).toSet(), {'h2'});
      expect(after.map((s) => s.bpm).toSet(), {151});
      expect((await d.session.runs.list()).single.id, id);
      await d.stop(tester);
    });

    testWidgets('einziger zuletzt genutzter Sensor liefert wieder Puls', (
      tester,
    ) async {
      final d = Device();
      final id = await crashWithSensors(
        d,
        tester,
        ids: ['h1'],
        bpm: {'h1': 140},
      );
      final after = await resumeAndRecord(d, tester, id, {'h1': 142});
      expect(after, isNotEmpty);
      expect(after.map((s) => s.source).toSet(), {'h1'});
      expect(after.map((s) => s.bpm).toSet(), {142});
      await d.stop(tester);
    });
  });
  group('Fortsetzen scheitert: Lauf bleibt gespeichert (FR-0193)', () {
    /// Stürzt ab, startet neu mit [arm] vor dem Tippen auf „Fortsetzen“ und
    /// prüft Meldung und unveränderten Lauf; danach geht das Fortsetzen.
    Future<void> resumeFails(
      WidgetTester tester,
      void Function(_FinishFailStorage) arm,
    ) async {
      final d = Device();
      final id = await crash(d, tester);
      final before = (await d.session.runs.get(id))!;
      final gapsBefore = await d.session.markers.gaps(id);
      final rawBefore = await d.session.rawData.read(id);
      final flaky = _FinishFailStorage(d.storage);
      d.storageOverride = flaky;
      d.clock.advance(const Duration(minutes: 5));
      await restart(d, tester);
      expect(key('recover_dialog'), findsOneWidget);
      arm(flaky);
      await tester.tap(key('recover_resume'));
      await tester.pumpAndSettle();
      expect(find.text(_resumeFailedDe), findsOneWidget);
      expect(find.textContaining('nichts aufgezeichnet'), findsNothing);
      expect(find.textContaining('Hintergrunddienst'), findsNothing);
      expect(key('run_start_retry'), findsOneWidget);
      expect(key('run_pause'), findsNothing);
      // Ab hier liest auch der Test über die Sitzung: Fehler aus.
      flaky
        ..failGet = false
        ..failRead = false;
      // Der Lauf ist unverändert gespeichert: gleicher Zustand, keine neue
      // Lücke, gleiche Rohdaten.
      final after = (await d.session.runs.get(id))!;
      expect(after.state, before.state);
      expect(after.mode, before.mode);
      expect(after.startedAt, before.startedAt);
      expect((await d.session.markers.gaps(id)).length, gapsBefore.length);
      expect(
        (await d.session.rawData.read(id)).positions.length,
        rawBefore.positions.length,
      );
      // Die Frage nach dem unfertigen Lauf bleibt beim nächsten Start.
      await d.stop(tester);
      await restart(d, tester);
      expect(key('recover_dialog'), findsOneWidget);
      await tester.tap(key('recover_resume'));
      await tester.pumpAndSettle();
      expect(key('run_pause'), findsOneWidget);
      expect((await d.session.runs.list()).single.id, id);
    }

    testWidgets('Laufart nicht lesbar: Meldung nennt den gespeicherten Teil', (
      tester,
    ) async {
      await resumeFails(tester, (f) => f.failGet = true);
    });

    testWidgets('restore wirft: Meldung nennt den gespeicherten Teil', (
      tester,
    ) async {
      await resumeFails(tester, (f) => f.failRead = true);
    });

    testWidgets('neuer Lauf scheitert: weiter „nichts aufgezeichnet“', (
      tester,
    ) async {
      final d = Device();
      final flaky = _FinishFailStorage(d.storage)..failCreate = true;
      d.storageOverride = flaky;
      await openRun(d, tester);
      expect(
        find.text(
          'Der Lauf konnte nicht angelegt werden. Es wurde nichts '
          'aufgezeichnet.',
        ),
        findsOneWidget,
      );
      expect(find.text(_resumeFailedDe), findsNothing);
      expect(key('run_start_retry'), findsOneWidget);
      expect(await d.session.runs.list(), isEmpty);
    });
  });
}
