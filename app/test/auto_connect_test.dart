import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';

import 'app_harness.dart';

/// Zwei bekannte Geräte (h2 bevorzugt), beide getrennt; Neustart wie ein
/// frischer Prozess auf demselben Speicher.
Future<Device> knownAndDisconnected(
  WidgetTester tester, {
  bool bluetoothGranted = true,
  String? runDevice,
}) async {
  final d = Device();
  d.runViaSensors = true;
  await d.start(tester, const Locale('de'));
  await d.skipSetup(tester);
  await d.sensors.connect('h1', name: 'Gurt h1');
  await d.sensors.connect('h2', name: 'Gurt h2');
  await d.sensors.setPreferred('h2');
  if (runDevice != null) await d.sensors.chooseRunDevice(runDevice);
  await tester.pump();
  d.sensors.disconnect('h1');
  d.sensors.disconnect('h2');
  await tester.pump();
  expect(d.sensorFake.connectedIds, isEmpty);
  await d.stop(tester);
  d.permissions.states[AppPermission.bluetooth] = bluetoothGranted
      ? PermissionState.granted
      : PermissionState.denied;
  await d.start(tester, const Locale('de'));
  return d;
}

void main() {
  group('Pulssensoren verbinden beim Öffnen des Lauf-Bildschirms (Teil E)', () {
    testWidgets('App-Start verbindet nichts, auch mit Rechten', (tester) async {
      final d = await knownAndDisconnected(tester);
      await tester.pump(const Duration(seconds: 30));
      expect(d.sensorFake.connectedIds, isEmpty);
      expect(d.sensors.connectedIds, isEmpty);
      await d.stop(tester);
    });

    testWidgets('mit Rechten: nur das bevorzugte Gerät verbunden und Quelle '
        '(FR-0227)', (tester) async {
      // Lauf wartet (Standort fehlt): kein Laufstart, der Selector bleibt offen.
      final d = await knownAndDisconnected(tester);
      d.locationAccess.current = LocationAccess.denied;
      final asked = d.sensorPermissionRequests;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      // „Automatisch“ findet beide und verbindet nur das bevorzugte h2.
      expect(d.sensorFake.connectedIds, {'h2'});
      expect(d.sensorFake.count('h1'), 1, reason: 'nur das Koppeln vorher');
      expect(d.sensors.selector.activeId, 'h2');
      expect(d.sensorPermissionRequests, asked, reason: 'keine Rechteabfrage');
      expect(find.byType(AlertDialog), findsNothing);
      await d.stop(tester);
    });

    testWidgets('feste Wahl überlebt den Neustart: nur h1, ohne Suche '
        '(FR-0227)', (tester) async {
      // Die App bindet die Einstellungen an den Sensordienst an; ohne das
      // ginge die Wahl beim Neustart verloren und h2 (bevorzugt) verbände.
      final d = await knownAndDisconnected(tester, runDevice: 'h1');
      expect(d.sensors.runDevice, 'h1');
      final scans = d.sensorFake.scans;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      expect(d.sensorFake.connectedIds, {'h1'});
      expect(d.sensorFake.scans, scans, reason: 'feste Wahl sucht nicht');
      await d.stop(tester);
    });

    testWidgets('Laufstart danach: Lauf übernimmt das bevorzugte Gerät', (
      tester,
    ) async {
      final d = await knownAndDisconnected(tester);
      d.locationAccess.current = LocationAccess.denied;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      d.locationAccess
        ..current = LocationAccess.denied
        ..onRequest = LocationAccess.precise;
      await tester.tap(key('run_block_ask'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(d.lastRun!.activeId, 'h2');
      await d.stop(tester);
    });

    testWidgets('Laufstart sofort: bevorzugtes ist Quelle, kein Wechsel', (
      tester,
    ) async {
      final d = await knownAndDisconnected(tester);
      // Der Lauf startet sofort; nur h2 (bevorzugt) verbindet (FR-0227).
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(d.sensorFake.connectedIds, {'h2'});
      expect(d.lastRun!.activeId, 'h2');
      expect(d.lastRun!.switches, isEmpty);
      await d.stop(tester);
    });

    testWidgets('ohne Rechte: kein connect, keine Rechteabfrage, kein Dialog', (
      tester,
    ) async {
      final d = await knownAndDisconnected(tester, bluetoothGranted: false);
      final asked = d.sensorPermissionRequests;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(d.sensorFake.connectedIds, isEmpty);
      expect(d.sensorPermissionRequests, asked);
      expect(find.byType(AlertDialog), findsNothing);
      expect(d.sensors.problem, isNull);
      expect(find.textContaining('Kein Sensor verbunden'), findsOneWidget);
      await d.stop(tester);
    });

    testWidgets('Bluetooth aus: kein Absturz, kein Hinweis, kein connect', (
      tester,
    ) async {
      final d = Device()..bluetoothOn = false;
      d.runViaSensors = true;
      await d.start(tester, const Locale('de'));
      await d.skipSetup(tester);
      d.bluetoothOn = true;
      await d.sensors.connect('h1', name: 'Gurt h1');
      d.sensors.disconnect('h1');
      await tester.pump();
      d.permissions.states[AppPermission.bluetooth] = PermissionState.granted;
      d.bluetoothOn = false;
      final asked = d.sensorPermissionRequests;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(d.sensorFake.connectedIds, isEmpty);
      expect(d.sensorPermissionRequests, asked);
      expect(d.sensors.problem, isNull);
      expect(find.byType(AlertDialog), findsNothing);
      await d.stop(tester);
    });

    /// h1 bekannt, Recht erteilt, Bluetooth aus; „Lauf vorbereiten“ offen.
    Future<Device> heldOnRunFlow(WidgetTester tester) async {
      final d = Device()..bluetoothOn = true;
      d.runViaSensors = true;
      await d.start(tester, const Locale('de'));
      await d.skipSetup(tester);
      await d.sensors.connect('h1', name: 'Gurt h1');
      d.sensors.disconnect('h1');
      await tester.pump();
      d.permissions.states[AppPermission.bluetooth] = PermissionState.granted;
      d.bluetoothOn = false;
      d.locationAccess.current = LocationAccess.denied;
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(d.sensors.connectionStatus, SensorConnectionStatus.bluetoothOff);
      return d;
    }

    testWidgets('Bluetooth aus, Einschalten bei offener Seite: verbindet von '
        'selbst (FR-0226)', (tester) async {
      final d = await heldOnRunFlow(tester);
      d.bluetoothOn = true;
      await tester.pumpAndSettle();
      expect(d.sensorFake.connectedIds, {'h1'});
      await d.stop(tester);
    });

    testWidgets('Bluetooth aus, Seite ohne Lauf geschlossen: nach dem '
        'Einschalten kein Versuch (FR-0226)', (tester) async {
      final d = await heldOnRunFlow(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(d.sensors.connectionStatus, SensorConnectionStatus.none);
      d.bluetoothOn = true;
      await tester.pumpAndSettle();
      expect(d.sensorFake.connectedIds, isEmpty);
      await d.stop(tester);
    });
  });
}
