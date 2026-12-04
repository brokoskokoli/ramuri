import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/sensors/run_heart_rate.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';

/// Sensor, dessen Suche mit einem Fehler endet (Bluetooth aus).
class _FailingScan extends FakeHeartRateSensor {
  @override
  Stream<HeartRateDevice> scan() => Stream.error(StateError('bluetooth off'));
}

/// Sensor mit vorgegebenen Verbindungen: je Gerät eine Warteschlange von
/// Strömen für die nächsten `connect`-Aufrufe; danach das normale Verhalten.
class _ScriptedSensor extends FakeHeartRateSensor {
  final plans = <String, List<Stream<HeartRateEvent> Function()>>{};
  int connects = 0;

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    connects++;
    final plan = plans[deviceId];
    if (plan != null && plan.isNotEmpty) return plan.removeAt(0)();
    return super.connect(deviceId);
  }
}

/// Gerätespeicher, bei dem `upsert` eines Geräts auf ein Signal wartet.
class _GatedStore implements KnownDeviceStore {
  _GatedStore(this.inner, this.gatedId, this.gate);

  final KnownDeviceStore inner;
  final String gatedId;
  final Future<void> gate;

  @override
  Future<List<KnownDevice>> list() => inner.list();

  @override
  Future<void> upsert(
    String deviceId, {
    String? displayName,
    required DateTime at,
  }) async {
    if (deviceId == gatedId) await gate;
    return inner.upsert(deviceId, displayName: displayName, at: at);
  }

  @override
  Future<void> setPreferred(String? deviceId) => inner.setPreferred(deviceId);

  @override
  Future<void> markUsed(String deviceId, {required DateTime at}) =>
      inner.markUsed(deviceId, at: at);
}

/// Gerätespeicher, der ein Gerät nach dem Löschen nicht mehr listet und die
/// `upsert`-Aufrufe zählt; `upsert` von [gatedId] wartet auf das Signal.
class _ForgetfulStore implements KnownDeviceStore {
  _ForgetfulStore(this.inner, this.gatedId, this.gate);

  final KnownDeviceStore inner;
  final String gatedId;
  final Future<void> gate;
  final hidden = <String>{};
  final upserts = <String>[];

  @override
  Future<List<KnownDevice>> list() async => [
    for (final k in await inner.list())
      if (!hidden.contains(k.deviceId)) k,
  ];

  @override
  Future<void> upsert(
    String deviceId, {
    String? displayName,
    required DateTime at,
  }) async {
    upserts.add(deviceId);
    if (deviceId == gatedId) await gate;
    return inner.upsert(deviceId, displayName: displayName, at: at);
  }

  @override
  Future<void> setPreferred(String? deviceId) => inner.setPreferred(deviceId);

  @override
  Future<void> markUsed(String deviceId, {required DateTime at}) =>
      inner.markUsed(deviceId, at: at);
}

/// Sensor, dessen Verbindungen der Test von Hand steuert (kein Zeitablauf):
/// `up` meldet "verbunden", `fail` lässt den Versuch scheitern.
class _ManualSensor extends FakeHeartRateSensor {
  final order = <String>[];
  final _ctrls = <String, StreamController<HeartRateEvent>>{};

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    order.add(deviceId);
    final c = _ctrls[deviceId] = StreamController<HeartRateEvent>();
    return c.stream;
  }

  void up(String id) => _ctrls[id]!.add(HeartRateConnected(id));
  void fail(String id) => _ctrls[id]!.addError(StateError('timeout'));

  /// Der Strom endet ohne Verbindung (Abbruch ohne Fehler).
  void end(String id) => unawaited(_ctrls[id]!.close());

  /// Verbindungsabbruch eines verbundenen Geräts.
  void lose(String id) =>
      _ctrls[id]!.add(HeartRateDisconnected(id, lost: true));
  bool hasListener(String id) => _ctrls[id]?.hasListener ?? false;
}

/// Speicher, dessen `upsert` für [failId] wirft.
class _ThrowingStore implements KnownDeviceStore {
  _ThrowingStore(this.inner, this.failId);
  final KnownDeviceStore inner;
  final String failId;

