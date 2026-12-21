import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';

/// Pulssensor für den Lauf (FR-0227): „Automatisch“ per kurzer Suche,
/// Reihenfolge, Wartezeit PAR-256, Frist PAR-250, feste Wahl und ihre
/// Speicherung. Alle Zeiten laufen über die gestellte Zeit der Tests.

/// Sensor mit von Hand gesteuerter Suche: [see] meldet ein Gerät, [failScan]
/// und [endScan] beenden sie. Geräte in [unreachable] schweigen beim
/// Verbinden (weder Ereignis noch Fehler noch Ende), [failing] scheitern.
class _Sensor extends FakeHeartRateSensor {
  final connects = <String>[];
  final unreachable = <String>{};
  final failing = <String>{};
  int scans = 0;
  StreamController<HeartRateDevice>? _scan;

  @override
  Stream<HeartRateDevice> scan() {
    scans++;
    return (_scan = StreamController<HeartRateDevice>()).stream;
  }

  /// Die Suche läuft (jemand hört zu).
  bool get scanOpen => _scan?.hasListener ?? false;

  void see(String id) => _scan!.add(HeartRateDevice(id: id, name: 'Gurt $id'));
  void failScan() => _scan!.addError(StateError('Suche gescheitert'));
  void endScan() => unawaited(_scan!.close());

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    connects.add(deviceId);
    if (failing.contains(deviceId)) {
      return Stream.error(StateError('gescheitert'));
    }
    if (unreachable.contains(deviceId)) {
      return (_waiting[deviceId] = StreamController<HeartRateEvent>()).stream;
    }
    return super.connect(deviceId);
  }

  final _waiting = <String, StreamController<HeartRateEvent>>{};

  /// Ein wartender Versuch verbindet jetzt.
  void reach(String id) {
    unreachable.remove(id);
    _waiting.remove(id)!.add(HeartRateConnected(id));
  }
}

/// Einstellungsspeicher, dessen Schreiben scheitert.
class _BrokenSettings implements SettingsStore {
  @override
  Future<String?> get(String key) async => null;

  @override
  Future<Map<String, String>> all() async => const {};

  @override
  Future<void> set(String key, String value, {required DateTime at}) =>
      Future.error(StateError('Speicherfehler'));
}

/// Gerätespeicher, der Geräte aus [hidden] nicht mehr listet (gelöscht).
class _HidingStore implements KnownDeviceStore {
  _HidingStore(this.inner);
  final KnownDeviceStore inner;
  final hidden = <String>{};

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
  }) => inner.upsert(deviceId, displayName: displayName, at: at);

  @override
  Future<void> setPreferred(String? deviceId) => inner.setPreferred(deviceId);

  @override
  Future<void> markUsed(String deviceId, {required DateTime at}) =>
      inner.markUsed(deviceId, at: at);
}

class _Rig {
  _Rig({
    FakeStorage? storage,
    this.bluetooth,
    _Sensor? sensor,
    this.granted = true,
  }) : storage = storage ?? FakeStorage(),
       sensor = sensor ?? _Sensor() {
    manager = SensorManager(
      sensor: this.sensor,
      clock: clock,
      bluetooth: bluetooth,
      bluetoothGranted: () async => granted,
      requestPermissions: () async => permissionRequests++,
    );
    manager.addListener(() => seen.add(manager.connectionStatus));
  }

  final _Sensor sensor;
  final bool granted;
  final FakeStorage storage;
  final FakeBluetoothSwitch? bluetooth;
  final clock = FakeClock(DateTime.utc(2026, 6, 1));
  int permissionRequests = 0;
  late final StorageSession session;
  late final SensorManager manager;
  final seen = <SensorConnectionStatus>[];

