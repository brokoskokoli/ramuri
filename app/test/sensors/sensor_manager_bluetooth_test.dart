import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/sensors/run_heart_rate.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';

/// Bluetooth vor Suche und Versuch, Frist PAR-250, Neuverbinden mit und ohne
/// Aufzeichnung, Nachholen nach dem Einschalten (FR-0226, FR-0017). Alle
/// Zeiten laufen über die gestellte Zeit der Tests.

/// Sensor mit zählender Suche und Geräten, die nicht erreichbar sind: deren
/// Strom schweigt (weder Ereignis noch Fehler noch Ende) oder scheitert nach
/// [failAfter] wie ein Adapter mit eigenem Zeitlimit.
class _Sensor extends FakeHeartRateSensor {
  final connects = <String>[];
  final unreachable = <String>{};
  Duration? failAfter;
  int scans = 0;

  /// Geräte in der Nähe: Jede Suche meldet sie zu Beginn, außer denen in
  /// [unreachable].
  final nearby = <String>{};

  StreamController<HeartRateDevice>? _scan;

  @override
  Stream<HeartRateDevice> scan() {
    scans++;
    final c = _scan = StreamController<HeartRateDevice>();
    for (final id in nearby) {
      if (!unreachable.contains(id)) c.add(HeartRateDevice(id: id));
    }
    return c.stream;
  }

  /// Die laufende Suche scheitert am Adapter.
  void failScan() => _scan!.addError(StateError('Suche gescheitert'));

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    connects.add(deviceId);
    if (!unreachable.contains(deviceId)) return super.connect(deviceId);
    final c = StreamController<HeartRateEvent>();
    final after = failAfter;
    if (after != null) {
      Timer(after, () {
        if (!c.isClosed) c.addError(StateError('timeout'));
      });
    }
    return c.stream;
  }

  int count(String id) => connects.where((x) => x == id).length;
}

class _Rig {
  _Rig({
    FakeBluetoothSwitch? bluetooth,
    bool noBluetooth = false,
    this.granted = true,
    this.permit = true,
  }) : bt = noBluetooth ? null : (bluetooth ?? FakeBluetoothSwitch()) {
    manager = SensorManager(
      sensor: sensor,
      clock: clock,
      bluetooth: bt,
      bluetoothGranted: () async => granted,
      requestPermissions: () async {
        permissionRequests++;
        if (!permit) throw StateError('verweigert');
      },
    );
    manager.addListener(() {
      seen.add(manager.connectionStatus);
      for (final e in manager.knownEntries) {
        states.add((e.id, e.state));
      }
    });
  }

  final FakeBluetoothSwitch? bt;
  final sensor = _Sensor();
  final storage = FakeStorage();
  final clock = FakeClock(DateTime.utc(2026, 6, 1));
  bool granted;
  bool permit;
  int permissionRequests = 0;
  late final StorageSession session;
  late final SensorManager manager;

  /// Verbindungsstand bei jedem `notifyListeners`.
  final seen = <SensorConnectionStatus>[];

  /// Gerätezustände bei jedem `notifyListeners`.
  final states = <(String, SensorLinkState)>[];

  /// Legt [known] im Speicher an ([preferred] bevorzugt, [lastUsed] zuletzt
  /// genutzt) und bindet ihn an.
  Future<void> open({
    List<String> known = const [],
    String? preferred,
    String? lastUsed,
  }) async {
    session = await storage.open(Uint8List(32));
    sensor.nearby.addAll(known);
    for (final id in known) {
      await session.devices.upsert(
        id,
        displayName: 'Gurt $id',
        at: clock.now(),
      );
      clock.advance(const Duration(minutes: 1));
    }
    if (preferred != null) await session.devices.setPreferred(preferred);
    if (lastUsed != null) {
      await session.devices.markUsed(lastUsed, at: clock.now());
    }
    await manager.attachStore(session.devices);
  }

  SensorLinkState state(String id) =>
      manager.knownEntries.firstWhere((e) => e.id == id).state;

  SensorConnectionStatus get status => manager.connectionStatus;

  /// Der zuletzt gemeldete Stand ist der aktuelle (Wechsel wurde gemeldet).
  void expectNotified(SensorConnectionStatus s) {
    expect(status, s);
    expect(seen.last, s, reason: 'Wechsel ohne notifyListeners');
  }

  /// Verbindet [id] bei eingeschaltetem Bluetooth.
  Future<void> connected(WidgetTester t, String id) async {
    await manager.connect(id);
    await t.pump();
    expect(state(id), SensorLinkState.connected);
  }
}