  @override
  Future<List<KnownDevice>> list() => inner.list();

  @override
  Future<void> setPreferred(String? deviceId) => inner.setPreferred(deviceId);

  @override
  Future<void> markUsed(String deviceId, {required DateTime at}) =>
      inner.markUsed(deviceId, at: at);

  @override
  Future<void> upsert(
    String deviceId, {
    String? displayName,
    required DateTime at,
  }) {
    if (deviceId == failId) throw StateError('Speicherfehler');
    return inner.upsert(deviceId, displayName: displayName, at: at);
  }
}

Stream<HeartRateEvent> _failing() => Stream.error(StateError('timeout'));

class _Rig {
  _Rig({
    FakeHeartRateSensor? sensor,
    FakeStorage? storage,
    this.bluetooth,
    Future<void> Function()? requestPermissions,
    this.bluetoothGranted,
  }) : sensor = sensor ?? FakeHeartRateSensor(),
       storage = storage ?? FakeStorage() {
    manager = SensorManager(
      sensor: this.sensor,
      clock: clock,
      reconnectDelay: const Duration(seconds: 5),
      bluetooth: bluetooth,
      bluetoothGranted: bluetoothGranted,
      requestPermissions:
          requestPermissions ?? () async => permissionRequests++,
    );
  }

  final Future<bool> Function()? bluetoothGranted;
  final FakeBluetoothSwitch? bluetooth;
  final FakeHeartRateSensor sensor;
  final FakeStorage storage;
  final clock = FakeClock(DateTime.utc(2026, 6, 1));
  int permissionRequests = 0;
  late final StorageSession session;
  late final KnownDeviceStore store;
  late final SensorManager manager;

  /// Öffnet die Sitzung (wie der App-Start) und nimmt deren Gerätespeicher.
  Future<void> open() async {
    final session = await storage.open(Uint8List(32));
    this.session = session;
    store = session.devices;
    await manager.attachStore(store);
  }

  Future<void> connect(WidgetTester t, String id, {String? name}) async {
    await manager.connect(id, name: name);
    await t.pump();
  }

  void reading(String id, int bpm) => sensor.emitReading(id, clock.now(), bpm);
}