  /// Legt [known] in dieser Reihenfolge an (je eine Minute später), setzt
  /// [preferred] und vermerkt [lastUsed] in dieser Reihenfolge als genutzt
  /// (das letzte zuletzt). Bindet Speicher und Einstellungen an.
  Future<void> open({
    List<String> known = const [],
    String? preferred,
    List<String> lastUsed = const [],
    SettingsStore? settings,
  }) async {
    session = await storage.open(Uint8List(32));
    for (final id in known) {
      await session.devices.upsert(
        id,
        displayName: 'Gurt $id',
        at: clock.now(),
      );
      clock.advance(const Duration(minutes: 1));
    }
    if (preferred != null) await session.devices.setPreferred(preferred);
    for (final id in lastUsed) {
      await session.devices.markUsed(id, at: clock.now());
      clock.advance(const Duration(minutes: 1));
    }
    await manager.attachStore(
      session.devices,
      settings: settings ?? session.settings,
    );
  }

  SensorLinkState state(String id) =>
      manager.knownEntries.firstWhere((e) => e.id == id).state;

  SensorConnectionStatus get status => manager.connectionStatus;

  void expectNotified(SensorConnectionStatus s) {
    expect(status, s);
    expect(seen.last, s, reason: 'Wechsel ohne notifyListeners');
  }

  Future<String?> stored() => session.settings.get(SettingKeys.runSensorDevice);
}

/// Lässt [f] in der gestellten Zeit ohne Vorlauf der Uhr enden; endet er
/// nicht, scheitert der Test an einer Prüfung, statt zu hängen.
Future<void> _settled(WidgetTester t, Future<void> f) async {
  var finished = false;
  unawaited(f.whenComplete(() => finished = true));
  for (var i = 0; i < 10 && !finished; i++) {
    await t.pump();
  }
  expect(finished, isTrue, reason: 'endet ohne Wartezeit');
}

const _justBefore = Duration(milliseconds: 29900);
const _rest = Duration(milliseconds: 100);

