import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

final t0 = DateTime.utc(2030, 1, 1, 12);

void main() {
  group('FakeClock', () {
    test('monotonic folgt advance, nicht set', () {
      final c = FakeClock(DateTime.utc(2030));
      c.advance(const Duration(seconds: 5));
      c.set(DateTime.utc(2020));
      expect(c.monotonic(), const Duration(seconds: 5));
    });

    test('läuft nur auf Anweisung', () {
      final c = FakeClock(t0);
      expect(c.now(), t0);
      expect(c.now(), t0, reason: 'ohne advance keine Bewegung');
      c.advance(const Duration(minutes: 5));
      expect(c.now(), t0.add(const Duration(minutes: 5)));
      c.set(t0);
      expect(c.now(), t0);
    });

    test('set und Start normalisieren auf UTC', () {
      final local = DateTime(2030, 1, 1, 12);
      expect(FakeClock(local).now().isUtc, isTrue);
      final c = FakeClock(t0)..set(local);
      expect(c.now().isUtc, isTrue);
      expect(c.now(), local.toUtc());
    });
  });

  group('FakeLocationSource', () {
    test(
      'liefert Punkte samt fehlenden Angaben als null und Ausfall',
      () async {
        final s = FakeLocationSource();
        final got = <Object>[];
        final sub = s.samples().listen(got.add, onError: got.add);
        s.emit(LocationSample(time: t0, latitude: 1, longitude: 2));
        s.fail(StateError('Ausfall'));
        await Future<void>.delayed(Duration.zero);
        expect(got, hasLength(2));
        expect((got[0] as LocationSample).accuracyMeters, isNull);
        expect(got[1], isA<StateError>());
        await sub.cancel();
        expect(s.hasListeners, isFalse);
      },
    );
  });

  group('FakeHeartRateSensor', () {
    test('Werte tragen ihr Quellgerät, Geräte bleiben getrennt', () async {
      final s = FakeHeartRateSensor();
      final a = <HeartRateEvent>[];
      final b = <HeartRateEvent>[];
      final subA = s.connect('A').listen(a.add);
      final subB = s.connect('B').listen(b.add);
      s.emitReading('A', t0, 100);
      s.emitBattery('B', 50);
      await Future<void>.delayed(Duration.zero);
      expect(a.whereType<HeartRateReading>().single.beatsPerMinute, 100);
      expect(a.every((e) => e.deviceId == 'A'), isTrue);
      expect(b.whereType<HeartRateReading>(), isEmpty);
      expect(b.whereType<HeartRateBattery>().single.percent, 50);
      expect(s.connectedIds, {'A', 'B'});
      await subA.cancel();
      expect(s.connectedIds, {'B'}, reason: 'Abo beenden trennt');
      await subB.cancel();
    });

    test(
      'Abbruch meldet lost und schließt; Senden an Unverbundene scheitert',
      () async {
        final s = FakeHeartRateSensor();
        final events = <HeartRateEvent>[];
        var done = false;
        s.connect('A').listen(events.add, onDone: () => done = true);
        await s.drop('A');
        await Future<void>.delayed(Duration.zero);
        expect(events.last, isA<HeartRateDisconnected>());
        expect((events.last as HeartRateDisconnected).lost, isTrue);
        expect(done, isTrue);
        expect(() => s.emitReading('A', t0, 90), throwsStateError);
      },
    );

    test('Neuverbinden im Disconnected-Ereignis bleibt verbunden', () async {
      final s = FakeHeartRateSensor();
      final events = <HeartRateEvent>[];
      late StreamSubscription<HeartRateEvent> second;
      s.connect('A').listen((e) {
        if (e is HeartRateDisconnected) {
          second = s.connect('A').listen(events.add);
        }
      });
      await s.drop('A');
      await Future<void>.delayed(Duration.zero);
      expect(s.connectedIds, {'A'}, reason: 'neue Verbindung bleibt erhalten');
      s.emitReading('A', t0, 80);
      await Future<void>.delayed(Duration.zero);
      expect(events.whereType<HeartRateReading>().single.beatsPerMinute, 80);
      await second.cancel();
      expect(s.connectedIds, isEmpty);
    });

    test('Suche meldet entdeckte Geräte', () async {
      final s = FakeHeartRateSensor();
      final found = <HeartRateDevice>[];
      final sub = s.scan().listen(found.add);
      s.discover(const HeartRateDevice(id: 'X', name: 'Gurt'));
      await Future<void>.delayed(Duration.zero);
      expect(found.single.id, 'X');
      await sub.cancel();
    });
  });

  group('FakeCadenceSensor', () {
    test('liefert Werte nur bei Verfügbarkeit', () async {
      final s = FakeCadenceSensor();
      final got = <CadenceReading>[];
      final sub = s.readings().listen(got.add);
      s.emit(t0, 170);
      await Future<void>.delayed(Duration.zero);
      expect(got.single.stepsPerMinute, 170);
      await sub.cancel();

      final denied = FakeCadenceSensor(CadenceAvailability.permissionDenied);
      expect(await denied.availability(), CadenceAvailability.permissionDenied);
      expect(await denied.readings().toList(), isEmpty);
    });
  });

  group('FakeRecordingService', () {
    test(
      'Start ist idempotent, Zustände und Parameter werden gemeldet',
      () async {
        final s = FakeRecordingService();
        final states = <RecordingServiceState>[];
        s.states.listen(states.add);
        expect(await s.isRunning(), isFalse);
        await s.start(withConnectedDevice: true);
        await s.start(withConnectedDevice: false);
        expect(s.startCount, 1);
        expect(s.lastWithConnectedDevice, isTrue);
        expect(await s.isRunning(), isTrue);
        await s.stop();
        await s.stop();
        await Future<void>.delayed(Duration.zero);
        expect(states, [
          RecordingServiceState.running,
          RecordingServiceState.stopped,
        ]);
      },
    );

    test('Beenden durch die Plattform ist sichtbar', () async {
      final s = FakeRecordingService();
      await s.start(withConnectedDevice: false);
      final states = <RecordingServiceState>[];
      s.states.listen(states.add);
      s.killByPlatform();
      await Future<void>.delayed(Duration.zero);
      expect(await s.isRunning(), isFalse);
      expect(states, [RecordingServiceState.stopped]);
    });
  });

  group('FakeStorage', () {
    final k1 = Uint8List.fromList([1, 2, 3]);
    final k2 = Uint8List.fromList([9, 9, 9]);

    test('öffnet mit gleichem Schlüssel wieder, falscher scheitert', () async {
      final s = FakeStorage();
      final first = await s.open(k1);
      await first.close();
      await (await s.open(Uint8List.fromList([1, 2, 3]))).close();
      expect(
        () => s.open(k2),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.unreadable,
          ),
        ),
      );
    });

    test('beschädigte Datei ist nicht lesbar', () async {
      final s = FakeStorage();
      await (await s.open(k1)).close();
      s.corrupted = true;
      await expectLater(
        s.open(k1),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.unreadable,
          ),
        ),
      );
      expect(s.openSessions, 0);
    });

    test('ohne aktive Verschlüsselung wird nicht geöffnet', () async {
      final s = FakeStorage(encryptionActive: false);
      await expectLater(
        s.open(k1),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.encryptionNotActive,
          ),
        ),
      );
      expect(s.openSessions, 0);
    });

    test(
      'Sitzungen werden gezählt, doppeltes Schließen zählt einmal',
      () async {
        final s = FakeStorage();
        final a = await s.open(k1);
        expect(s.openSessions, 1);
        await a.close();
        await a.close();
        expect(s.openSessions, 0);
      },
    );

    test('failAssignRun: assignRun wirft failed und ändert nichts', () async {
      final s = FakeStorage();
      final plans = ((await s.open(k1)) as PlanStorage).plans;
      final unit = PlanUnit(
        id: 1,
        day: DateTime.utc(2026, 11, 11),
        kind: PlanUnitKind.easy,
        phase: PlanPhase.entry,
        weekIndex: 0,
        minutes: 30,
        segments: const [],
        runId: 5,
      );
      s.data.planUnits[1] = unit;
      expect(s.data.failAssignRun, isFalse);
      s.data.failAssignRun = true;
      await expectLater(
        plans.assignRun(1, null, expectedRunId: 5),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.failed,
          ),
        ),
      );
      expect(s.data.planUnits[1]!.runId, 5);
      s.data.failAssignRun = false;
      await plans.assignRun(1, null, expectedRunId: 5);
      expect(s.data.planUnits[1]!.runId, isNull);
    });

    test('planAssignWrites zählt nur geschriebene Zuordnungen', () async {
      final s = FakeStorage();
      final plans = ((await s.open(k1)) as PlanStorage).plans;
      s.data.runs[5] = StoredRun(
        id: 5,
        state: RunState.finished,
        startedAt: t0,
        endedAt: t0.add(const Duration(minutes: 30)),
      );
      s.data.planUnits[1] = PlanUnit(
        id: 1,
        day: DateTime.utc(2026, 11, 11),
        kind: PlanUnitKind.easy,
        phase: PlanPhase.entry,
        weekIndex: 0,
        minutes: 30,
        segments: const [],
      );
      expect(
        await plans.assignRun(1, 5, expectedRunId: 7),
        PlanAssignResult.stale,
      );
      expect(s.data.planAssignWrites, 0);
      expect(
        await plans.assignRun(1, 5, expectedRunId: null),
        PlanAssignResult.assigned,
      );
      expect(s.data.planAssignWrites, 1);
    });

    test(
      'rejectPlanWrites lehnt die nächsten Fassungen ab und zählt',
      () async {
        final s = FakeStorage();
        final plans = ((await s.open(k1)) as PlanStorage).plans;
        s.data.goal = TrainingGoal(
          hardSessionEnabled: true,
          canRun30: ContinuousRun30.yes,
          type: GoalType.distance,
          distance: GoalDistance.tenKilometers,
          targetDate: DateTime(2031, 6, 1),
          runDays: const {1, 3, 6},
          maxSessionSeconds: 5400,
          weeklyCapSeconds: 18000,
          createdAt: t0,
        );
        final anchor = DateTime.utc(2030, 3, 4);
        Future<PlanVersionDraft> draft() async => PlanVersionDraft(
          createdAt: t0,
          validFrom: anchor,
          trigger: PlanTrigger.create,
          reason: 'start',
          version: const PlanVersion(),
          inputs: PlanInputs(
            anchor: anchor,
            startWeeklyMinutes: 90,
            today: anchor,
            easyPaceSecondsPerKm: 345.5,
            easyRunCount: 4,
          ),
          summary: const {'larger': false, 'changedUnitCount': 0},
          units: const [],
          readState: planUnitsFingerprint(
            await plans.unitsBetween(anchor, planFarFuture),
          ),
        );
        Matcher rejected() => throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.rejected,
          ),
        );
        s.data.rejectPlanWrites = 2;
        await expectLater(plans.writeVersion(await draft()), rejected());
        await expectLater(plans.writeVersion(await draft()), rejected());
        expect(await plans.history(), isEmpty);
        expect(s.data.rejectPlanWrites, 0);
        expect(s.data.rejectedPlanWrites, 2);
        final stale = await draft();
        final first = await plans.writeVersion(await draft());
        expect(await plans.history(), hasLength(1));
        // Abgelehnt wegen geändertem Lesestand zählt ebenso.
        s.data.planUnits[9] = PlanUnit(
          id: 9,
          day: anchor.add(const Duration(days: 2)),
          kind: PlanUnitKind.easy,
          phase: PlanPhase.entry,
          weekIndex: 0,
          minutes: 30,
          segments: const [],
        );
        s.data.planUnitPlan[9] = first.id;
        await expectLater(plans.writeVersion(stale), rejected());
        expect(s.data.rejectedPlanWrites, 3);
      },
    );
  });

  group('FakeKeyStore', () {
    test('speichert Kopien, liest null für Fehlendes, löscht', () async {
      final s = FakeKeyStore();
      expect(await s.read('k'), isNull);
      final v = Uint8List.fromList([1, 2]);
      await s.write('k', v);
      v[0] = 99;
      expect(await s.read('k'), [1, 2], reason: 'Kopie, nicht Verweis');
      final r = (await s.read('k'))!;
      r[0] = 77;
      expect(await s.read('k'), [1, 2], reason: 'Lesen liefert eine Kopie');
      await s.delete('k');
      expect(await s.read('k'), isNull);
    });

    test('Zugriffsfehler wird als KeyStoreException gemeldet', () async {
      final s = FakeKeyStore()..failWith = 'Keystore defekt';
      await expectLater(s.read('k'), throwsA(isA<KeyStoreException>()));
      await expectLater(
        s.write('k', Uint8List(1)),
        throwsA(isA<KeyStoreException>()),
      );
      await expectLater(s.delete('k'), throwsA(isA<KeyStoreException>()));
    });
  });

  group('FakeHealthConnect', () {
    test('meldet den eingestellten Zustand', () async {
      final h = FakeHealthConnect();
      expect(await h.availability(), HealthConnectAvailability.available);
      h.state = HealthConnectAvailability.updateRequired;
      expect(await h.availability(), HealthConnectAvailability.updateRequired);
    });
  });
}
