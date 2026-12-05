import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

/// Attrappe des Ports: zählt Aufrufe, liefert vorgegebene Sätze je Art.
class _Port implements HealthConnectPort {
  HealthSdkStatus status = HealthSdkStatus.available;
  Set<HealthDataKind> granted = {...HealthDataKind.values};
  final data = <HealthDataKind, List<HealthRecord>>{};

  /// Mehrere Seiten je Art (Token = Index der nächsten Seite); vor [data].
  final pages = <HealthDataKind, List<List<HealthRecord>>>{};
  final reads = <HealthDataKind>[];
  final windows = <(DateTime, DateTime)>[];
  int statusCalls = 0;
  int grantedCalls = 0;
  Object? failWith;

  @override
  Future<HealthSdkStatus> sdkStatus() async {
    statusCalls++;
    return status;
  }

  @override
  Future<Set<HealthDataKind>> grantedKinds() async {
    grantedCalls++;
    return granted;
  }

  @override
  Future<Set<HealthDataKind>> supportedKinds() async =>
      HealthDataKind.values.toSet();

  @override
  Future<Set<HealthDataKind>> requestPermissions(
    Set<HealthDataKind> kinds,
  ) async => granted;

  @override
  Future<bool> openInstall() async => false;
  @override
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  }) async {
    reads.add(kind);
    windows.add((from, to));
    if (failWith != null) throw failWith!;
    final paged = pages[kind];
    if (paged != null) {
      final i = int.parse(pageToken ?? '0');
      return HealthPage(paged[i], i + 1 < paged.length ? '${i + 1}' : null);
    }
    return HealthPage(data[kind] ?? const [], null);
  }
}

final _t0 = DateTime.utc(2026, 11, 10, 8);

HealthRecord _value(
  HealthDataKind k,
  String id,
  double v, {
  String origin = 'app.a',
}) => HealthRecord(
  kind: k,
  id: id,
  origin: origin,
  start: _t0,
  end: _t0,
  value: v,
);

HealthRecord _sleep(String id) => HealthRecord(
  kind: HealthDataKind.sleep,
  id: id,
  origin: 'app.a',
  start: _t0.subtract(const Duration(hours: 8)),
  end: _t0,
);

HealthRecord _exercise(String id) => HealthRecord(
  kind: HealthDataKind.exercise,
  id: id,
  origin: 'app.a',
  start: _t0.subtract(const Duration(hours: 1)),
  end: _t0,
  exerciseType: 56,
);