void main() {
  test('Wartezeit PAR-256: 3 s; Frist der Suche PAR-250: 30 s', () {
    expect(runSensorSearchWait, const Duration(seconds: 3));
    expect(runSensorSearchDeadline, heartRateConnectDeadline);
    expect(_justBefore + _rest, runSensorSearchDeadline);
  });

  group('„Automatisch“: Reihenfolge und Wartezeit', () {
    testWidgets('keins bevorzugt, B zuletzt genutzt, beide erreichbar: nur B '
        'verbunden, A bleibt idle', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['a', 'b']);
      final done = r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.scans, 1);
      r.sensor.see('a');
      r.sensor.see('b');
      await _settled(t, done);
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, ['b']);
      expect(r.state('b'), SensorLinkState.connected);
      expect(r.state('a'), SensorLinkState.idle);
      expect(r.sensor.scanOpen, isFalse);
      r.manager.dispose();
    });

    testWidgets('A bevorzugt, B zuletzt genutzt: B zuerst gefunden, A 2 s '
        'später → nur A', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a', lastUsed: ['b']);
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('b');
      await t.pump(const Duration(seconds: 2));
      expect(r.sensor.connects, isEmpty);
      r.sensor.see('a');
      await t.pump();
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, ['a']);
      expect(r.state('a'), SensorLinkState.connected);
      expect(r.state('b'), SensorLinkState.idle);
      r.manager.dispose();
    });

    for (final (after, winner) in [
      (const Duration(milliseconds: 2900), 'a'),
      (const Duration(milliseconds: 3100), 'b'),
    ]) {
      testWidgets('A erst ${after.inMilliseconds} ms nach B gefunden → '
          '$winner verbunden (PAR-256)', (t) async {
        final r = _Rig();
        await r.open(known: ['a', 'b'], preferred: 'a');
        unawaited(r.manager.connectForRun());
        await t.pump();
        r.sensor.see('b');
        await t.pump(after);
        if (r.sensor.scanOpen) r.sensor.see('a');
        await t.pump();
        await t.pump(const Duration(minutes: 1));
        expect(r.sensor.connects, [winner]);
        r.manager.dispose();
      });
    }

    testWidgets('nur das spätere B erreichbar: verbunden nach genau PAR-256, '
        'nicht früher', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('b');
      await t.pump(const Duration(milliseconds: 2999));
      expect(r.sensor.connects, isEmpty);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(const Duration(milliseconds: 1));
      await t.pump();
      expect(r.sensor.connects, ['b']);
      expect(r.sensor.scanOpen, isFalse);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('erstes Gerät der Reihenfolge gefunden: Verbindung ohne '
        'Wartezeit, kein Timer PAR-256', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['b', 'a']);
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('a');
      await t.pump();
      expect(r.sensor.connects, ['a']);
      expect(r.sensor.scanOpen, isFalse);
      // Ein offener Timer ließe den Test am Ende scheitern.
      r.manager.dispose();
    });

    testWidgets('Reihenfolge: bevorzugt, dann lastUsedAt (jüngste zuerst), '
        'dann ohne lastUsedAt nach addedAt (neueste zuerst)', (t) async {
      final r = _Rig();
      await r.open(
        known: ['p', 'old', 'new', 'u1', 'u2'],
        preferred: 'p',
        lastUsed: ['u1', 'u2'],
      );
      expect(r.manager.runOrder.map((k) => k.deviceId), [
        'p',
        'u2',
        'u1',
        'new',
        'old',
      ]);
      // Wirkung: Ohne bevorzugtes Gerät in der Nähe gewinnt das neueste
      // ungenutzte nicht gegen ein genutztes.
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('new');
      r.sensor.see('u1');
      await t.pump(runSensorSearchWait);
      await t.pump();
      expect(r.sensor.connects, ['u1']);
      r.manager.dispose();
    });

    testWidgets('fremde Geräte werden ignoriert: 29,9 s „verbindet“, 30 s '
        '„nicht gefunden“, kein Versuch', (t) async {
      final r = _Rig();
      await r.open(known: ['a']);
      final done = r.manager.connectForRun();
      await t.pump();
      r.sensor.see('fremd');
      await t.pump(_justBefore);
      r.expectNotified(SensorConnectionStatus.connecting);
      expect(r.sensor.scanOpen, isTrue);
      expect(r.sensor.connects, isEmpty);
      await t.pump(_rest);
      await _settled(t, done);
      r.expectNotified(SensorConnectionStatus.notFound);
      expect(r.sensor.scanOpen, isFalse);
      expect(r.sensor.connects, isEmpty);
      expect(r.manager.problem, isNull);
      expect(r.manager.foundEntries, isEmpty, reason: 'Verwaltung unberührt');
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, isEmpty);
      r.manager.dispose();
    });

    testWidgets('Fund kurz vor der Frist: das gefundene wird verbunden', (
      t,
    ) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      unawaited(r.manager.connectForRun());
      await t.pump(const Duration(seconds: 29));
      r.sensor.see('b');
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(r.sensor.connects, ['b']);
      r.manager.dispose();
    });

    testWidgets('genau ein Versuch: das gefundene scheitert, kein zweites '
        'Gerät, kein Hinweis', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      r.sensor.failing.add('a');
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('b');
      r.sensor.see('a');
      await t.pump();
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, ['a']);
      expect(r.manager.problem, isNull);
      expect(r.state('b'), SensorLinkState.idle);
      r.manager.dispose();
    });

    testWidgets('gefundenes Gerät nicht erreichbar: nach PAR-250 „nicht '
        'gefunden“, kein zweites Gerät', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      r.sensor.unreachable.add('a');
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('a');
      await t.pump(_justBefore);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_rest);
      r.expectNotified(SensorConnectionStatus.notFound);
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, ['a']);
      r.manager.dispose();
    });
  });

  group('„Automatisch“: Suche nicht möglich', () {
    for (final (label, stop) in [
      ('mit Fehler', (_Sensor s) => s.failScan()),
      ('ohne Fund zu Ende', (_Sensor s) => s.endScan()),
    ]) {
      testWidgets('Suche endet $label bei Bluetooth an: direkter Versuch zum '
          'ersten Gerät, Frist PAR-250, kein Hinweis', (t) async {
        final r = _Rig(bluetooth: FakeBluetoothSwitch());
        await r.open(known: ['a', 'b'], lastUsed: ['a']);
        r.sensor.unreachable.add('a');
        final done = r.manager.connectForRun();
        await t.pump();
        r.sensor.see('fremd');
        stop(r.sensor);
        await _settled(t, done);
        await t.pump();
        expect(r.sensor.connects, ['a']);
        expect(r.manager.problem, isNull);
        await t.pump(_justBefore);
        r.expectNotified(SensorConnectionStatus.connecting);
        await t.pump(_rest);
        r.expectNotified(SensorConnectionStatus.notFound);
        expect(r.manager.problem, isNull);
        expect(r.sensor.connects, ['a']);
        r.manager.dispose();
      });
    }

    testWidgets('Suche endet mit Fund eines späteren Geräts: dieses wird '
        'sofort verbunden', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      unawaited(r.manager.connectForRun());
      await t.pump();
      r.sensor.see('b');
      r.sensor.endScan();
      await t.pump();
      await t.pump();
      expect(r.sensor.connects, ['b']);
      r.manager.dispose();
    });

    testWidgets('Sensor wirft beim Start der Suche: direkter Versuch', (
      t,
    ) async {
      final sensor = _ThrowingScan();
      final r = _Rig(sensor: sensor);
      await r.open(known: ['a']);
      await r.manager.connectForRun();
      await t.pump();
      expect(sensor.connects, ['a']);
      expect(t.takeException(), isNull);
      r.manager.dispose();
    });
  });

  group('„Automatisch“: vorhandene Verbindung und Vorrang von Hand', () {
    testWidgets('gespeichertes Gerät schon verbunden: keine Suche, nichts', (
      t,
    ) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      await r.manager.connect('b');
      await t.pump();
      r.sensor.connects.clear();
      await r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.scans, 0);
      expect(r.sensor.connects, isEmpty);
      expect(r.manager.connectedIds, {'b'});
      r.manager.dispose();
    });

    testWidgets('Gerät verbindet gerade von Hand: Versuch abwarten; verbunden '
        '→ keine Suche', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      r.sensor.unreachable.add('b');
      await r.manager.connect('b');
      await t.pump();
      var finished = false;
      unawaited(r.manager.connectForRun().whenComplete(() => finished = true));
      await t.pump(const Duration(seconds: 5));
      expect(r.sensor.scans, 0);
      expect(finished, isFalse);
      r.sensor.reach('b');
      await t.pump();
      expect(finished, isTrue);
      expect(r.sensor.scans, 0);
      expect(r.sensor.connects, ['b']);
      r.manager.dispose();
    });

    testWidgets('Gerät verbindet gerade von Hand: Versuch endet ohne '
        'Verbindung → Suche startet', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], preferred: 'a');
      r.sensor.unreachable.add('b');
      await r.manager.connect('b');
      await t.pump();
      unawaited(r.manager.connectForRun());
      await t.pump(const Duration(seconds: 30));
      await t.pump();
      expect(r.sensor.scans, 1);
      r.sensor.see('a');
      await t.pump();
      expect(r.sensor.connects, ['b', 'a']);
      r.manager.dispose();
    });

    testWidgets('Suche der Sensorverwaltung läuft: keine zweite Suche', (
      t,
    ) async {
      final r = _Rig();
      await r.open(known: ['a']);
      await r.manager.startScan();
      await t.pump();
      expect(r.sensor.scans, 1);
      await r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.scans, 1);
      expect(r.manager.scanning, isTrue);
      r.manager.stopScan();
      r.manager.dispose();
    });

    for (final (label, act) in [
      ('startScan der Sensorverwaltung', (_Rig r) => r.manager.startScan()),
      ('connect von Hand', (_Rig r) => r.manager.connect('x')),
      (
        'releaseAutoConnect(runFlow)',
        (_Rig r) async =>
            r.manager.releaseAutoConnect(AutoConnectSource.runFlow),
      ),
    ]) {
      testWidgets('$label beendet die Suche still', (t) async {
        final r = _Rig();
        await r.open(known: ['a', 'b'], preferred: 'a');
        final done = r.manager.connectForRun();
        await t.pump();
        r.sensor.see('b');
        await t.pump(const Duration(seconds: 1));
        final before = r.sensor._scan!;
        await act(r);
        await t.pump();
        await _settled(t, done);
        expect(before.hasListener, isFalse, reason: 'Suche beendet');
        await t.pump(const Duration(minutes: 1));
        expect(r.sensor.connects, isNot(contains('b')));
        expect(r.status, isNot(SensorConnectionStatus.notFound));
        expect(r.seen, isNot(contains(SensorConnectionStatus.notFound)));
        r.manager.dispose();
      });
    }

    testWidgets('nach startScan listet die Suche der Sensorverwaltung die '
        'Geräte wie bisher', (t) async {
      final r = _Rig();
      await r.open(known: ['a']);
      unawaited(r.manager.connectForRun());
      await t.pump();
      await r.manager.startScan();
      await t.pump();
      expect(r.sensor.scans, 2);
      expect(r.manager.scanning, isTrue);
      r.sensor.see('neu');
      await t.pump();
      expect(r.manager.foundEntries.map((e) => e.id), ['neu']);
      r.manager.stopScan();
      r.manager.dispose();
    });

    testWidgets('dispose während der Suche: keine Lecks', (t) async {
      final r = _Rig();
      await r.open(known: ['a']);
      var finished = false;
      unawaited(r.manager.connectForRun().whenComplete(() => finished = true));
      await t.pump();
      r.manager.dispose();
      await t.pump();
      expect(finished, isTrue);
      expect(r.sensor.scanOpen, isFalse);
      expect(t.takeException(), isNull);
    });
  });

  group('feste Wahl', () {
    testWidgets('A gewählt, A und B erreichbar: nur A, ohne Suche; ein vorher '
        'verbundenes B wird getrennt', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b']);
      await r.manager.connect('b');
      await t.pump();
      expect(r.manager.connectedIds, {'b'});
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(r.sensor.scans, 0);
      expect(r.manager.connectedIds, {'a'});
      expect(r.state('b'), SensorLinkState.idle);
      // Erneut versuchen bzw. erneutes Öffnen: nichts weiter.
      await r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.connects, ['b', 'a']);
      expect(r.sensor.scans, 0);
      r.manager.dispose();
    });

    testWidgets(
      'A gewählt, beim Öffnen: nur A, keine Suche, B nicht versucht',
      (t) async {
        final storage = FakeStorage();
        final first = _Rig(storage: storage);
        await first.open(known: ['a', 'b'], lastUsed: ['b']);
        await first.session.settings.set(
          SettingKeys.runSensorDevice,
          'a',
          at: first.clock.now(),
        );
        first.manager.dispose();
        final r = _Rig(storage: storage);
        await r.open();
        expect(r.manager.runDevice, 'a');
        await r.manager.connectForRun();
        await t.pump();
        expect(r.sensor.scans, 0);
        expect(r.sensor.connects, ['a']);
        r.manager.dispose();
      },
    );

    testWidgets('A gewählt, A nicht erreichbar, B erreichbar: nach PAR-250 '
        '„nicht gefunden“, B nicht versucht', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['b']);
      r.sensor.unreachable.add('a');
      await r.manager.chooseRunDevice('a');
      await t.pump(_justBefore);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_rest);
      r.expectNotified(SensorConnectionStatus.notFound);
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, ['a']);
      expect(r.sensor.scans, 0);
      expect(r.manager.problem, isNull);
      r.manager.dispose();
    });

    testWidgets('A gewählt, Bluetooth aus: zurückgehalten, nach dem '
        'Einschalten nur A', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['a', 'b'], lastUsed: ['b']);
      await r.manager.chooseRunDevice('a');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      expect(r.sensor.connects, isEmpty);
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.connects, ['a']);
      expect(r.sensor.scans, 0);
      r.manager.dispose();
    });
  });

  group('chooseRunDevice', () {
    testWidgets('A während „Automatisch“ sucht: Suche endet ohne „nicht '
        'gefunden“, nur A verbindet', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['a', 'b']);
      unawaited(r.manager.connectForRun());
      await t.pump(const Duration(seconds: 2));
      expect(r.sensor.scanOpen, isTrue);
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(r.sensor.scanOpen, isFalse);
      expect(r.sensor.connects, ['a']);
      expect(r.manager.connectedIds, {'a'});
      await t.pump(const Duration(minutes: 1));
      expect(r.seen, isNot(contains(SensorConnectionStatus.notFound)));
      expect(r.sensor.connects, ['a']);
      expect(await r.stored(), 'a');
      r.manager.dispose();
    });

    testWidgets(
      'A während „Automatisch“ B verbindet: B getrennt, A verbindet',
      (t) async {
        final r = _Rig();
        await r.open(known: ['a', 'b'], lastUsed: ['a', 'b']);
        r.sensor.unreachable.add('b');
        unawaited(r.manager.connectForRun());
        await t.pump();
        r.sensor.see('b');
        await t.pump();
        expect(r.state('b'), SensorLinkState.connecting);
        await r.manager.chooseRunDevice('a');
        await t.pump();
        expect(r.state('b'), SensorLinkState.idle);
        expect(r.manager.connectedIds, {'a'});
        r.manager.dispose();
      },
    );

    testWidgets('null bei verbundenem A: A bleibt, keine Suche', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['b']);
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(r.manager.connectedIds, {'a'});
      await r.manager.chooseRunDevice(null);
      await t.pump();
      expect(r.manager.runDevice, isNull);
      expect(r.manager.connectedIds, {'a'});
      expect(r.sensor.scans, 0);
      expect(await r.stored(), isEmpty);
      r.manager.dispose();
    });

    testWidgets('null ohne verbundenes Gerät: „Automatisch“ startet', (
      t,
    ) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], lastUsed: ['b']);
      r.sensor.unreachable.add('a');
      await r.manager.chooseRunDevice('a');
      await t.pump(const Duration(seconds: 5));
      unawaited(r.manager.chooseRunDevice(null));
      await t.pump();
      expect(
        r.state('a'),
        SensorLinkState.connecting,
        reason: 'Versuch läuft weiter, Suche wartet',
      );
      await t.pump(const Duration(seconds: 25));
      await t.pump();
      expect(r.sensor.scans, 1);
      r.sensor.see('b');
      await t.pump();
      expect(r.sensor.connects, ['a', 'b']);
      r.manager.dispose();
    });

    testWidgets('während einer offenen Aufzeichnung nur gespeichert: nichts '
        'getrennt, nichts verbunden', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b']);
      await r.manager.connect('b');
      await t.pump();
      final run = r.manager.beginRun();
      await r.manager.chooseRunDevice('a');
      await t.pump(const Duration(minutes: 1));
      expect(r.manager.runDevice, 'a');
      expect(await r.stored(), 'a');
      expect(r.manager.connectedIds, {'b'});
      expect(r.sensor.connects, ['b']);
      expect(r.sensor.scans, 0);
      expect(run.activeId, 'b');
      await r.manager.chooseRunDevice(null);
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.scans, 0);
      expect(r.manager.connectedIds, {'b'});
      run.close();
      r.manager.dispose();
    });

    testWidgets('ohne Berechtigung: nur gespeichert, keine Abfrage', (t) async {
      final r = _Rig(granted: false);
      await r.open(known: ['a']);
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(r.manager.runDevice, 'a');
      expect(r.sensor.connects, isEmpty);
      expect(r.permissionRequests, 0);
      r.manager.dispose();
    });
  });

  group('Speicherung der Wahl', () {
    testWidgets('überlebt einen neuen SensorManager mit denselben '
        'Einstellungen', (t) async {
      final storage = FakeStorage();
      final a = _Rig(storage: storage);
      await a.open(known: ['a', 'b']);
      expect(a.manager.runDevice, isNull);
      await a.manager.chooseRunDevice('b');
      a.manager.dispose();
      final b = _Rig(storage: storage);
      await b.open();
      expect(b.manager.runDevice, 'b');
      b.manager.dispose();
    });

    testWidgets('gewähltes Gerät gelöscht: runDevice null, Eintrag entfernt, '
        'danach „Automatisch“', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b']);
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(await r.stored(), 'a');
      final store = _HidingStore(r.session.devices)..hidden.add('a');
      await r.manager.attachStore(store, settings: r.session.settings);
      await t.pump();
      await t.pump();
      expect(r.manager.runDevice, isNull);
      expect(await r.stored(), isEmpty);
      // Wieder angelegt: die alte Wahl lebt nicht wieder auf.
      store.hidden.clear();
      await r.manager.reloadKnown();
      expect(r.manager.runDevice, isNull);
      final r2 = _Rig(storage: r.storage);
      await r2.open();
      expect(r2.manager.runDevice, isNull);
      unawaited(r.manager.connectForRun());
      await t.pump();
      expect(r.sensor.scans, 1, reason: '„Automatisch“ sucht');
      r.manager.dispose();
      r2.manager.dispose();
    });

    testWidgets('Fehler beim Schreiben bleibt still, die Wahl gilt bis zum '
        'Neustart', (t) async {
      final r = _Rig();
      await r.open(known: ['a', 'b'], settings: _BrokenSettings());
      await r.manager.chooseRunDevice('a');
      await t.pump();
      expect(t.takeException(), isNull);
      expect(r.manager.runDevice, 'a');
      expect(r.manager.connectedIds, {'a'});
      r.manager.dispose();
    });

    testWidgets('leerer Eintrag gilt als „Automatisch“', (t) async {
      final r = _Rig();
      await r.open(known: ['a']);
      await r.session.settings.set(
        SettingKeys.runSensorDevice,
        '',
        at: r.clock.now(),
      );
      final r2 = _Rig(storage: r.storage);
      await r2.open();
      expect(r2.manager.runDevice, isNull);
      r.manager.dispose();
      r2.manager.dispose();
    });

    testWidgets('Anbinden liest nur die Einstellung, fasst den Sensor nicht '
        'an (ADR-0006 Punkt 3)', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['a']);
      await r.session.settings.set(
        SettingKeys.runSensorDevice,
        'a',
        at: r.clock.now(),
      );
      final r2 = _Rig(storage: r.storage, bluetooth: bt);
      final reads = bt.reads;
      await r2.open();
      await t.pump();
      expect(r2.manager.runDevice, 'a');
      expect(bt.reads, reads);
      expect(r2.sensor.scans, 0);
      expect(r2.sensor.connects, isEmpty);
      expect(r2.permissionRequests, 0);
      r.manager.dispose();
      r2.manager.dispose();
    });
  });
}

/// Sensor, dessen Suche schon beim Aufruf wirft.
class _ThrowingScan extends _Sensor {
  @override
  Stream<HeartRateDevice> scan() => throw StateError('keine Suche');
}
