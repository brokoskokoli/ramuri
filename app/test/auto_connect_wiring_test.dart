import 'dart:async';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/app_dependencies.dart';
import 'package:running_app/debug/debug_test_sensor.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';

/// Bluetooth-Verbindung, die jeden Aufruf zählt.
class _Link implements BleLink {
  int permissionRequests = 0;
  int bluetoothChecks = 0;
  int connects = 0;

  @override
  Future<void> requestPermissions() async => permissionRequests++;

  int bluetoothWatches = 0;
  int enableRequests = 0;

  @override
  Future<bool?> isBluetoothOn() async {
    bluetoothChecks++;
    return on;
  }

  bool? on = true;

  @override
  Stream<bool> bluetoothChanges() {
    bluetoothWatches++;
    return const Stream.empty();
  }

  @override
  Future<bool> enableBluetooth() async {
    enableRequests++;
    return true;
  }

  @override
  Stream<BleAdvert> scan(String serviceUuid) => const Stream.empty();

  @override
  Stream<bool> connectionStates(String deviceId) =>
      StreamController<bool>().stream;

  @override
  Future<void> connect(
    String deviceId, {
    required bool autoConnect,
    required bool closeGattOnDetach,
    required Duration timeout,
  }) async => connects++;

  @override
  Future<void> disconnect(String deviceId) async {}

  @override
  Future<List<BleServiceInfo>> discoverServices(String deviceId) =>
      Completer<List<BleServiceInfo>>().future;

  @override
  Stream<List<int>> notifications(String d, String s, String c) =>
      StreamController<List<int>>().stream;

  @override
  Future<List<int>> read(String d, String s, String c) =>
      Completer<List<int>>().future;
}

/// Verdrahtung wie in der App (`AppDependencies.create` mit dem echten
/// Bluetooth-Adapter und dem echten Kanal der Berechtigungen); nur der
/// Kanal und die Verbindung sind Attrappen.
Future<(AppDependencies, _Link)> wired(Map<String, String>? status) async {
  final link = _Link();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(permissionChannel, (call) async {
        if (call.method == 'status') return status;
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionChannel, null),
  );
  final deps = AppDependencies.create(
    heartRateSensor: BleHeartRateSensor(link, FakeClock(DateTime.utc(2026))),
  );
  final session = await FakeStorage().open(Uint8List(32));
  await session.devices.upsert(
    'g1',
    displayName: 'Gurt',
    at: DateTime.utc(2026),
  );
  await deps.sensors.attachStore(session.devices);
  addTearDown(deps.sensors.dispose);
  return (deps, link);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (label, status) in [
    ('denied', {'bluetooth': 'denied'}),
    ('unknown (Schlüssel fehlt)', <String, String>{}),
    ('unbekannter Wert', {'bluetooth': 'maybe'}),
  ]) {
    test(
      'Kanal meldet Bluetooth $label: kein Verbinden, keine Abfrage',
      () async {
        final (deps, link) = await wired(status);
        await deps.runPorts.connectSensors!();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(link.connects, 0);
        expect(link.permissionRequests, 0);
        expect(link.bluetoothChecks, 0);
      },
    );
  }

  test(
    'Kanal meldet Bluetooth granted: verbindet ohne Rechteabfrage',
    () async {
      final (deps, link) = await wired({'bluetooth': 'granted'});
      await deps.runPorts.connectSensors!();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(link.connects, 1);
      expect(link.permissionRequests, 0);
    },
  );

  test('Erzeugen und Anbinden des Speichers lesen Bluetooth nicht '
      '(FR-0226, ADR-0006 Punkt 3)', () async {
    final (deps, link) = await wired({'bluetooth': 'granted'});
    await deps.sensors.reloadKnown();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(link.bluetoothChecks, 0);
    expect(link.bluetoothWatches, 0);
    expect(link.enableRequests, 0);
    expect(link.permissionRequests, 0);
    expect(deps.sensors.bluetooth, same(deps.heartRateSensor));
  });

  test('granted, Bluetooth aus: kein Verbinden, Stand „Bluetooth aus“ '
      '(FR-0226)', () async {
    final (deps, link) = await wired({'bluetooth': 'granted'});
    link.on = false;
    await deps.runPorts.connectSensors!();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(link.bluetoothChecks, 1);
    expect(link.connects, 0);
    expect(
      deps.sensors.connectionStatus,
      SensorConnectionStatus.bluetoothOff,
    );
  });

  test('Test-Sensor: Bluetooth hängt nicht am Typ des Adapters', () {
    final sensor = DebugTestSensor(FakeClock(DateTime.utc(2026)));
    final deps = AppDependencies.create(heartRateSensor: sensor);
    addTearDown(deps.sensors.dispose);
    expect(deps.sensors.bluetooth, same(sensor));
    expect(deps.sensors.requestPermissions, isNull);
  });

  group('Lauf-Ports der Produktion', () {
    test('Schrittfrequenz kommt vom Schrittsensor des Telefons', () async {
      final (deps, _) = await wired({'bluetooth': 'granted'});
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(stepSensorChannelName),
            (call) async {
              calls.add(call.method);
              return 'permission_denied';
            },
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(stepSensorChannelName),
              null,
            ),
      );
      final cadence = deps.runPorts.cadence;
      expect(cadence, isA<MethodChannelCadenceSensor>());
      // Die Antwort des Plattformkanals kommt unverändert an.
      expect(
        await cadence!.availability(),
        CadenceAvailability.permissionDenied,
      );
      expect(calls, ['availability']);
    });

    test('Lauf-Puls kommt aus der Sensorverwaltung der App', () async {
      final (deps, _) = await wired({'bluetooth': 'granted'});
      expect(deps.sensors.openRuns, 0);
      final run = deps.runPorts.heartRateRun!();
      // Die Pulsquelle des Laufs hängt an derselben Sensorverwaltung, die
      // auch `connectSensors` verbindet.
      expect(deps.sensors.openRuns, 1);
      expect(run.activeId, isNull);
      run.close();
      expect(deps.sensors.openRuns, 0);
    });
  });
}