void main() {
  late _Port port;
  late FakeHealthImportStore store;
  late ConsentService consents;
  late FakeClock clock;
  late HealthImportService svc;

  Future<void> grantAll() async {
    for (final k in HealthDataKind.values) {
      await consents.grant(healthSourceKey(k));
    }
  }

  setUp(() {
    port = _Port();
    store = FakeHealthImportStore();
    clock = FakeClock(_t0);
    consents = ConsentService(_Consents(), clock);
    svc = HealthImportService(
      permissions: port,
      reader: ConsentedHealthReader(port, consents),
      store: store,
      clock: clock,
    );
  });

  test('ohne Einwilligung kein Port-Lesen und kein Speichern', () async {
    port.data[HealthDataKind.sleep] = [_sleep('s1')];
    final r = await svc.run(HealthImportTrigger.manual);
    expect(r.status, HealthImportStatus.done);
    expect(port.reads, isEmpty);
    expect(store.upsertCalls, 0);
    expect(
      r.kinds.values.every((k) => k.status == HealthKindStatus.notConsented),
      isTrue,
    );
  });

  test('Einwilligung einer Art liest keine andere', () async {
    await consents.grant(healthSourceKey(HealthDataKind.sleep));
    port.data[HealthDataKind.sleep] = [_sleep('s1')];
    port.data[HealthDataKind.hrvRmssd] = [
      _value(HealthDataKind.hrvRmssd, 'h1', 50),
    ];
    final r = await svc.run(HealthImportTrigger.manual);
    expect(port.reads, [HealthDataKind.sleep]);
    expect(await store.count(HealthDataKind.sleep), 1);
    expect(await store.count(HealthDataKind.hrvRmssd), 0);
    expect(
      r.kinds[HealthDataKind.hrvRmssd]!.status,
      HealthKindStatus.notConsented,
    );
  });

  test(
    'Recht fehlt trotz Einwilligung: nichts lesen, Löschfrage offen',
    () async {
      await grantAll();
      port.granted = {...HealthDataKind.values}..remove(HealthDataKind.sleep);
      port.data[HealthDataKind.sleep] = [_sleep('s1')];
      final r = await svc.run(HealthImportTrigger.manual);
      expect(port.reads, isNot(contains(HealthDataKind.sleep)));
      expect(
        r.kinds[HealthDataKind.sleep]!.status,
        HealthKindStatus.permissionMissing,
      );
      expect(
        await consents.isDeleteQuestionOpen(
          healthSourceKey(HealthDataKind.sleep),
        ),
        isTrue,
      );
      expect(
        await consents.isDeleteQuestionOpen(
          healthSourceKey(HealthDataKind.hrvRmssd),
        ),
        isFalse,
      );
      // Die Einwilligung selbst bleibt unberührt.
      expect(
        await consents.isGranted(healthSourceKey(HealthDataKind.sleep)),
        isTrue,
      );
    },
  );

  test('Recht fehlt, aber keine Einwilligung: keine Löschfrage', () async {
    port.granted = {};
    await svc.run(HealthImportTrigger.manual);
    for (final k in HealthDataKind.values) {
      expect(await consents.isDeleteQuestionOpen(healthSourceKey(k)), isFalse);
    }
  });

  test('Rechte und Status werden vor jedem Lauf frisch geprüft', () async {
    await grantAll();
    await svc.run(HealthImportTrigger.manual);
    await svc.run(HealthImportTrigger.manual);
    expect(port.statusCalls, 2);
    expect(port.grantedCalls, 2);
  });

  test('Health Connect nicht verfügbar: nichts gelesen', () async {
    await grantAll();
    for (final s in [
      HealthSdkStatus.unavailable,
      HealthSdkStatus.updateRequired,
    ]) {
      port.status = s;
      final r = await svc.run(HealthImportTrigger.manual);
      expect(r.status, HealthImportStatus.unavailable);
    }
    expect(port.reads, isEmpty);
    expect(port.grantedCalls, 0);
  });

  test('Sperre 15 min; Jetzt abrufen umgeht sie', () async {
    await grantAll();
    expect(
      (await svc.run(HealthImportTrigger.appStart)).status,
      HealthImportStatus.done,
    );
    clock.advance(const Duration(minutes: 14, seconds: 59));
    expect(
      (await svc.run(HealthImportTrigger.todayOpened)).status,
      HealthImportStatus.throttled,
    );
    expect(
      (await svc.run(HealthImportTrigger.manual)).status,
      HealthImportStatus.done,
    );
    // Der manuelle Lauf setzt die Sperre neu.
    clock.advance(const Duration(minutes: 14));
    expect(
      (await svc.run(HealthImportTrigger.todayOpened)).status,
      HealthImportStatus.throttled,
    );
    clock.advance(const Duration(minutes: 1));
    expect(
      (await svc.run(HealthImportTrigger.todayOpened)).status,
      HealthImportStatus.done,
    );
  });

  test('Wiederholung: Upsert ohne Duplikate', () async {
    await grantAll();
    port.data[HealthDataKind.sleep] = [_sleep('s1')];
    port.data[HealthDataKind.hrvRmssd] = [
      _value(HealthDataKind.hrvRmssd, 'h1', 50),
      _value(HealthDataKind.hrvRmssd, 'h2', 60),
    ];
    port.data[HealthDataKind.exercise] = [_exercise('e1')];
    await svc.run(HealthImportTrigger.manual);
    await svc.run(HealthImportTrigger.manual);
    expect(await store.count(HealthDataKind.sleep), 1);
    expect(await store.count(HealthDataKind.hrvRmssd), 2);
    expect(await store.count(HealthDataKind.exercise), 1);
  });

  test(
    'zweites Fenster beginnt nach dem ersten Lesen, nie vor 30 Tagen',
    () async {
      await consents.grant(healthSourceKey(HealthDataKind.sleep));
      await svc.run(HealthImportTrigger.manual);
      expect(port.windows.last.$1, _t0.subtract(const Duration(days: 30)));
      clock.advance(const Duration(days: 5));
      await svc.run(HealthImportTrigger.manual);
      expect(port.windows.last.$1, _t0.subtract(const Duration(days: 2)));
    },
  );

  test('Werte außerhalb PAR-162 und PAR-017 werden verworfen', () async {
    await grantAll();
    port.data[HealthDataKind.hrvRmssd] = [
      _value(HealthDataKind.hrvRmssd, 'ok1', 1),
      _value(HealthDataKind.hrvRmssd, 'ok2', 200),
      _value(HealthDataKind.hrvRmssd, 'lo', 0.5),
      _value(HealthDataKind.hrvRmssd, 'hi', 200.5),
      _value(HealthDataKind.hrvRmssd, 'nan', double.nan),
    ];
    port.data[HealthDataKind.restingHeartRate] = [
      _value(HealthDataKind.restingHeartRate, 'r1', 30),
      _value(HealthDataKind.restingHeartRate, 'r2', 120),
      _value(HealthDataKind.restingHeartRate, 'r3', 29),
      _value(HealthDataKind.restingHeartRate, 'r4', 121),
    ];
    final r = await svc.run(HealthImportTrigger.manual);
    expect(r.kinds[HealthDataKind.hrvRmssd]!.stored, 2);
    expect(r.kinds[HealthDataKind.hrvRmssd]!.rejected, 3);
    expect(r.kinds[HealthDataKind.restingHeartRate]!.stored, 2);
    expect(r.kinds[HealthDataKind.restingHeartRate]!.rejected, 2);
    expect(store.records(HealthDataKind.hrvRmssd).map((x) => x.id).toSet(), {
      'ok1',
      'ok2',
    });
  });

  test('Pulsverlauf nur mit eigener Einwilligung für Puls', () async {
    await consents.grant(healthSourceKey(HealthDataKind.exercise));
    port.data[HealthDataKind.exercise] = [_exercise('e1')];
    port.data[HealthDataKind.heartRate] = [
      HealthRecord(
        kind: HealthDataKind.heartRate,
        id: 'p1',
        origin: 'app.a',
        start: _t0,
        end: _t0,
        samples: [HealthHeartRateSample(_t0, 140)],
      ),
    ];
    await svc.run(HealthImportTrigger.manual);
    expect(port.reads, [HealthDataKind.exercise]);
    expect((await store.exerciseHeartRate('e1')), isEmpty);

    await consents.grant(healthSourceKey(HealthDataKind.heartRate));
    final r = await svc.run(HealthImportTrigger.manual);
    expect(r.kinds[HealthDataKind.heartRate]!.stored, 1);
    expect((await store.exerciseHeartRate('e1')), hasLength(1));
  });

  test('Sperre gilt über einen Neustart; Jetzt abrufen umgeht sie', () async {
    await grantAll();
    final stored = await FakeStorage().open(Uint8List(32));
    HealthImportService fresh() => HealthImportService(
      permissions: port,
      reader: ConsentedHealthReader(port, consents),
      store: store,
      clock: clock,
      settings: stored.settings,
    );
    expect(
      (await fresh().run(HealthImportTrigger.appStart)).status,
      HealthImportStatus.done,
    );
    // Neuer Dienst = neuer Prozess: kein Stand im Arbeitsspeicher, auch die
    // monotone Uhr beginnt neu.
    clock.advance(const Duration(minutes: 14, seconds: 59));
    final restarted = fresh();
    final reads = port.reads.length;
    expect(
      (await restarted.run(HealthImportTrigger.appStart)).status,
      HealthImportStatus.throttled,
    );
    expect(port.reads.length, reads);
    expect(
      (await restarted.run(HealthImportTrigger.manual)).status,
      HealthImportStatus.done,
    );
    // Der manuelle Lauf hat den Zeitpunkt erneuert.
    clock.advance(const Duration(minutes: 14));
    expect(
      (await fresh().run(HealthImportTrigger.todayOpened)).status,
      HealthImportStatus.throttled,
    );
    clock.advance(const Duration(minutes: 1));
    expect(
      (await fresh().run(HealthImportTrigger.todayOpened)).status,
      HealthImportStatus.done,
    );
  });

  test(
    'Merker der Sperre: unlesbar oder in der Zukunft sperrt nicht',
    () async {
      await grantAll();
      for (final v in ['kaputt', '${_t0.millisecondsSinceEpoch + 60000}']) {
        final stored = await FakeStorage().open(Uint8List(32));
        await stored.settings.set(
          HealthImportService.lastImportKey,
          v,
          at: _t0,
        );
        final s = HealthImportService(
          permissions: port,
          reader: ConsentedHealthReader(port, consents),
          store: store,
          clock: clock,
          settings: stored.settings,
        );
        expect(
          (await s.run(HealthImportTrigger.appStart)).status,
          HealthImportStatus.done,
        );
      }
    },
  );

  test('ohne Einwilligung oder Recht bleibt der Speicher unberührt', () async {
    final stored = await FakeStorage().open(Uint8List(32));
    HealthImportService build() => HealthImportService(
      permissions: port,
      reader: ConsentedHealthReader(port, consents),
      store: store,
      clock: clock,
      settings: stored.settings,
    );
    await build().run(HealthImportTrigger.appStart);
    // Eingewilligt, aber ohne Recht in Health Connect: auch nichts gelesen.
    await grantAll();
    port.granted = {};
    await build().run(HealthImportTrigger.appStart);
    expect(await stored.settings.all(), isEmpty);
    port.granted = {HealthDataKind.sleep};
    await build().run(HealthImportTrigger.appStart);
    expect(
      await stored.settings.all(),
      contains(HealthImportService.lastImportKey),
    );
  });

  test('Merker der Sperre liegt nicht im Archiv', () {
    expect(
      archiveExcludedSettingKeys,
      contains(HealthImportService.lastImportKey),
    );
  });

  test('Widerruf während des Lesens: nichts gespeichert', () async {
    await consents.grant(healthSourceKey(HealthDataKind.sleep));
    port.data[HealthDataKind.sleep] = [_sleep('s1')];
    final revoking = _RevokingPort(port, () async {
      await consents.revoke(healthSourceKey(HealthDataKind.sleep));
    });
    final s = HealthImportService(
      permissions: revoking,
      reader: ConsentedHealthReader(revoking, consents),
      store: store,
      clock: clock,
    );
    final r = await s.run(HealthImportTrigger.manual);
    expect(
      r.kinds[HealthDataKind.sleep]!.status,
      HealthKindStatus.revokedWhileReading,
    );
    expect(await store.count(HealthDataKind.sleep), 0);
  });

  test(
    'Widerruf zwischen zwei Seiten: keine weitere Seite, nichts gespeichert',
    () async {
      const kind = HealthDataKind.sleep;
      await consents.grant(healthSourceKey(kind));
      port.pages[kind] = [
        [_sleep('s1')],
        [_sleep('s2')],
        [_sleep('s3')],
      ];
      final revoking = _RevokingPort(port, () async {
        if (port.reads.length == 1) {
          await consents.revoke(healthSourceKey(kind));
        }
      });
      final s = HealthImportService(
        permissions: revoking,
        reader: ConsentedHealthReader(revoking, consents),
        store: store,
        clock: clock,
      );
      final r = await s.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.status, HealthKindStatus.revokedWhileReading);
      expect(port.reads, [kind]);
      expect(store.upsertCalls, 0);
      expect(await store.count(kind), 0);
    },
  );

  test('mit Einwilligung werden alle Seiten gelesen und gespeichert', () async {
    const kind = HealthDataKind.sleep;
    await consents.grant(healthSourceKey(kind));
    port.pages[kind] = [
      [_sleep('s1')],
      [_sleep('s2')],
    ];
    final r = await svc.run(HealthImportTrigger.manual);
    expect(r.kinds[kind]!.status, HealthKindStatus.imported);
    expect(port.reads, [kind, kind]);
    expect(await store.count(kind), 2);
  });

  test(
    'Widerruf des Pulsverlaufs während des Lesens: nichts gespeichert',
    () async {
      await consents.grant(healthSourceKey(HealthDataKind.exercise));
      await consents.grant(healthSourceKey(HealthDataKind.heartRate));
      port.data[HealthDataKind.exercise] = [_exercise('e1')];
      port.data[HealthDataKind.heartRate] = [
        HealthRecord(
          kind: HealthDataKind.heartRate,
          id: 'p1',
          origin: 'app.a',
          start: _t0,
          end: _t0,
          samples: [HealthHeartRateSample(_t0, 140)],
        ),
      ];
      final revoking = _RevokingPort(port, () async {
        await consents.revoke(healthSourceKey(HealthDataKind.heartRate));
      }, onlyKind: HealthDataKind.heartRate);
      final s = HealthImportService(
        permissions: revoking,
        reader: ConsentedHealthReader(revoking, consents),
        store: store,
        clock: clock,
      );
      final r = await s.run(HealthImportTrigger.manual);
      expect(
        r.kinds[HealthDataKind.heartRate]!.status,
        HealthKindStatus.revokedWhileReading,
      );
      expect(await store.exerciseHeartRate('e1'), isEmpty);
    },
  );

  test('Fehler beim Lesen: Art scheitert, andere laufen weiter', () async {
    await grantAll();
    port.failWith = const HealthReadException(HealthReadError.busy);
    var r = await svc.run(HealthImportTrigger.manual);
    expect(r.kinds[HealthDataKind.sleep]!.status, HealthKindStatus.failed);
    expect(port.reads.toSet().length, greaterThan(1));
    port.reads.clear();
    port.failWith = const HealthReadException(HealthReadError.rateLimited);
    r = await svc.run(HealthImportTrigger.manual);
    expect(port.reads, hasLength(1)); // Rate-Limit: Rest wird nicht versucht.
    port.failWith = const HealthReadException(
      HealthReadError.permissionMissing,
    );
    r = await svc.run(HealthImportTrigger.manual);
    expect(
      r.kinds[HealthDataKind.sleep]!.status,
      HealthKindStatus.permissionMissing,
    );
    expect(
      await consents.isDeleteQuestionOpen(
        healthSourceKey(HealthDataKind.sleep),
      ),
      isTrue,
    );
  });

  group('geplante Einheiten (PAR-251)', () {
    const kind = HealthDataKind.plannedExercise;
    // Fester Tag: 2026-11-10 08:00 UTC (Versatz 0); heute ist der 10.11.
    HealthRecord planned(
      String id,
      DateTime start, {
      int type = 70,
      int? offsetSeconds,
      Duration length = const Duration(hours: 1),
      String origin = 'app.plan',
    }) => HealthRecord(
      kind: kind,
      id: id,
      origin: origin,
      start: start,
      end: start.add(length),
      offsetSeconds: offsetSeconds,
      exerciseType: type,
      hasExplicitTime: true,
    );

    Future<List<HealthPlannedExercise>> saved() =>
        store.plannedExercises(DateTime.utc(2000), DateTime.utc(2100));

    test('nur mit eigener Einwilligung und Recht gelesen; die der Trainingseinheiten genügt nicht und umgekehrt', () async {
      port.data[kind] = [planned('p1', DateTime.utc(2026, 11, 12, 17))];
      port.data[HealthDataKind.exercise] = [_exercise('e1')];

      // Nur Trainingseinheiten: geplante werden nicht gelesen.
      await consents.grant(healthSourceKey(HealthDataKind.exercise));
      var r = await svc.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.status, HealthKindStatus.notConsented);
      expect(port.reads, isNot(contains(kind)));
      expect(await store.count(kind), 0);

      // Nur geplante: Trainingseinheiten werden nicht gelesen.
      await consents.revoke(healthSourceKey(HealthDataKind.exercise));
      await consents.grant(healthSourceKey(kind));
      port.reads.clear();
      r = await svc.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.status, HealthKindStatus.imported);
      expect(
        r.kinds[HealthDataKind.exercise]!.status,
        HealthKindStatus.notConsented,
      );
      expect(port.reads, [kind]);
      expect(await store.count(kind), 1);

      // Einwilligung, aber kein Recht: nicht gelesen.
      await store.deleteKind(kind);
      port.granted = {...HealthDataKind.values}..remove(kind);
      port.reads.clear();
      r = await svc.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.status, HealthKindStatus.permissionMissing);
      expect(port.reads, isEmpty);
      expect(await store.count(kind), 0);
    });

    test('Fenster über die Zeitumstellung: heute 00:00 bis 14 Tage danach 00:00 Ortszeit', () async {
      // 2026-03-28 23:30 Ortszeit (+01:00), Tag vor der Umstellung auf +02:00.
      final dst = _DstClock(DateTime.utc(2026, 3, 28, 22, 30));
      final s = HealthImportService(
        permissions: port,
        reader: ConsentedHealthReader(port, consents),
        store: store,
        clock: dst,
      );
      await consents.grant(healthSourceKey(kind));
      port.data[kind] = [
        // 2026-04-10 18:00 Ortszeit (+02:00).
        planned('in', DateTime.utc(2026, 4, 10, 16)),
        // 2026-04-11 00:00 Ortszeit: erster Augenblick nach dem Fenster.
        planned('out', DateTime.utc(2026, 4, 10, 22)),
        // 2026-03-27 23:59 Ortszeit: vor dem Fenster.
        planned('before', DateTime.utc(2026, 3, 27, 22, 59)),
      ];
      final r = await s.run(HealthImportTrigger.manual);
      expect(port.windows.single, (
        DateTime.utc(2026, 3, 27, 23),
        DateTime.utc(2026, 4, 10, 22),
      ));
      expect(r.kinds[kind]!.stored, 1);
      final all = await saved();
      expect(all.map((p) => p.id), ['in']);
      expect(all.single.day, DateTime.utc(2026, 4, 10));
    });

    test(
      'nur Typen 13, 70 und 81 gespeichert; Bereich und Stufe leer',
      () async {
        await consents.grant(healthSourceKey(kind));
        final at = DateTime.utc(2026, 11, 12, 17);
        port.data[kind] = [
          for (final t in [13, 70, 81, 56, 0]) planned('t$t', at, type: t),
        ];
        final r = await svc.run(HealthImportTrigger.manual);
        expect(r.kinds[kind]!.stored, 3);
        expect(r.kinds[kind]!.rejected, 0);
        final all = await saved();
        expect(all.map((p) => p.id).toSet(), {'t13', 't70', 't81'});
        expect(all.map((p) => p.exerciseType).toSet(), {13, 70, 81});
        expect(all.every((p) => p.strength == null), isTrue);
      },
    );

    test(
      'Ersetzen: fehlende gelöscht, geänderte überschrieben, gestrige gelöscht',
      () async {
        await consents.grant(healthSourceKey(kind));
        port.data[kind] = [
          planned('keep', DateTime.utc(2026, 11, 12, 17)),
          planned('gone', DateTime.utc(2026, 11, 13, 17)),
        ];
        await svc.run(HealthImportTrigger.manual);
        // Eine geplante Einheit von gestern (aus einem früheren Abruf).
        await store.replacePlannedExercises(
          DateTime.utc(2026, 11, 9),
          DateTime.utc(2026, 11, 10),
          fromDay: DateTime.utc(2026, 11, 9),
          planned: [
            HealthPlannedExercise(
              id: 'yesterday',
              origin: 'app.plan',
              day: DateTime.utc(2026, 11, 9),
              start: DateTime.utc(2026, 11, 9, 17),
              end: DateTime.utc(2026, 11, 9, 18),
              hasExplicitTime: true,
              exerciseType: 70,
            ),
          ],
        );
        expect(await store.count(kind), 3);

        port.data[kind] = [planned('keep', DateTime.utc(2026, 11, 15, 17))];
        await svc.run(HealthImportTrigger.manual);
        final all = await saved();
        expect(all.map((p) => p.id), ['keep']);
        expect(all.single.day, DateTime.utc(2026, 11, 15));
      },
    );

    test('Tag: Versatz des Satzes gilt, auch wenn das Gerät in einer anderen Zone steht; sonst der des Geräts', () async {
      clock.utcOffset = const Duration(hours: 9);
      await consents.grant(healthSourceKey(kind));
      // 2026-11-12 23:30 bei +02:00 = 21:30 UTC = 2026-11-13 06:30 bei +09:00.
      final at = DateTime.utc(2026, 11, 12, 21, 30);
      port.data[kind] = [
        planned('with', at, offsetSeconds: 2 * 3600),
        planned('without', at),
      ];
      await svc.run(HealthImportTrigger.manual);
      final days = {for (final p in await saved()) p.id: p.day};
      expect(days['with'], DateTime.utc(2026, 11, 12));
      expect(days['without'], DateTime.utc(2026, 11, 13));
    });

    test('Widerruf während des Lesens: nichts gespeichert', () async {
      await consents.grant(healthSourceKey(kind));
      port.data[kind] = [planned('p1', DateTime.utc(2026, 11, 12, 17))];
      final revoking = _RevokingPort(port, () async {
        await consents.revoke(healthSourceKey(kind));
      }, onlyKind: kind);
      final s = HealthImportService(
        permissions: revoking,
        reader: ConsentedHealthReader(revoking, consents),
        store: store,
        clock: clock,
      );
      final r = await s.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.status, HealthKindStatus.revokedWhileReading);
      expect(await store.count(kind), 0);
    });

    test(
      'Ratenbegrenzung bricht ab; Sperre 15 min wie bei den anderen Arten',
      () async {
        await consents.grant(healthSourceKey(kind));
        port.failWith = const HealthReadException(HealthReadError.rateLimited);
        var r = await svc.run(HealthImportTrigger.manual);
        expect(r.kinds[kind]!.status, HealthKindStatus.failed);
        expect(r.kinds[kind]!.error, HealthReadError.rateLimited);
        expect(port.reads, [kind]);

        port.failWith = null;
        port.data[kind] = [planned('p1', DateTime.utc(2026, 11, 12, 17))];
        r = await svc.run(HealthImportTrigger.manual);
        expect(r.kinds[kind]!.stored, 1);
        port.reads.clear();
        clock.advance(const Duration(minutes: 14, seconds: 59));
        r = await svc.run(HealthImportTrigger.todayOpened);
        expect(r.status, HealthImportStatus.throttled);
        expect(port.reads, isEmpty);
      },
    );

    test('ungültige Sätze (leere ID, Ende vor Beginn) werden gezählt und verworfen', () async {
      await consents.grant(healthSourceKey(kind));
      final at = DateTime.utc(2026, 11, 12, 17);
      port.data[kind] = [
        planned('', at),
        planned('neg', at, length: const Duration(minutes: -1)),
        planned('ok', at),
        // Ungültig zählt vor dem Typfilter.
        planned('', at, type: 56),
      ];
      final r = await svc.run(HealthImportTrigger.manual);
      expect(r.kinds[kind]!.rejected, 3);
      expect(r.kinds[kind]!.stored, 1);
      expect((await saved()).map((p) => p.id), ['ok']);
    });
  });

  test(
    'Einwilligung und Löschfrage stehen nicht im Archiv-Rahmen der Quellen',
    () async {
      expect(healthSourceKey(HealthDataKind.hrvRmssd), 'health.hrv_rmssd');
      expect(deleteQuestionKey('health.sleep'), 'health.sleep.delete_question');
      await consents.grant(healthSourceKey(HealthDataKind.sleep));
      expect(await consents.isGranted(mapProviderSourceKey), isFalse);
    },
  );

  test('ArchiveRestoreService.isEmpty kennt Importdaten', () async {
    final storage = FakeStorage();
    final session = await storage.open(Uint8List(32));
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    final health = (session as HealthStorage).health;
    await health.upsertSleep([_sleep('s1')]);
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
    await health.deleteKind(HealthDataKind.sleep);
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
  });
}