const _deadline = heartRateConnectDeadline;
const _justBefore = Duration(seconds: 29);
const _rest = Duration(seconds: 1);

void main() {
  test('die Frist ist PAR-250: 30 s', () {
    expect(heartRateConnectDeadline, const Duration(seconds: 30));
    expect(_justBefore + _rest, _deadline);
  });

  group('Prüfung vor Suche und Versuch', () {
    testWidgets('Bluetooth aus, Verbinden: kein connect, nie „verbindet“, '
        'Stand Bluetooth aus', (t) async {
      final r = _Rig(bluetooth: FakeBluetoothSwitch(false));
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      expect(r.sensor.connects, isEmpty);
      expect(
        r.states.map((s) => s.$2),
        isNot(contains(SensorLinkState.connecting)),
      );
      expect(r.state('g1'), SensorLinkState.idle);
      expect(r.manager.knownEntries.single.heldForBluetooth, isTrue);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      expect(r.manager.problem, isNull);
      // Auch nach der Frist kein „nicht gefunden“ und kein Versuch.
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, isEmpty);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.manager.dispose();
    });

    testWidgets('Bluetooth aus, Geräte suchen: keine Suche, Stand Bluetooth '
        'aus', (t) async {
      final r = _Rig(bluetooth: FakeBluetoothSwitch(false));
      await r.open();
      await r.manager.startScan();
      await t.pump();
      expect(r.sensor.scans, 0);
      expect(r.manager.scanning, isFalse);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      expect(r.manager.problem, isNull);
      r.manager.dispose();
    });

    testWidgets('ohne Berechtigung: Hinweis wie bisher, Bluetooth nicht '
        'gelesen', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt, permit: false);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      expect(r.manager.problem, SensorProblem.permissionDenied);
      await r.manager.startScan();
      await t.pump();
      expect(r.manager.problem, SensorProblem.permissionDenied);
      expect(r.permissionRequests, 2);
      expect(bt.reads, 0);
      expect(r.sensor.connects, isEmpty);
      expect(r.sensor.scans, 0);
      expect(r.status, SensorConnectionStatus.none);
      r.manager.dispose();
    });

    for (final best in [false, true]) {
      final name = best ? 'connectBestKnown' : 'connectForRun';
      Future<void> auto(_Rig r) =>
          best ? r.manager.connectBestKnown() : r.manager.connectForRun();

      testWidgets('$name, Gerät gespeichert, Recht da, Bluetooth aus: kein '
          'connect, Stand Bluetooth aus', (t) async {
        final r = _Rig(bluetooth: FakeBluetoothSwitch(false));
        await r.open(known: ['g1']);
        await auto(r);
        await t.pump();
        expect(r.sensor.connects, isEmpty);
        expect(
          r.states.map((s) => s.$2),
          isNot(contains(SensorLinkState.connecting)),
        );
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        expect(r.permissionRequests, 0);
        r.manager.dispose();
      });

      testWidgets('$name ohne gespeichertes Gerät: Bluetooth nicht gelesen, '
          'Stand kein', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final r = _Rig(bluetooth: bt);
        await r.open();
        await auto(r);
        await t.pump();
        expect(bt.reads, 0);
        expect(r.status, SensorConnectionStatus.none);
        expect(r.permissionRequests, 0);
      });

      testWidgets('$name ohne Berechtigung: Bluetooth nicht gelesen, Stand '
          'kein', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final r = _Rig(bluetooth: bt, granted: false);
        await r.open(known: ['g1']);
        await auto(r);
        await t.pump();
        expect(bt.reads, 0);
        expect(r.sensor.connects, isEmpty);
        expect(r.status, SensorConnectionStatus.none);
        expect(r.permissionRequests, 0);
      });
    }

    testWidgets('Zustand unbekannt (kein Leser): der Versuch beginnt', (
      t,
    ) async {
      final r = _Rig(noBluetooth: true);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      expect(r.sensor.connects, ['g1']);
      expect(r.state('g1'), SensorLinkState.connected);
    });

    testWidgets('Zustand unbekannt (Leser meldet null): der Versuch beginnt', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch()..setQuietly(null);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      expect(bt.reads, 1);
      expect(r.sensor.connects, ['g1']);
      r.manager.dispose();
    });

    testWidgets('Zustand unbekannt (Leser wirft): der Versuch beginnt', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false)..readThrows = true;
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      expect(bt.reads, 1);
      expect(r.sensor.connects, ['g1']);
      r.manager.dispose();
    });

    testWidgets('Zustand unbekannt (Leser antwortet nicht): nach 2 s beginnt '
        'der Versuch, die Frist gilt', (t) async {
      final bt = FakeBluetoothSwitch(false)..readHangs = true;
      final r = _Rig(bluetooth: bt);
      r.sensor.unreachable.add('g1');
      await r.open();
      final done = r.manager.connect('g1');
      await t.pump(const Duration(milliseconds: 1999));
      expect(r.sensor.connects, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      await done;
      expect(r.sensor.connects, ['g1']);
      expect(r.state('g1'), SensorLinkState.connecting);
      await t.pump(_deadline);
      r.expectNotified(SensorConnectionStatus.notFound);
      r.manager.dispose();
    });
  });

  group('Bluetooth geht aus', () {
    testWidgets('während eines Versuchs: Versuch endet, Stand Bluetooth aus, '
        'nicht „nicht gefunden“', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      r.sensor.unreachable.add('g1');
      await r.open();
      await r.manager.connect('g1');
      await t.pump(const Duration(seconds: 10));
      expect(r.state('g1'), SensorLinkState.connecting);
      bt.on = false;
      await t.pump();
      expect(r.state('g1'), SensorLinkState.idle);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await t.pump(const Duration(minutes: 10));
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      expect(r.sensor.connects, ['g1']);
      r.manager.dispose();
    });

    testWidgets('während einer Suche: scanning wird false, Stand Bluetooth '
        'aus', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.startScan();
      expect(r.manager.scanning, isTrue);
      bt.on = false;
      await t.pump();
      expect(r.manager.scanning, isFalse);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.manager.dispose();
    });

    testWidgets('Suche scheitert, Lesen ergibt aus (Wechsel kommt später): '
        'scanning false, Stand Bluetooth aus', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.startScan();
      expect(r.manager.scanning, isTrue);
      bt.setQuietly(false);
      r.sensor.failScan();
      await t.pump();
      expect(r.manager.scanning, isFalse);
      expect(r.manager.problem, isNull);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      // Der verspätete Wechsel ändert nichts, Einschalten startet keine Suche.
      bt.on = false;
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      expect(r.sensor.scans, 1);
      r.expectNotified(SensorConnectionStatus.none);
      r.manager.dispose();
    });

    testWidgets('während der Suche von „Automatisch“: Suche endet, Stand '
        'Bluetooth aus, kein connect; nach dem Einschalten neue Suche, '
        'bevorzugtes Gerät', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1', 'g2'], preferred: 'g1');
      r.sensor.unreachable.addAll(['g1', 'g2']);
      unawaited(r.manager.connectForRun());
      await t.pump(const Duration(seconds: 10));
      expect(r.sensor.scans, 1);
      r.expectNotified(SensorConnectionStatus.connecting);
      bt.on = false;
      await t.pump();
      expect(r.sensor._scan!.hasListener, isFalse, reason: 'Suche beendet');
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, isEmpty, reason: 'kein connect bei aus');
      expect(r.sensor.scans, 1);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.sensor.unreachable.clear();
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.scans, 2);
      expect(r.sensor.connects, ['g1']);
      expect(r.state('g1'), SensorLinkState.connected);
      expect(r.state('g2'), SensorLinkState.idle);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('während des stillen Versuchs von connectBestKnown: Stand '
        'Bluetooth aus, nach dem Einschalten das zuletzt genutzte Gerät', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1', 'g2'], preferred: 'g2', lastUsed: 'g1');
      r.sensor.unreachable.add('g1');
      unawaited(r.manager.connectBestKnown());
      await t.pump(const Duration(seconds: 10));
      expect(r.state('g1'), SensorLinkState.connecting);
      bt.on = false;
      await t.pump();
      expect(r.state('g1'), SensorLinkState.idle);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.sensor.unreachable.remove('g1');
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.connects, ['g1', 'g1']);
      expect(r.state('g1'), SensorLinkState.connected);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('runFlow: Suche scheitert vor dem Wechsel, Lesen ergibt aus: '
        'Stand Bluetooth aus, kein connect, nach dem Einschalten neue Suche', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1']);
      r.sensor.unreachable.add('g1');
      unawaited(r.manager.connectForRun());
      await t.pump(const Duration(seconds: 5));
      bt.setQuietly(false);
      r.sensor.failScan();
      await t.pump();
      await t.pump();
      expect(r.sensor.connects, isEmpty);
      expect(r.manager.problem, isNull);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = false;
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, isEmpty);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.sensor.unreachable.remove('g1');
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.scans, 2);
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    for (final source in [AutoConnectSource.morning]) {
      testWidgets('${source.name}: Adapter scheitert vor dem Wechsel, Lesen '
          'ergibt aus: Stand Bluetooth aus, nach dem Einschalten neuer '
          'Versuch', (t) async {
        final bt = FakeBluetoothSwitch();
        final r = _Rig(bluetooth: bt);
        await r.open(known: ['g1'], preferred: 'g1', lastUsed: 'g1');
        r.sensor
          ..unreachable.add('g1')
          ..failAfter = const Duration(seconds: 10);
        unawaited(switch (source) {
          AutoConnectSource.runFlow => r.manager.connectForRun(),
          AutoConnectSource.morning => r.manager.connectBestKnown(),
        });
        await t.pump(const Duration(seconds: 5));
        expect(r.state('g1'), SensorLinkState.connecting);
        bt.setQuietly(false);
        await t.pump(const Duration(seconds: 5));
        await t.pump();
        expect(r.state('g1'), SensorLinkState.idle);
        expect(r.manager.problem, isNull);
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        // Der verspätete Wechsel kommt an; nichts geht verloren.
        bt.on = false;
        await t.pump(const Duration(minutes: 10));
        expect(r.sensor.connects, ['g1']);
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        r.sensor.unreachable.remove('g1');
        bt.on = true;
        await t.pump();
        await t.pump();
        expect(r.sensor.connects, ['g1', 'g1']);
        r.expectNotified(SensorConnectionStatus.connected);
        r.manager.dispose();
      });
    }

    testWidgets('bei verbundenem Gerät: nicht mehr verbunden, Stand Bluetooth '
        'aus, kein connect, solange es aus ist', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      bt.on = false;
      await t.pump();
      expect(r.state('g1'), isNot(SensorLinkState.connected));
      expect(r.manager.connectedIds, isEmpty);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.manager.dispose();
    });
  });

  group('von selbst weiter nach dem Einschalten', () {
    testWidgets('Versuch von Hand: verbindet ohne Tipp, Hinweis weg', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      expect(bt.watched, isTrue);
      bt.on = true;
      await t.pump();
      expect(r.sensor.connects, ['g1']);
      expect(r.state('g1'), SensorLinkState.connected);
      expect(r.manager.knownEntries.single.heldForBluetooth, isFalse);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('zurückgehaltene Suche startet nicht, Hinweis weg', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.startScan();
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      expect(r.sensor.scans, 0);
      expect(r.manager.scanning, isFalse);
      r.expectNotified(SensorConnectionStatus.none);
      expect(bt.watched, isFalse, reason: 'nichts mehr zu beobachten');
    });

    testWidgets('connectForRun: keine Suche bei aus, nach dem Einschalten '
        'sucht „Automatisch“ von selbst und verbindet nur das bevorzugte', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1', 'g2'], preferred: 'g2');
      await r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.scans, 0);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.scans, 1);
      expect(r.sensor.connects, ['g2']);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('connectBestKnown: genau das zuletzt genutzte Gerät', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1', 'g2'], preferred: 'g2', lastUsed: 'g1');
      await r.manager.connectBestKnown();
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      await t.pump();
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });
  });

  group('Verfall des zurückgehaltenen Versuchs', () {
    testWidgets('nach „Trennen“ kein Versuch beim Einschalten', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      r.manager.disconnect('g1');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.none);
      bt.on = true;
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, isEmpty);
    });

    testWidgets('nach dem Löschen kein Versuch beim Einschalten', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await r.session.deleteAll();
      await r.manager.reloadKnown();
      await t.pump();
      r.expectNotified(SensorConnectionStatus.none);
      bt.on = true;
      await t.pump(const Duration(minutes: 1));
      expect(r.sensor.connects, isEmpty);
    });

    for (final source in AutoConnectSource.values) {
      Future<void> auto(_Rig r) => source == AutoConnectSource.runFlow
          ? r.manager.connectForRun()
          : r.manager.connectBestKnown();

      testWidgets('${source.name}: Seite ohne Aufzeichnung geschlossen, kein '
          'Versuch beim Einschalten', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final r = _Rig(bluetooth: bt);
        await r.open(known: ['g1']);
        await auto(r);
        await t.pump();
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        r.manager.releaseAutoConnect(source);
        r.expectNotified(SensorConnectionStatus.none);
        bt.on = true;
        await t.pump(const Duration(minutes: 1));
        expect(r.sensor.connects, isEmpty);
      });

      testWidgets('${source.name}: Seite mit offener Aufzeichnung geschlossen, '
          'Versuch bleibt', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final r = _Rig(bluetooth: bt);
        await r.open(known: ['g1']);
        await auto(r);
        await t.pump();
        final run = r.manager.beginRun();
        r.manager.releaseAutoConnect(source);
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        // Der Vorbehalt überdauert das Schließen; die Tagesmessung verbindet
        // nach ihren Regeln nur ohne offenen Lauf.
        run.close();
        bt.on = true;
        await t.pump();
        await t.pump();
        expect(r.sensor.connects, ['g1']);
        r.manager.dispose();
      });

      testWidgets('${source.name}: Schließen einer anderen Seite lässt den '
          'Versuch bestehen', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final r = _Rig(bluetooth: bt);
        await r.open(known: ['g1']);
        await auto(r);
        await t.pump();
        r.manager.releaseAutoConnect(
          AutoConnectSource.values.firstWhere((s) => s != source),
        );
        r.expectNotified(SensorConnectionStatus.bluetoothOff);
        r.manager.dispose();
      });
    }
  });

  group('Frist PAR-250', () {
    for (final trigger in ['connect', 'connectBestKnown']) {
      testWidgets('$trigger: 29 s verbindet, 30 s „nicht gefunden“, danach '
          '10 min kein Versuch (Strom schweigt)', (t) async {
        final r = _Rig();
        r.sensor.unreachable.add('g1');
        await r.open(known: ['g1']);
        final started = switch (trigger) {
          'connect' => r.manager.connect('g1'),
          _ => r.manager.connectBestKnown(),
        };
        await t.pump();
        expect(r.sensor.connects, ['g1']);
        await t.pump(_justBefore);
        expect(r.state('g1'), SensorLinkState.connecting);
        r.expectNotified(SensorConnectionStatus.connecting);
        await t.pump(_rest);
        await started;
        expect(r.state('g1'), SensorLinkState.idle);
        r.expectNotified(SensorConnectionStatus.notFound);
        expect(r.manager.problem, isNull);
        expect(r.manager.knownEntries.map((e) => e.id), ['g1']);
        await t.pump(const Duration(minutes: 10));
        expect(r.sensor.connects, ['g1']);
        r.expectNotified(SensorConnectionStatus.notFound);
        r.manager.dispose();
      });
    }

    testWidgets('Scheitern am Adapter vor der Frist: Hinweis „fehlgeschlagen“, '
        'nicht „nicht gefunden“', (t) async {
      final r = _Rig();
      r.sensor
        ..unreachable.add('g1')
        ..failAfter = const Duration(seconds: 10);
      await r.open();
      await r.manager.connect('g1');
      await t.pump(const Duration(seconds: 10));
      expect(r.manager.problem, SensorProblem.connectFailed);
      r.expectNotified(SensorConnectionStatus.none);
      await t.pump(const Duration(minutes: 1));
      expect(r.status, SensorConnectionStatus.none);
      expect(r.sensor.connects, ['g1']);
    });

    testWidgets('nach „nicht gefunden“ beginnen connectBestKnown einen neuen '
        'Versuch und connectForRun eine neue Suche', (t) async {
      final r = _Rig();
      r.sensor.unreachable.add('g1');
      await r.open(known: ['g1']);
      await r.manager.connect('g1');
      await t.pump(_deadline);
      r.expectNotified(SensorConnectionStatus.notFound);
      final best = r.manager.connectBestKnown();
      await t.pump();
      expect(r.sensor.connects, ['g1', 'g1']);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_deadline);
      await best;
      r.expectNotified(SensorConnectionStatus.notFound);
      final known = r.manager.connectForRun();
      await t.pump();
      expect(r.sensor.scans, 1);
      expect(r.sensor.connects, ['g1', 'g1']);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_deadline);
      await known;
      r.expectNotified(SensorConnectionStatus.notFound);
      r.manager.dispose();
    });
  });

  group('Neuverbinden nach einem Abbruch', () {
    testWidgets('ohne Aufzeichnung: 29 s neu verbinden, nach 30 s „nicht '
        'gefunden“, danach 10 min nichts, Gerät bleibt gespeichert', (t) async {
      final r = _Rig();
      await r.open();
      await r.connected(t, 'g1');
      r.sensor.unreachable.add('g1');
      unawaited(r.sensor.drop('g1'));
      await t.pump();
      await t.pump(_justBefore);
      expect(r.state('g1'), SensorLinkState.reconnecting);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_rest);
      expect(r.state('g1'), SensorLinkState.idle);
      r.expectNotified(SensorConnectionStatus.notFound);
      final n = r.sensor.connects.length;
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, hasLength(n));
      expect(r.manager.knownEntries.map((e) => e.id), ['g1']);
      r.manager.dispose();
    });

    testWidgets('ohne Aufzeichnung, Adapter scheitert je Versuch: Frist zählt '
        'ab dem Abbruch', (t) async {
      final r = _Rig();
      await r.open();
      await r.connected(t, 'g1');
      r.sensor
        ..unreachable.add('g1')
        ..failAfter = const Duration(seconds: 3);
      unawaited(r.sensor.drop('g1'));
      await t.pump();
      await t.pump(_justBefore);
      expect(r.state('g1'), SensorLinkState.reconnecting);
      expect(r.sensor.count('g1'), greaterThan(2));
      await t.pump(_rest);
      r.expectNotified(SensorConnectionStatus.notFound);
      final n = r.sensor.connects.length;
      await t.pump(const Duration(minutes: 10));
      expect(r.sensor.connects, hasLength(n));
      r.manager.dispose();
    });

    testWidgets('mit Aufzeichnung: nach 10 min weiter mit 5 s Pause, das '
        'Gerät wird wieder Quelle des Laufs', (t) async {
      final r = _Rig();
      await r.open();
      await r.connected(t, 'g1');
      final run = r.manager.beginRun();
      expect(run.activeId, 'g1');
      r.sensor
        ..unreachable.add('g1')
        ..failAfter = const Duration(seconds: 25);
      unawaited(r.sensor.drop('g1'));
      await t.pump();
      // Versuche beginnen 5 s nach dem Abbruch und je 5 s nach dem Scheitern
      // (25 s): bei 5, 35, …, 575 s; das bei 575 s scheitert bei 600 s.
      await t.pump(const Duration(minutes: 10));
      expect(r.state('g1'), SensorLinkState.reconnecting);
      expect(r.manager.isRecovering, isTrue);
      r.expectNotified(SensorConnectionStatus.connecting);
      final n = r.sensor.count('g1');
      expect(n, 21);
      await t.pump(const Duration(seconds: 4));
      expect(r.sensor.count('g1'), n);
      await t.pump(_rest);
      expect(r.sensor.count('g1'), n + 1);
      // Gerät wieder da: der laufende Versuch scheitert, der nächste verbindet.
      r.sensor.unreachable.remove('g1');
      await t.pump(const Duration(seconds: 30));
      expect(r.state('g1'), SensorLinkState.connected);
      expect(run.activeId, 'g1');
      run.close();
      r.manager.dispose();
    });

    testWidgets('Aufzeichnung endet während des Neuverbindens: 29 s danach '
        'noch neu verbinden, nach 30 s „nicht gefunden“', (t) async {
      final r = _Rig();
      await r.open();
      await r.connected(t, 'g1');
      final run = r.manager.beginRun();
      r.sensor.unreachable.add('g1');
      unawaited(r.sensor.drop('g1'));
      await t.pump(const Duration(minutes: 2));
      expect(r.state('g1'), SensorLinkState.reconnecting);
      run.close();
      await t.pump(_justBefore);
      expect(r.state('g1'), SensorLinkState.reconnecting);
      await t.pump(_rest);
      expect(r.state('g1'), SensorLinkState.idle);
      r.expectNotified(SensorConnectionStatus.notFound);
      r.manager.dispose();
    });

    testWidgets('Aufzeichnung beginnt während des Neuverbindens: keine Frist '
        'mehr', (t) async {
      final r = _Rig();
      await r.open();
      await r.connected(t, 'g1');
      r.sensor.unreachable.add('g1');
      unawaited(r.sensor.drop('g1'));
      await t.pump(const Duration(seconds: 10));
      final run = r.manager.beginRun();
      await t.pump(const Duration(minutes: 10));
      expect(r.state('g1'), SensorLinkState.reconnecting);
      r.expectNotified(SensorConnectionStatus.connecting);
      run.close();
      r.manager.dispose();
    });

    testWidgets('Bluetooth aus zählt nicht: 5 min aus, dann an → Neuverbinden '
        'mit neuen 30 s', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      r.sensor.unreachable.add('g1');
      unawaited(r.sensor.drop('g1'));
      await t.pump(const Duration(seconds: 10));
      bt.on = false;
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      final n = r.sensor.count('g1');
      await t.pump(const Duration(minutes: 5));
      expect(r.sensor.count('g1'), n);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      expect(r.sensor.count('g1'), n + 1);
      expect(r.state('g1'), SensorLinkState.reconnecting);
      await t.pump(_justBefore);
      expect(r.state('g1'), SensorLinkState.reconnecting);
      await t.pump(_rest);
      r.expectNotified(SensorConnectionStatus.notFound);
      r.manager.dispose();
    });

    testWidgets('Bluetooth aus vor dem nächsten Versuch: Versuch wartet, Frist '
        'ruht', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      r.sensor.unreachable.add('g1');
      // Der Wechsel kommt nicht an; erst das Lesen vor dem Versuch merkt es.
      bt.setQuietly(false);
      unawaited(r.sensor.drop('g1'));
      await t.pump(const Duration(seconds: 5));
      expect(r.sensor.count('g1'), 1);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      await t.pump(const Duration(minutes: 5));
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await t.pump();
      expect(r.sensor.count('g1'), 2);
      r.manager.dispose();
    });
  });

  group('Bluetooth einschalten', () {
    Future<_Rig> held(WidgetTester t, FakeBluetoothSwitch bt) async {
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      return r;
    }

    testWidgets('abgelehnt: Stand bleibt, kein Fehler', (t) async {
      final bt = FakeBluetoothSwitch(false)..acceptEnable = false;
      final r = await held(t, bt);
      await r.manager.enableBluetooth();
      await t.pump();
      expect(bt.enableRequests, 1);
      expect(r.status, SensorConnectionStatus.bluetoothOff);
      expect(r.manager.problem, isNull);
      expect(r.sensor.connects, isEmpty);
      r.manager.dispose();
    });

    testWidgets('Abfrage wirft: Stand bleibt, kein Fehler', (t) async {
      final bt = FakeBluetoothSwitch(false)..enableThrows = true;
      final r = await held(t, bt);
      await r.manager.enableBluetooth();
      await t.pump();
      expect(bt.enableRequests, 1);
      expect(r.status, SensorConnectionStatus.bluetoothOff);
      expect(r.manager.problem, isNull);
      r.manager.dispose();
    });

    testWidgets('angenommen: der zurückgehaltene Versuch läuft von selbst', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false);
      final r = await held(t, bt);
      await r.manager.enableBluetooth();
      await t.pump();
      expect(bt.enableRequests, 1);
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('angenommen, Wechsel kommt nicht: Versuch läuft trotzdem', (
      t,
    ) async {
      final bt = _QuietEnable(false);
      final r = await held(t, bt);
      await r.manager.enableBluetooth();
      await t.pump();
      expect(r.sensor.connects, ['g1']);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.dispose();
    });

    testWidgets('ohne Berechtigung: zuerst die Abfrage der Rechte', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.manager.enableBluetooth();
      await t.pump();
      expect(r.permissionRequests, 1);
      expect(bt.enableRequests, 1);
    });

    testWidgets('Berechtigung verweigert: Hinweis Rechte, keine Abfrage zum '
        'Einschalten', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt, permit: false);
      await r.open();
      await r.manager.enableBluetooth();
      await t.pump();
      expect(r.permissionRequests, 1);
      expect(bt.enableRequests, 0);
      expect(r.manager.problem, SensorProblem.permissionDenied);
    });
  });

  group('Vorrang des Stands, jeder Wechsel gemeldet', () {
    testWidgets('verbunden vor Bluetooth aus', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      bt.setQuietly(false);
      await r.manager.connect('g2');
      await t.pump();
      expect(r.manager.knownEntries.last.heldForBluetooth, isTrue);
      r.expectNotified(SensorConnectionStatus.connected);
      r.manager.disconnect('g1');
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.manager.dispose();
    });

    testWidgets('Bluetooth aus vor verbindet', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      r.sensor.unreachable.add('g1');
      await r.open();
      await r.manager.connect('g1');
      await t.pump();
      r.expectNotified(SensorConnectionStatus.connecting);
      bt.setQuietly(false);
      await r.manager.connect('g2');
      await t.pump();
      expect(r.state('g1'), SensorLinkState.connecting);
      r.expectNotified(SensorConnectionStatus.bluetoothOff);
      r.manager.disconnect('g2');
      r.expectNotified(SensorConnectionStatus.connecting);
      r.manager.dispose();
    });

    testWidgets('verbindet vor nicht gefunden', (t) async {
      final r = _Rig();
      r.sensor.unreachable.add('g1');
      await r.open();
      await r.connected(t, 'g2');
      await r.manager.connect('g1');
      await t.pump(_deadline);
      // g1 nicht gefunden, g2 verbunden.
      r.expectNotified(SensorConnectionStatus.connected);
      r.sensor.unreachable.add('g2');
      unawaited(r.sensor.drop('g2'));
      await t.pump();
      expect(r.state('g2'), SensorLinkState.reconnecting);
      r.expectNotified(SensorConnectionStatus.connecting);
      await t.pump(_deadline);
      r.expectNotified(SensorConnectionStatus.notFound);
      r.manager.dispose();
    });

    testWidgets('nicht gefunden vor kein', (t) async {
      final r = _Rig();
      r.sensor.unreachable.add('g1');
      await r.open();
      expect(r.status, SensorConnectionStatus.none);
      await r.manager.connect('g1');
      await t.pump(_deadline);
      r.expectNotified(SensorConnectionStatus.notFound);
      // Ein neuer Versuch, der am Adapter scheitert: danach wieder „kein“.
      r.sensor.failAfter = const Duration(seconds: 1);
      await r.manager.connect('g1');
      await t.pump(const Duration(seconds: 1));
      expect(r.manager.problem, SensorProblem.connectFailed);
      r.expectNotified(SensorConnectionStatus.none);
      expect(
        r.seen,
        containsAllInOrder([
          SensorConnectionStatus.connecting,
          SensorConnectionStatus.notFound,
          SensorConnectionStatus.connecting,
          SensorConnectionStatus.none,
        ]),
      );
    });
  });

  group('kein Zugriff ohne Tipp', () {
    testWidgets('Erzeugen und attachStore lesen Bluetooth nicht und '
        'beobachten nicht', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final r = _Rig(bluetooth: bt);
      await r.open(known: ['g1']);
      await r.manager.reloadKnown();
      await t.pump(const Duration(minutes: 1));
      expect(bt.reads, 0);
      expect(bt.watched, isFalse);
      expect(bt.enableRequests, 0);
      expect(r.permissionRequests, 0);
      expect(r.status, SensorConnectionStatus.none);
    });

    testWidgets('Beobachtung endet, wenn nichts mehr ansteht', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      expect(bt.watched, isTrue);
      r.manager.disconnect('g1');
      await t.pump();
      expect(bt.watched, isFalse);
    });
  });

  group('Laufstatus folgt dem Verbindungsstand (FR-0226)', () {
    testWidgets('Neuverbinden im Lauf, Bluetooth aus ohne Ereignis eines '
        'Geräts: der Lauf meldet „Bluetooth aus“, danach „verbindet neu“', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      final run = r.manager.beginRun();
      final shown = <RunSensorStatus>[];
      run.addListener(() => shown.add(run.status));
      r.sensor.unreachable.add('g1');
      unawaited(r.sensor.drop('g1'));
      await t.pump(const Duration(seconds: 10));
      expect(run.status, RunSensorStatus.reconnecting);
      shown.clear();
      bt.on = false;
      await t.pump();
      expect(run.status, RunSensorStatus.bluetoothOff);
      expect(shown, [RunSensorStatus.bluetoothOff]);
      bt.on = true;
      await t.pump();
      expect(run.status, RunSensorStatus.reconnecting);
      expect(shown, [
        RunSensorStatus.bluetoothOff,
        RunSensorStatus.reconnecting,
      ]);
      run.close();
      r.manager.dispose();
    });

    testWidgets('Wechsel des Dienstes ohne Wechsel des Laufstatus: der Lauf '
        'meldet nichts', (t) async {
      final bt = FakeBluetoothSwitch();
      final r = _Rig(bluetooth: bt);
      await r.open();
      await r.connected(t, 'g1');
      final run = r.manager.beginRun();
      var calls = 0;
      run.addListener(() => calls++);
      final seen = r.seen.length;
      // Der Dienst meldet (zweiter Gurt wird gesucht und nicht gefunden),
      // der Laufstatus bleibt „verbunden“.
      r.sensor.unreachable.add('g2');
      unawaited(r.manager.connect('g2'));
      await t.pump();
      await t.pump(_deadline);
      expect(run.status, RunSensorStatus.connected);
      expect(r.seen.length, greaterThan(seen));
      expect(calls, 0);
      run.close();
      r.manager.dispose();
    });
  });
}

/// Schalter, der nach angenommener Abfrage keinen Wechsel meldet.
class _QuietEnable extends FakeBluetoothSwitch {
  _QuietEnable(super.on);

  @override
  Future<bool> enable() async {
    enableRequests++;
    setQuietly(true);
    return true;
  }
}
