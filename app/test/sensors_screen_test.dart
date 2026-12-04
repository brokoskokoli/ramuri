import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';
import 'package:running_app/features/sensors/sensors_screen.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ramuri_theme.dart';

import 'app_harness.dart';

/// Sensor, dessen Geräte in [unreachable] nie antworten (Strom schweigt).
class _Sensor extends FakeHeartRateSensor {
  final connects = <String>[];
  final unreachable = <String>{};
  int scans = 0;

  @override
  Stream<HeartRateDevice> scan() {
    scans++;
    return super.scan();
  }

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    connects.add(deviceId);
    if (unreachable.contains(deviceId)) {
      return StreamController<HeartRateEvent>().stream;
    }
    return super.connect(deviceId);
  }
}

/// Sensorverwaltung allein, mit [known] im Speicher (FR-0226).
class _Screen {
  _Screen({bool bluetoothOn = true, this.permit = true})
    : bt = FakeBluetoothSwitch(bluetoothOn);

  final FakeBluetoothSwitch bt;
  final sensor = _Sensor();
  final bool permit;
  int permissionRequests = 0;
  late final SensorManager manager;

  Future<void> open(WidgetTester t, {List<String> known = const []}) async {
    final clock = FakeClock(DateTime.utc(2026, 6, 1));
    manager = SensorManager(
      sensor: sensor,
      clock: clock,
      bluetooth: bt,
      bluetoothGranted: () async => true,
      requestPermissions: () async {
        permissionRequests++;
        if (!permit) throw StateError('verweigert');
      },
    );
    final session = await FakeStorage().open(Uint8List(32));
    for (final id in known) {
      await session.devices.upsert(
        id,
        displayName: 'Gurt $id',
        at: clock.now(),
      );
    }
    await manager.attachStore(session.devices);
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('de'),
        theme: RamuriTheme.light,
        home: SensorsScreen(manager: manager),
      ),
    );
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    manager.dispose();
  }
}

const _btOff =
    'Bluetooth ist ausgeschaltet. Schalte Bluetooth ein, um den Pulssensor '
    'zu verbinden.';
const _notFound =
    'Der Pulssensor wurde nicht gefunden. Prüfe, ob er angelegt und in der '
    'Nähe ist, und versuche es erneut.';
const _enable = Key('sensors_bluetooth_enable');