class _Consents implements ConsentStore {
  final data = <String, ConsentState>{};
  @override
  Future<ConsentState?> get(String k) async => data[k];
  @override
  Future<Map<String, ConsentState>> all() async => data;
  @override
  Future<void> set(String k, ConsentState s, {required DateTime at}) async =>
      data[k] = s;
}

class _RevokingPort implements HealthConnectPort {
  _RevokingPort(this._inner, this._onRead, {this.onlyKind});
  final _Port _inner;
  final HealthDataKind? onlyKind;
  final Future<void> Function() _onRead;

  @override
  Future<HealthSdkStatus> sdkStatus() => _inner.sdkStatus();
  @override
  Future<Set<HealthDataKind>> grantedKinds() => _inner.grantedKinds();
  @override
  Future<Set<HealthDataKind>> supportedKinds() => _inner.supportedKinds();
  @override
  Future<Set<HealthDataKind>> requestPermissions(Set<HealthDataKind> k) =>
      _inner.requestPermissions(k);
  @override
  Future<bool> openInstall() async => false;
  @override
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  }) async {
    final p = await _inner.readPage(
      kind: kind,
      from: from,
      to: to,
      pageToken: pageToken,
    );
    if (onlyKind == null || onlyKind == kind) await _onRead();
    return p;
  }
}

/// Uhr mit Zeitumstellung am 2026-03-29 01:00 UTC: vorher +01:00, danach +02:00.
class _DstClock implements Clock {
  _DstClock(this._now);
  final DateTime _now;
  static final _switch = DateTime.utc(2026, 3, 29, 1);

  @override
  DateTime now() => _now;

  @override
  Duration monotonic() => Duration.zero;

  @override
  Duration utcOffsetAt(DateTime at) => at.toUtc().isBefore(_switch)
      ? const Duration(hours: 1)
      : const Duration(hours: 2);
}
