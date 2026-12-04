// E2E: Bluetooth-Prüfung und Frist des Verbindungsversuchs in der
// Sensorverwaltung (FR-0226, FR-0017, PAR-250). Test-Sensor (DebugTestSensor)
// mit simuliertem Bluetooth-Schalter und nicht erreichbarem Gerät, synthetisch:
//   1. Bluetooth aus, „Geräte suchen“: Hinweis mit „Bluetooth einschalten“,
//      keine Suche; Knopf schaltet ein, Hinweis weg, Suche listet die Geräte.
//   2. Bluetooth aus, „Verbinden“ bei Gurt 1: Hinweis, Kachel „Nicht
//      verbunden“; Knopf schaltet ein, Gurt 1 verbindet von selbst.
//   3. Gurt 2 nicht erreichbar, „Verbinden“: „Verbindung wird aufgebaut“, nach
//      der Frist „nicht gefunden“ und „Nicht verbunden“.
//   4. Gurt 1 verbunden, Abbruch ohne Lauf und nicht erreichbar: nach der Frist
//      „Nicht verbunden“ mit „nicht gefunden“.
// Die Frist läuft in echter Zeit (30 s); die Wartegrenze des Tests ist 45 s.
// Ausgabe nur Schlüssel und Schrittmarken. Läuft in der Sammlung (all_test.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:running_app/l10n/app_localizations.dart';

import 'support/e2e_support.dart';

const _gurt1 = 'fake-gurt-1';
const _gurt2 = 'fake-gurt-2';

/// Wartegrenze auf das Ende eines Versuchs: Frist PAR-250 (30 s) plus Spielraum
/// für den Emulator (Richtwert).
const _fristGrenze = Duration(seconds: 45);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Sensorverwaltung: Bluetooth aus und Frist des Verbindens',
    reportingFailures(_flow),
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

Future<void> _flow(WidgetTester t) async {
  step('SENSOR start');
  final w = buildWorld();
  await startApp(t, w);
  await setupIfShown(t);
  await tapKey(t, 'home_overview');
  await tapKey(t, 'overview_sensors');
  await waitFor(t, () => has('sensors_scan'), 'Sensorverwaltung');
  final l10n = AppLocalizations.of(
    t.element(find.byKey(const Key('sensors_scan'))),
  );
  // Beim bloßen Öffnen kein Hinweis.
  expect(has('sensors_bluetooth_enable'), isFalse);

  step('SENSOR S1 suche bluetooth aus');
  w.sensor.bluetoothOn = false;
  await tapKey(t, 'sensors_scan');
  await waitFor(
    t,
    () => has('sensors_bluetooth_enable'),
    'Hinweis mit sensors_bluetooth_enable nach Suche',
  );
  expect(_problemSays(l10n.sensorsProblemBluetoothOff), isTrue);
  // Keine Suche: auch kurz danach läuft keine und es gibt keinen Fund.
  await pumpFor(t, const Duration(seconds: 2));
  expect(w.sensor.bluetoothOn, isFalse);
  expect(w.deps.sensors.scanning, isFalse);
  expect(w.deps.sensors.foundEntries, isEmpty);
  await tapKey(t, 'sensors_bluetooth_enable');
  await waitFor(
    t,
    () => !has('sensors_bluetooth_enable') && !has('sensors_problem'),
    'Hinweis weg nach Einschalten',
  );
  expect(w.sensor.bluetoothOn, isTrue);
  await tapKey(t, 'sensors_scan');
  await waitFor(
    t,
    () => has('sensor_$_gurt1') && has('sensor_$_gurt2'),
    'Fake-Geraete gefunden',
  );

  step('SENSOR S2 verbinden bluetooth aus');
  w.sensor.bluetoothOn = false;
  await tapKey(t, 'sensor_connect_$_gurt1');
  await waitFor(
    t,
    () => has('sensors_bluetooth_enable'),
    'Hinweis mit sensors_bluetooth_enable nach Verbinden',
  );
  expect(_problemSays(l10n.sensorsProblemBluetoothOff), isTrue);
  expect(_tileSays(_gurt1, l10n.sensorsStateIdle), isTrue);
  expect(_tileSays(_gurt1, l10n.sensorsStateConnecting), isFalse);
  await tapKey(t, 'sensors_bluetooth_enable');
  await waitFor(
    t,
    () => has('sensor_bpm_$_gurt1'),
    'Gurt 1 verbindet von selbst',
  );
  expect(has('sensors_bluetooth_enable'), isFalse);

  step('SENSOR S3 nicht erreichbar');
  // Ein verbundenes Gerät hat Vorrang vor „nicht gefunden“ (FR-0226): Gurt 1
  // zuerst trennen, damit der Hinweis zu Gurt 2 sichtbar wird.
  await tapKey(t, 'sensor_disconnect_$_gurt1');
  await waitFor(t, () => has('sensor_connect_$_gurt1'), 'Gurt 1 getrennt');
  w.sensor.unreachable.add(_gurt2);
  await tapKey(t, 'sensor_connect_$_gurt2');
  await waitFor(
    t,
    () => _tileSays(_gurt2, l10n.sensorsStateConnecting),
    'Gurt 2 verbindet',
  );
  await waitFor(
    t,
    () =>
        _problemSays(l10n.sensorsProblemNotFound) &&
        _tileSays(_gurt2, l10n.sensorsStateIdle),
    'Gurt 2 nicht gefunden nach der Frist',
    timeout: _fristGrenze,
  );
  expect(has('sensor_bpm_$_gurt2'), isFalse);

  step('SENSOR S4 abbruch ohne lauf');
  await tapKey(t, 'sensor_connect_$_gurt1');
  await waitFor(t, () => has('sensor_bpm_$_gurt1'), 'Gurt 1 verbunden');
  expect(has('sensors_problem'), isFalse);
  w.sensor.unreachable.add(_gurt1);
  w.sensor.drop(_gurt1);
  await waitFor(
    t,
    () => _tileSays(_gurt1, l10n.sensorsStateReconnecting),
    'Gurt 1 verbindet neu',
  );
  await waitFor(
    t,
    () =>
        _problemSays(l10n.sensorsProblemNotFound) &&
        _tileSays(_gurt1, l10n.sensorsStateIdle),
    'Gurt 1 nicht gefunden nach der Frist',
    timeout: _fristGrenze,
  );
  expect(_tileSays(_gurt1, l10n.sensorsStateReconnecting), isFalse);

  step('SENSOR ende');
  w.sensor.unreachable.clear();
  await back(t);
  await back(t);
}

bool _tileSays(String id, String text) => find
    .descendant(of: find.byKey(Key('sensor_$id')), matching: find.text(text))
    .evaluate()
    .isNotEmpty;

bool _problemSays(String text) => find
    .descendant(
      of: find.byKey(const Key('sensors_problem')),
      matching: find.text(text),
    )
    .evaluate()
    .isNotEmpty;