Future<void> openSensors(WidgetTester tester) async {
  await openOverview(tester);
  await tester.tap(find.byKey(const Key('overview_sensors')));
  await tester.pumpAndSettle();
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('App-Start und Öffnen der Verwaltung fragen nichts ab', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await d.skipSetup(tester);
    expect(d.sensorPermissionRequests, 0);
    await openSensors(tester);
    expect(find.text('Pulssensoren'), findsWidgets);
    expect(find.text('Noch kein Gerät gespeichert.'), findsOneWidget);
    expect(d.sensorPermissionRequests, 0);
    expect(d.sensorFake.connectedIds, isEmpty);
    await d.stop(tester);
  });

  testWidgets('suchen, verbinden, Puls, Batterie nur wenn gemeldet, trennen', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await d.skipSetup(tester);
    await openSensors(tester);
    await tapKey(tester, 'sensors_scan');
    expect(d.sensorPermissionRequests, 1);
    d.sensorFake.discover(const HeartRateDevice(id: 'h1', name: 'Gurt Eins'));
    await tester.pumpAndSettle();
    expect(find.text('Gurt Eins'), findsOneWidget);

    await tapKey(tester, 'sensor_connect_h1');
    expect(find.text('Verbunden'), findsOneWidget);
    expect(find.byKey(const Key('sensor_bpm_h1')), findsOneWidget);
    expect(find.text('Noch kein Wert'), findsOneWidget);
    d.sensorFake.emitReading('h1', d.clock.now(), 143);
    await tester.pump();
    await tester.pump();
    expect(find.text('143 bpm'), findsOneWidget);
    // Keine Batterie gemeldet: keine Anzeige, kein erfundener Wert.
    expect(find.byKey(const Key('sensor_battery_h1')), findsNothing);
    expect(find.textContaining('Batterie'), findsNothing);
    d.sensorFake.emitBattery('h1', 55);
    await tester.pump();
    await tester.pump();
    expect(find.text('Batterie: 55 %'), findsOneWidget);

    await tapKey(tester, 'sensor_disconnect_h1');
    expect(find.text('Nicht verbunden'), findsOneWidget);
    expect(find.text('143 bpm'), findsNothing);
    expect(find.textContaining('Batterie'), findsNothing);
    expect(d.sensorFake.connectedIds, isEmpty);
    await d.stop(tester);
  });

  testWidgets('bekannte Geräte und Bevorzugung bleiben nach Neustart', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await d.skipSetup(tester);
    await openSensors(tester);
    await tapKey(tester, 'sensors_scan');
    d.sensorFake
      ..discover(const HeartRateDevice(id: 'h1', name: 'Gurt Eins'))
      ..discover(const HeartRateDevice(id: 'h2', name: 'Gurt Zwei'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'sensor_connect_h1');
    await tapKey(tester, 'sensor_connect_h2');
    await tapKey(tester, 'sensor_prefer_h2');
    expect(find.text('Bevorzugt'), findsOneWidget);
    await d.stop(tester);

    // Neuer App-Start auf demselben Speicher.
    await d.start(tester, const Locale('de'));
    await openSensors(tester);
    expect(find.text('Gurt Eins'), findsOneWidget);
    expect(find.text('Gurt Zwei'), findsOneWidget);
    expect(find.text('Bevorzugt'), findsOneWidget);
    expect(find.text('Nicht verbunden'), findsNWidgets(2));
    expect(d.sensorPermissionRequests, 1, reason: 'nur die erste Einrichtung');
    expect(d.sensorFake.connectedIds, isEmpty);
    await d.stop(tester);
  });

  testWidgets('Rechte verweigert: klarer Hinweis, kein Absturz', (
    tester,
  ) async {
    final d = Device()..sensorPermissionError = StateError('denied');
    await d.start(tester, const Locale('de'));
    await d.skipSetup(tester);
    await openSensors(tester);
    await tapKey(tester, 'sensors_scan');
    expect(find.byKey(const Key('sensors_problem')), findsOneWidget);
    expect(find.textContaining('Bluetooth-Berechtigung'), findsOneWidget);
    expect(find.text('Geräte suchen'), findsOneWidget, reason: 'Suche aus');
    expect(tester.takeException(), isNull);
    await d.stop(tester);
  });

  testWidgets('englische Texte', (tester) async {
    final d = Device();
    await d.start(tester, const Locale('en'));
    await d.skipSetup(tester);
    await openSensors(tester);
    expect(find.text('Heart rate sensors'), findsWidgets);
    expect(find.text('Search for devices'), findsOneWidget);
    expect(find.text('No device saved yet.'), findsOneWidget);
    await d.stop(tester);
  });

  group('Bluetooth und Frist (FR-0226)', () {
    testWidgets('Bluetooth aus, Verbinden: Hinweis mit Knopf, Kachel „Nicht '
        'verbunden“, nie „Verbindung wird aufgebaut“', (t) async {
      final s = _Screen(bluetoothOn: false);
      await s.open(t, known: ['g1']);
      await t.tap(find.byKey(const Key('sensor_connect_g1')));
      await t.pump();
      await t.pump();
      expect(find.text(_btOff), findsOneWidget);
      expect(find.byKey(_enable), findsOneWidget);
      expect(find.text('Bluetooth einschalten'), findsOneWidget);
      expect(find.text('Nicht verbunden'), findsOneWidget);
      expect(find.text('Verbindung wird aufgebaut'), findsNothing);
      expect(s.sensor.connects, isEmpty);
      // Gehalten lässt sich das Gerät trennen (Verfall).
      expect(find.byKey(const Key('sensor_disconnect_g1')), findsOneWidget);
      await s.close(t);
    });

    testWidgets(
      'Bluetooth aus, Geräte suchen: Hinweis mit Knopf, keine Suche',
      (t) async {
        final s = _Screen(bluetoothOn: false);
        await s.open(t);
        await t.tap(find.byKey(const Key('sensors_scan')));
        await t.pump();
        await t.pump();
        expect(find.text(_btOff), findsOneWidget);
        expect(find.byKey(_enable), findsOneWidget);
        expect(s.sensor.scans, 0);
        expect(find.text('Geräte suchen'), findsOneWidget);
        await s.close(t);
      },
    );

    testWidgets('Tipp auf den Knopf schaltet ein: Gerät verbindet von selbst, '
        'Hinweis weg', (t) async {
      final s = _Screen(bluetoothOn: false);
      await s.open(t, known: ['g1']);
      await t.tap(find.byKey(const Key('sensor_connect_g1')));
      await t.pump();
      await t.pump();
      await t.tap(find.byKey(_enable));
      await t.pump();
      await t.pump();
      expect(s.bt.enableRequests, 1);
      expect(s.sensor.connects, ['g1']);
      expect(find.text('Verbunden'), findsOneWidget);
      expect(find.text(_btOff), findsNothing);
      expect(find.byKey(_enable), findsNothing);
      await s.close(t);
    });

    testWidgets('Knopf, Abfrage abgelehnt: Hinweis und Knopf bleiben, kein '
        'Fehler', (t) async {
      final s = _Screen(bluetoothOn: false);
      s.bt.acceptEnable = false;
      await s.open(t, known: ['g1']);
      await t.tap(find.byKey(const Key('sensor_connect_g1')));
      await t.pump();
      await t.pump();
      await t.tap(find.byKey(_enable));
      await t.pump();
      expect(s.bt.enableRequests, 1);
      expect(find.text(_btOff), findsOneWidget);
      expect(find.byKey(_enable), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
      await s.close(t);
    });

    testWidgets('Gerät nicht erreichbar: nach 30 s „nicht gefunden“ und '
        '„Nicht verbunden“', (t) async {
      final s = _Screen();
      s.sensor.unreachable.add('g1');
      await s.open(t, known: ['g1']);
      await t.tap(find.byKey(const Key('sensor_connect_g1')));
      await t.pump();
      await t.pump(const Duration(seconds: 29));
      expect(find.text('Verbindung wird aufgebaut'), findsOneWidget);
      expect(find.text(_notFound), findsNothing);
      await t.pump(const Duration(seconds: 1));
      expect(find.text(_notFound), findsOneWidget);
      expect(find.text('Nicht verbunden'), findsOneWidget);
      expect(find.byKey(_enable), findsNothing);
      expect(find.byKey(const Key('sensor_connect_g1')), findsOneWidget);
      await s.close(t);
    });

    testWidgets('Stand aus automatischem Auslöser zeigt denselben Hinweis', (
      t,
    ) async {
      final s = _Screen(bluetoothOn: false);
      await s.open(t, known: ['g1']);
      await s.manager.connectKnown();
      await t.pump();
      expect(find.text(_btOff), findsOneWidget);
      expect(find.byKey(_enable), findsOneWidget);
      await s.close(t);
    });

    testWidgets('Öffnen der Verwaltung liest Bluetooth nicht', (t) async {
      final s = _Screen(bluetoothOn: false);
      await s.open(t, known: ['g1']);
      await t.pump(const Duration(seconds: 5));
      expect(s.bt.reads, 0);
      expect(s.bt.watched, isFalse);
      expect(s.permissionRequests, 0);
      expect(find.byKey(const Key('sensors_problem')), findsNothing);
      await s.close(t);
    });

    testWidgets('App-Start und Öffnen mit Bluetooth-Schalter lesen nichts', (
      tester,
    ) async {
      final d = Device()..bluetoothOn = false;
      await d.start(tester, const Locale('de'));
      await d.skipSetup(tester);
      await openSensors(tester);
      expect(d.bluetooth!.reads, 0);
      expect(d.bluetooth!.watched, isFalse);
      expect(d.sensorPermissionRequests, 0);
      await d.stop(tester);
    });
  });
}