void main() {
  testWidgets('Start und Anbinden des Speichers fragen nichts ab', (t) async {
    final r = _Rig();
    await r.open();
    await r.manager.reloadKnown();
    expect(r.permissionRequests, 0);
    expect(r.sensor.connectedIds, isEmpty);
    expect(r.manager.scanning, isFalse);
    expect(r.manager.problem, isNull);
  });

  testWidgets('bekannte Geräte und Bevorzugung überstehen den Neustart', (
    t,
  ) async {
    final storage = FakeStorage();
    final a = _Rig(storage: storage);
    await a.open();
    await a.connect(t, 'g1', name: 'Gurt 1');
    await a.connect(t, 'g2', name: 'Gurt 2');
    await a.manager.setPreferred('g2');
    a.manager.dispose();

    // Neuer Prozess, derselbe Speicher.
    final b = _Rig(storage: storage);
    await b.open();
    expect(b.manager.knownEntries.map((e) => e.id), ['g1', 'g2']);
    expect(b.manager.knownEntries.map((e) => e.name), ['Gurt 1', 'Gurt 2']);
    expect(b.manager.knownEntries.where((e) => e.preferred).single.id, 'g2');
    expect(b.manager.selector.preferredId, 'g2');
    // Nichts verbindet sich von selbst.
    expect(b.sensor.connectedIds, isEmpty);
    expect(b.permissionRequests, 0);
    // Änderbar.
    await b.manager.setPreferred('g1');
    expect(b.manager.selector.preferredId, 'g1');
    await b.manager.setPreferred(null);
    expect(b.manager.selector.preferredId, isNull);
  });

  testWidgets('Bevorzugung nach dem Verbinden: bevorzugtes wird Quelle, im '
      'Lauf nicht mehr', (t) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1', name: 'Gurt 1');
    await r.connect(t, 'g2', name: 'Gurt 2');
    expect(r.manager.selector.activeId, 'g1');
    await r.manager.setPreferred('g2');
    expect(
      r.manager.selector.activeId,
      'g2',
      reason: 'vor dem Lauf gewinnt es',
    );
    // Lauf startet: Quelle g2; spätere Änderung wechselt sie nicht.
    final run = r.manager.beginRun();
    expect(run.activeId, 'g2');
    await r.manager.setPreferred('g1');
    expect(run.activeId, 'g2');
    expect(run.switches, isEmpty);
    // Nach manueller Wahl im Lauf bleibt sie auch bei neuer Bevorzugung.
    expect(run.select('g1'), isTrue);
    await r.manager.setPreferred('g2');
    expect(run.activeId, 'g1');
    run.close();
    r.manager.dispose();
  });

  testWidgets('Puls nur bei Verbindung, nach Trennen keine Werte', (t) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1');
    final got = <int>[];
    r.manager.activeReadings.listen((e) => got.add(e.beatsPerMinute));
    r.reading('g1', 120);
    await t.pump();
    expect(r.manager.knownEntries.single.bpm, 120);
    expect(got, [120]);

    r.manager.disconnect('g1');
    await t.pump();
    final e = r.manager.knownEntries.single;
    expect(e.state, SensorLinkState.idle);
    expect(e.bpm, isNull);
    expect(r.sensor.connectedIds, isEmpty);
    expect(r.manager.selector.connectedIds, isEmpty);
    expect(r.manager.selector.activeId, isNull);
    expect(() => r.reading('g1', 130), throwsStateError);
    // Nach Trennen kein Neuverbinden.
    await t.pump(const Duration(minutes: 1));
    expect(r.sensor.connectedIds, isEmpty);
    expect(got, [120]);
  });

  testWidgets('Batterie nur, wenn gemeldet', (t) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1');
    r.reading('g1', 100);
    await t.pump();
    expect(r.manager.knownEntries.single.batteryPercent, isNull);
    r.sensor.emitBattery('g1', 64);
    await t.pump();
    expect(r.manager.knownEntries.single.batteryPercent, 64);
    r.manager.disconnect('g1');
    expect(r.manager.knownEntries.single.batteryPercent, isNull);
  });

  testWidgets('Verlust: Neuverbinden desselben Geräts ohne Wechsel', (t) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1');
    await r.connect(t, 'g2');
    expect(r.manager.selector.activeId, 'g1');

    unawaited(r.sensor.drop('g1'));
    await t.pump();
    expect(r.manager.knownEntries.first.state, SensorLinkState.reconnecting);
    expect(r.manager.knownEntries.first.bpm, isNull);
    expect(r.manager.selector.activeId, 'g2');

    await t.pump(const Duration(seconds: 5));
    expect(r.sensor.connectedIds, {'g1', 'g2'});
    expect(r.manager.knownEntries.first.state, SensorLinkState.connected);
    // Kein Rückwechsel auf g1 (OQ-0037); nur der eine Wechsel durch den Verlust.
    expect(r.manager.selector.activeId, 'g2');
    expect(r.manager.selector.switches, hasLength(1));
  });

  testWidgets('Verlust des einzigen Geräts: Neuverbinden ohne Wechsel', (
    t,
  ) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1');
    unawaited(r.sensor.drop('g1'));
    await t.pump();
    expect(r.manager.selector.activeId, isNull);
    await t.pump(const Duration(seconds: 5));
    expect(r.manager.selector.activeId, 'g1');
    expect(r.manager.selector.switches, isEmpty);
    r.reading('g1', 90);
    await t.pump();
    expect(r.manager.knownEntries.single.bpm, 90);
  });

  testWidgets('Neuverbinden scheitert: weiter versuchen, nach Trennen nicht', (
    t,
  ) async {
    final sensor = _ScriptedSensor();
    final r = _Rig(sensor: sensor);
    await r.open();
    await r.connect(t, 'g1');
    sensor.plans['g1'] = [_failing, _failing];
    unawaited(sensor.drop('g1'));
    await t.pump();
    expect(sensor.connects, 1);

    // Zwei Versuche scheitern (Gerät außer Reichweite), der Takt bleibt.
    for (final n in [2, 3]) {
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(sensor.connects, n);
      expect(r.manager.knownEntries.single.state, SensorLinkState.reconnecting);
      expect(r.manager.problem, isNull);
    }
    await t.pump(const Duration(seconds: 5));
    expect(sensor.connects, 4);
    expect(r.manager.knownEntries.single.state, SensorLinkState.connected);
    expect(r.manager.selector.switches, isEmpty);

    // Nach bewusstem Trennen kein weiterer Versuch, auch mitten im Warten.
    sensor.plans['g1'] = [_failing];
    unawaited(sensor.drop('g1'));
    await t.pump(const Duration(seconds: 5));
    await t.pump();
    expect(sensor.connects, 5);
    r.manager.disconnect('g1');
    await t.pump(const Duration(minutes: 2));
    expect(sensor.connects, 5);
    expect(r.manager.knownEntries.single.state, SensorLinkState.idle);
  });

  testWidgets('Strom endet ohne Abbruch-Ereignis: Selector wechselt', (
    t,
  ) async {
    for (final ending in <Stream<HeartRateEvent> Function()>[
      () => Stream.value(const HeartRateConnected('g1')),
      () => (() async* {
        yield const HeartRateConnected('g1');
        throw StateError('link');
      })(),
    ]) {
      final sensor = _ScriptedSensor();
      sensor.plans['g1'] = [ending];
      final r = _Rig(sensor: sensor);
      await r.open();
      await r.connect(t, 'g1');
      await r.connect(t, 'g2');
      await t.pump();
      expect(r.manager.selector.activeId, 'g2');
      expect(
        r.manager.selector.switches.single.reason,
        SourceSwitchReason.lost,
      );
      r.manager.disconnect('g1');
      r.manager.disconnect('g2');
      await t.pump();
    }
  });

  testWidgets('Doppeltipp auf Verbinden verbindet nur einmal', (t) async {
    final sensor = _ScriptedSensor();
    final r = _Rig(sensor: sensor);
    await r.open();
    final a = r.manager.connect('g1');
    final b = r.manager.connect('g1');
    await Future.wait([a, b]);
    await t.pump();
    expect(sensor.connects, 1);
    expect(r.permissionRequests, 1);
    expect(r.manager.connectedIds, {'g1'});

    // Trennen während die Rechte/der Speicher noch laufen: kein Verbinden.
    final c = r.manager.connect('g2');
    r.manager.disconnect('g2');
    await c;
    await t.pump();
    expect(sensor.connects, 1);
    expect(r.manager.connectedIds, {'g1'});
  });

  testWidgets('Alle Daten löschen trennt Geräte und stoppt Neuverbinden', (
    t,
  ) async {
    final sensor = _ScriptedSensor();
    final r = _Rig(sensor: sensor);
    await r.open();
    await r.connect(t, 'g1');
    await r.connect(t, 'g2');
    unawaited(sensor.drop('g2'));
    await t.pump();
    expect(r.manager.knownEntries.last.state, SensorLinkState.reconnecting);

    await r.session.deleteAll();
    await r.manager.reloadKnown();
    await t.pump();
    expect(r.manager.knownEntries, isEmpty);
    expect(r.manager.connectedIds, isEmpty);
    expect(sensor.connectedIds, isEmpty);
    expect(r.manager.selector.activeId, isNull);
    final connects = sensor.connects;
    await t.pump(const Duration(minutes: 2));
    expect(sensor.connects, connects);
  });

  testWidgets('Verbinden scheitert, danach Bluetooth aus: Versuch wartet '
      'auf das Einschalten statt „fehlgeschlagen“ (FR-0226)', (t) async {
    final bt = FakeBluetoothSwitch();
    final sensor = _ScriptedSensor();
    final fail = StreamController<HeartRateEvent>();
    sensor.plans['g1'] = [() => fail.stream];
    final r = _Rig(sensor: sensor, bluetooth: bt);
    await r.open();
    await r.connect(t, 'g1');
    expect(r.manager.knownEntries.single.state, SensorLinkState.connecting);
    // Der Adapter meldet den Fehler, bevor der Wechsel ankommt.
    bt.setQuietly(false);
    fail.addError(StateError('bluetooth off'));
    await t.pump();
    expect(r.manager.problem, isNull);
    expect(r.manager.connectionStatus, SensorConnectionStatus.bluetoothOff);
    expect(r.manager.knownEntries.single.state, SensorLinkState.idle);
    expect(r.manager.knownEntries.single.heldForBluetooth, isTrue);
    // Einschalten: derselbe Versuch läuft von selbst.
    bt.on = true;
    await t.pump();
    expect(sensor.connects, 2);
    expect(r.manager.connectedIds, {'g1'});
    expect(r.manager.connectionStatus, SensorConnectionStatus.connected);
    r.manager.dispose();
  });

  testWidgets('Scheitern am Adapter bei eingeschaltetem Bluetooth bleibt '
      '„fehlgeschlagen“, nicht „nicht gefunden“ (FR-0226)', (t) async {
    final bt = FakeBluetoothSwitch();
    final sensor = _ScriptedSensor();
    sensor.plans['g1'] = [_failing];
    final r = _Rig(sensor: sensor, bluetooth: bt);
    await r.open();
    await r.connect(t, 'g1');
    await t.pump();
    expect(r.manager.problem, SensorProblem.connectFailed);
    expect(r.manager.knownEntries.single.state, SensorLinkState.idle);
    expect(r.manager.connectionStatus, SensorConnectionStatus.none);
    await t.pump(const Duration(minutes: 1));
    expect(r.manager.connectionStatus, SensorConnectionStatus.none);
    expect(sensor.connects, 1);
  });

  testWidgets('bewusstes Trennen: Selector bekommt lost:false', (t) async {
    final r = _Rig();
    await r.open();
    await r.connect(t, 'g1');
    await r.connect(t, 'g2');
    r.manager.disconnect('g1');
    expect(
      r.manager.selector.switches.single.reason,
      SourceSwitchReason.disconnected,
    );
    expect(r.manager.selector.activeId, 'g2');
  });

  testWidgets('Rechte verweigert: Hinweis, kein Sensorzugriff', (t) async {
    final sensor = FakeHeartRateSensor();
    final manager = SensorManager(
      sensor: sensor,
      clock: FakeClock(DateTime.utc(2026)),
      requestPermissions: () async => throw StateError('denied'),
    );
    await manager.startScan();
    expect(manager.problem, SensorProblem.permissionDenied);
    expect(manager.scanning, isFalse);
    await manager.connect('g1');
    expect(manager.problem, SensorProblem.permissionDenied);
    expect(sensor.connectedIds, isEmpty);
  });

  testWidgets('Rechte verweigert, dann erteilt: zweites connect verbindet', (
    t,
  ) async {
    var grant = false;
    final r = _Rig(
      requestPermissions: () async {
        if (!grant) throw StateError('denied');
      },
    );
    await r.open();
    await r.connect(t, 'g1');
    expect(r.manager.problem, SensorProblem.permissionDenied);
    expect(r.manager.knownEntries, isEmpty);
    expect(r.sensor.connectedIds, isEmpty);

    grant = true;
    await r.connect(t, 'g1');
    expect(r.manager.problem, isNull);
    expect(r.sensor.connectedIds, {'g1'});
  });
  testWidgets('zwei Geräte warten auf Rechte und Speicher: beide verbinden', (
    t,
  ) async {
    final permit = Completer<void>();
    final store = Completer<void>();
    final r = _Rig(requestPermissions: () => permit.future);
    await r.open();
    await r.manager.attachStore(_GatedStore(r.store, 'g2', store.future));
    final a = r.manager.connect('g1');
    final b = r.manager.connect('g2');
    permit.complete();
    // g1 ist gespeichert und lädt neu, g2 steht noch nicht im Speicher.
    await a;
    expect(r.manager.knownEntries.map((e) => e.id), ['g1']);
    store.complete();
    await b;
    await t.pump();
    expect(r.sensor.connectedIds, {'g1', 'g2'});
    expect(r.manager.knownEntries.map((e) => e.id), ['g1', 'g2']);
  });

  testWidgets('späte Bluetooth-Antwort nach einem Scheitern überschreibt '
      'keinen neuen Versuch', (t) async {
    final bt = FakeBluetoothSwitch();
    final sensor = _ScriptedSensor();
    sensor.plans['g1'] = [_failing];
    final r = _Rig(sensor: sensor, bluetooth: bt);
    await r.open();
    await r.connect(t, 'g1');
    // Das Nachlesen nach dem Scheitern antwortet nicht sofort.
    bt.readHangs = true;
    await t.pump();
    expect(r.manager.problem, SensorProblem.connectFailed);
    // Neuer Versuch: Bluetooth wird wieder normal gelesen.
    bt.readHangs = false;
    await r.connect(t, 'g1');
    expect(r.manager.problem, isNull);
    await t.pump(const Duration(seconds: 3));
    expect(r.manager.problem, isNull);
    expect(r.sensor.connectedIds, {'g1'});
    expect(r.manager.connectionStatus, SensorConnectionStatus.connected);
    r.manager.dispose();
  });

  testWidgets('Bluetooth aus: Fehler der Suche wird Hinweis', (t) async {
    final r = _Rig(sensor: _FailingScan());
    await r.manager.startScan();
    await t.pump();
    expect(r.manager.problem, SensorProblem.bluetoothUnavailable);
    expect(r.manager.scanning, isFalse);
  });

  testWidgets('Suche listet kompatible Geräte', (t) async {
    final r = _Rig();
    await r.open();
    await r.manager.startScan();
    expect(r.permissionRequests, 1);
    r.sensor.discover(const HeartRateDevice(id: 'x', name: 'Gurt X'));
    await t.pump();
    expect(r.manager.foundEntries.single.name, 'Gurt X');
    expect(r.manager.knownEntries, isEmpty);
    r.manager.stopScan();
  });

  group('connectKnown: Rechte nur lesen, still, ohne Wiederanlegen', () {
    Future<_Rig> knownRig(
      WidgetTester t, {
      Future<bool> Function()? granted,
      FakeHeartRateSensor? sensor,
    }) async {
      final storage = FakeStorage();
      final a = _Rig(storage: storage);
      await a.open();
      await a.connect(t, 'g1', name: 'Gurt 1');
      a.manager.dispose();
      final r = _Rig(
        storage: storage,
        sensor: sensor,
        bluetoothGranted: granted,
      );
      await r.open();
      return r;
    }

    testWidgets('ohne Lesefunktion (null) bei vorhandener Rechteabfrage: '
        'kein Verbinden, keine Abfrage', (t) async {
      final r = await knownRig(t);
      await r.manager.connectKnown();
      await t.pump();
      expect(r.sensor.connectedIds, isEmpty);
      expect(r.permissionRequests, 0);
      expect(r.manager.problem, isNull);
    });

    testWidgets('Lesefunktion wirft: kein Verbinden, keine Abfrage', (t) async {
      final r = await knownRig(t, granted: () async => throw StateError('x'));
      await r.manager.connectKnown();
      await t.pump();
      expect(r.sensor.connectedIds, isEmpty);
      expect(r.permissionRequests, 0);
      expect(r.manager.problem, isNull);
    });

    testWidgets('Lesefunktion meldet nicht erteilt: nichts', (t) async {
      final r = await knownRig(t, granted: () async => false);
      await r.manager.connectKnown();
      await t.pump();
      expect(r.sensor.connectedIds, isEmpty);
      expect(r.permissionRequests, 0);
    });

    testWidgets('erteilt: verbindet, ohne Rechteabfrage', (t) async {
      final r = await knownRig(t, granted: () async => true);
      await r.manager.connectKnown();
      await t.pump();
      expect(r.sensor.connectedIds, {'g1'});
      expect(r.permissionRequests, 0);
    });

    testWidgets('gescheiterter Erstversuch setzt keinen Hinweis, '
        'manuelles Verbinden schon', (t) async {
      final sensor = _ScriptedSensor();
      sensor.plans['g1'] = [_failing, _failing];
      final r = await knownRig(t, granted: () async => true, sensor: sensor);
      await r.manager.connectKnown();
      await t.pump();
      expect(sensor.connects, 1);
      expect(r.manager.knownEntries.single.state, SensorLinkState.idle);
      expect(r.manager.problem, isNull);

      await r.connect(t, 'g1');
      await t.pump();
      expect(r.manager.problem, SensorProblem.connectFailed);
    });

    testWidgets('währenddessen vergessenes Gerät wird nicht wieder angelegt', (
      t,
    ) async {
      final storage = FakeStorage();
      final a = _Rig(storage: storage);
      await a.open();
      await a.connect(t, 'g1', name: 'Gurt 1');
      await a.connect(t, 'g2', name: 'Gurt 2');
      a.manager.dispose();

      final r = _Rig(storage: storage, bluetoothGranted: () async => true);
      await r.open();
      final gate = Completer<void>();
      final store = _ForgetfulStore(r.store, 'g1', gate.future);
      await r.manager.attachStore(store);
      expect(r.manager.knownEntries.map((e) => e.id), ['g1', 'g2']);

      final done = r.manager.connectKnown();
      await t.pump();
      // g1 wartet im Speicher; jetzt wird g2 gelöscht.
      store.hidden.add('g2');
      gate.complete();
      await done;
      await t.pump();
      expect(store.upserts, ['g1'], reason: 'g2 nicht wieder angelegt');
      expect(r.sensor.connectedIds, {'g1'});
    });
  });

  group('connectKnown: bevorzugtes Gerät zuerst', () {
    /// g1, g2 bekannt; [preferred] bevorzugt (oder keins).
    Future<_Rig> rig(
      WidgetTester t,
      _ManualSensor sensor, {
      String? preferred = 'g2',
      List<String> extra = const [],
    }) async {
      final storage = FakeStorage();
      final a = _Rig(storage: storage);
      await a.open();
      await a.connect(t, 'g1', name: 'Gurt 1');
      await a.connect(t, 'g2', name: 'Gurt 2');
      for (final id in extra) {
        await a.connect(t, id, name: 'Gurt $id');
      }
      await a.manager.setPreferred(preferred);
      a.manager.dispose();
      final r = _Rig(
        storage: storage,
        sensor: sensor,
        bluetoothGranted: () async => true,
      );
      await r.open();
      return r;
    }

    testWidgets('bevorzugtes verbindet: Quelle, andere danach ohne Wechsel', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      final run = r.manager.beginRun();
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g2'], reason: 'nur das bevorzugte, g1 wartet');
      s.up('g2');
      await t.pump();
      expect(s.order, ['g2', 'g1']);
      s.up('g1');
      await t.pump();
      expect(r.manager.connectedIds, {'g1', 'g2'});
      expect(run.activeId, 'g2');
      expect(run.switches, isEmpty);
      run.close();
      r.manager.dispose();
    });

    testWidgets('bevorzugtes scheitert: andere werden verbunden, eins Quelle', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g2']);
      s.fail('g2');
      await t.pump();
      expect(s.order, ['g2', 'g1']);
      s.up('g1');
      await t.pump();
      expect(r.manager.selector.activeId, 'g1');
      expect(r.manager.problem, isNull, reason: 'Auto-Versuch bleibt still');
      r.manager.dispose();
    });

    testWidgets('Laufstart während des Wartens: keine Quelle bis Ergebnis, '
        'kein Wechsel im Lauf', (t) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      unawaited(r.manager.connectKnown());
      await t.pump();
      final run = r.manager.beginRun();
      await t.pump();
      expect(run.activeId, isNull);
      expect(run.status, RunSensorStatus.none);
      expect(s.hasListener('g1'), isFalse);
      s.up('g2');
      await t.pump();
      expect(run.activeId, 'g2');
      s.up('g1');
      await t.pump();
      expect(run.activeId, 'g2');
      expect(run.switches, isEmpty);
      run.close();
      r.manager.dispose();
    });

    testWidgets('Laufstart während des Wartens, bevorzugtes scheitert: '
        'dann wird ein anderes die Quelle', (t) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      unawaited(r.manager.connectKnown());
      await t.pump();
      final run = r.manager.beginRun();
      s.fail('g2');
      await t.pump();
      expect(run.activeId, isNull);
      s.up('g1');
      await t.pump();
      expect(run.activeId, 'g1');
      run.close();
      r.manager.dispose();
    });

    testWidgets('ohne bevorzugtes Gerät: alle wie bisher, ohne Warten', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s, preferred: null);
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g1', 'g2']);
      r.manager.dispose();
    });

    testWidgets('manuelle Quellenwahl beendet das Warten, übrige folgen', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s, extra: ['g3', 'g4']);
      // g1 und g3 waren schon von Hand verbunden (g1 ist Quelle).
      await r.manager.connect('g1', name: 'Gurt 1');
      s.up('g1');
      await r.manager.connect('g3', name: 'Gurt 3');
      s.up('g3');
      await t.pump();
      s.order.clear();
      final run = r.manager.beginRun();
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g2'], reason: 'bevorzugtes zuerst, g4 wartet');
      expect(run.select('g3'), isTrue);
      await t.pump();
      expect(s.order, ['g2', 'g4']);
      expect(run.activeId, 'g3');
      run.close();
      r.manager.dispose();
    });

    testWidgets('Ende während des Wartens: keine Lecks', (t) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      final run = r.manager.beginRun();
      var finished = false;
      unawaited(r.manager.connectKnown().whenComplete(() => finished = true));
      await t.pump();
      expect(s.order, ['g2']);
      expect(finished, isFalse);
      run.close();
      expect(r.manager.openRuns, 0);
      r.manager.dispose();
      await t.pump();
      expect(finished, isTrue, reason: 'dispose gibt das Warten frei');
      expect(s.order, ['g2'], reason: 'nach dispose nichts mehr gestartet');
      expect(t.takeException(), isNull);
    });

    testWidgets('bewusst getrenntes bevorzugtes beendet das Warten', (t) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g2']);
      r.manager.disconnect('g2');
      await t.pump();
      expect(s.order, ['g2', 'g1']);
      r.manager.dispose();
    });

    testWidgets('Strom des bevorzugten endet ohne Verbindung: Warten endet', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g2']);
      s.end('g2');
      await t.pump();
      expect(s.order, ['g2', 'g1']);
      r.manager.dispose();
    });

    testWidgets(
      'bevorzugtes verbindet schon (von Hand): übrige warten darauf',
      (t) async {
        final s = _ManualSensor();
        final r = await rig(t, s);
        await r.manager.connect('g2', name: 'Gurt 2');
        await t.pump();
        expect(s.order, ['g2']);
        unawaited(r.manager.connectKnown());
        await t.pump();
        expect(s.order, ['g2'], reason: 'g1 wartet auf den laufenden Versuch');
        s.up('g2');
        await t.pump();
        expect(s.order, ['g2', 'g1']);
        r.manager.dispose();
      },
    );

    testWidgets('bevorzugtes im Neuverbinden nach Abbruch: übrige sofort', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      await r.manager.connect('g2', name: 'Gurt 2');
      s.up('g2');
      await t.pump();
      s.lose('g2');
      await t.pump();
      expect(r.manager.isRecovering, isTrue);
      final done = r.manager.connectKnown();
      await t.pump();
      expect(s.order, ['g2', 'g1'], reason: 'kein Warten auf den Zyklus');
      await done;
      r.manager.dispose();
    });

    testWidgets('werfendes bevorzugtes Gerät stoppt die übrigen nicht', (
      t,
    ) async {
      final s = _ManualSensor();
      final r = await rig(t, s);
      await r.manager.attachStore(_ThrowingStore(r.store, 'g2'));
      unawaited(r.manager.connectKnown());
      await t.pump();
      expect(s.order, ['g1'], reason: 'g2 scheitert vor dem Verbinden');
      expect(t.takeException(), isNull);
      r.manager.dispose();
    });
  });
}
