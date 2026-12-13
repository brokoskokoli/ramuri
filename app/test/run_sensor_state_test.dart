// Verbindungsstand des Sensordienstes (FR-0226) auf „Lauf vorbereiten“
// (FR-0210, auch Laufband und andere Sportart, FR-0221) und im laufenden Lauf.
// Nur synthetische Geräte und Werte.

import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/run/live_run_view.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';
import 'helpers/fake_recording_service_port.dart';
import 'run_sensors_test.dart' show finishAndRead, text, walk;

enum _Mode { gps, belt, sport }

const _modeKey = {
  _Mode.gps: 'treadmill_mode_gps',
  _Mode.belt: 'treadmill_mode_belt',
  _Mode.sport: 'treadmill_mode_sport',
};

/// App mit Gurt `h1` gespeichert (einmal verbunden, dann getrennt) und
/// neuem Prozess; [granted]: Bluetooth-Berechtigung, [bluetooth]: Schalter
/// des Sensors, [device]: ein Gerät ist gespeichert.
Future<Device> _stored(
  WidgetTester tester, {
  bool granted = true,
  bool? bluetooth = true,
  bool device = true,
  bool unreachable = false,
}) async {
  final d = Device()..recordingService = FakeRecordingServicePort();
  d.runViaSensors = true;
  await d.start(tester, const Locale('de'));
  await d.skipSetup(tester);
  if (device) {
    await d.sensors.connect('h1', name: 'Gurt h1');
    await tester.pump();
    d.sensors.disconnect('h1');
    await tester.pump();
  }
  await d.stop(tester);
  d.permissions.states[AppPermission.bluetooth] = granted
      ? PermissionState.granted
      : PermissionState.denied;
  d.bluetoothOn = bluetooth;
  if (unreachable) d.sensorFake.unreachable.add('h1');
  d.sensorFake.connects.clear();
  await d.start(tester, const Locale('de'));
  return d;
}

/// Öffnet „Lauf vorbereiten“ in der Laufart [mode].
Future<void> _open(WidgetTester tester, _Mode mode) async {
  await tester.tap(key('home_start_run'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(key(_modeKey[mode]!));
  await tester.tap(key(_modeKey[mode]!));
  await tester.pumpAndSettle();
  if (mode == _Mode.belt) {
    // Startgeschwindigkeit, sonst ist „Los“ auf dem Band gesperrt.
    await tester.enterText(key('treadmill_start_speed'), '10');
    await tester.pumpAndSettle();
  }
}

RamuriReadinessRow _row(WidgetTester tester) => tester
    .widgetList<RamuriReadinessRow>(find.byType(RamuriReadinessRow))
    .singleWhere((r) => r.title == 'Pulssensor');

String? _subtitle(WidgetTester tester) => _row(tester).subtitle;

/// Der eine Knopf rechts in der Zeile „Pulssensor“ (Key ohne Präfix).
String _button(WidgetTester tester) {
  final k = _row(tester).trailing! as ConstrainedBox;
  final b = k.child! as ButtonStyleButton;
  return (b.key! as ValueKey<String>).value;
}

bool _goEnabled(WidgetTester tester) =>
    tester.widget<RamuriStartButton>(key('run_start_ready')).onPressed != null;

String _none(_Mode mode) => mode == _Mode.sport
    ? 'Nötig für diese Sportart'
    : 'Optional, geht auch ohne';

Future<void> _tap(WidgetTester tester, String k) async {
  await tester.ensureVisible(key(k));
  await tester.tap(key(k));
  await _frames(tester);
}

/// Einige Frames ohne Zeitvorschub: Ereignisse und Neuaufbau kommen an.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
}

void main() {
  for (final mode in _Mode.values) {
    group('Lauf vorbereiten, Zeile „Pulssensor“ (${mode.name})', () {
      testWidgets('Bluetooth aus: Untertitel, Knopf einschalten; danach '
          '„Verbinde …“ und „Verbunden“ ohne weiteren Tipp', (tester) async {
        final d = await _stored(tester, bluetooth: false, unreachable: true);
        await _open(tester, mode);
        expect(_subtitle(tester), 'Bluetooth aus');
        expect(_button(tester), 'start_sensor_bluetooth');
        expect(find.text('Bluetooth einschalten'), findsOneWidget);
        expect(key('start_sensor_pair'), findsNothing);
        expect(
          tester.getSize(key('start_sensor_bluetooth')).height,
          greaterThanOrEqualTo(48),
        );
        expect(d.sensorFake.connects, isEmpty);
        expect(_goEnabled(tester), mode != _Mode.sport);
        await _tap(tester, 'start_sensor_bluetooth');
        expect(d.bluetooth!.enableRequests, 1);
        expect(_subtitle(tester), 'Verbinde …');
        expect(_button(tester), 'start_sensor_pair');
        expect(_goEnabled(tester), mode != _Mode.sport);
        d.sensorFake.reach('h1');
        await _frames(tester);
        expect(_subtitle(tester), 'Verbunden');
        expect(_button(tester), 'start_sensor_pair');
        // Andere Sportart: die Sperre löst sich mit „verbunden“ (FR-0221).
        expect(_goEnabled(tester), isTrue);
        await d.stop(tester);
      });

      testWidgets('Bluetooth aus, Einschalten abgelehnt: Zeile bleibt', (
        tester,
      ) async {
        final d = await _stored(tester, bluetooth: false);
        d.bluetooth!.acceptEnable = false;
        await _open(tester, mode);
        await _tap(tester, 'start_sensor_bluetooth');
        expect(d.bluetooth!.enableRequests, 1);
        expect(_subtitle(tester), 'Bluetooth aus');
        expect(_button(tester), 'start_sensor_bluetooth');
        expect(d.sensorFake.connects, isEmpty);
        expect(find.byType(AlertDialog), findsNothing);
        await d.stop(tester);
      });

      testWidgets('nicht erreichbar: „Verbinde …“, nach der Frist „Nicht '
          'gefunden“ mit „Erneut versuchen“; Tipp → neuer Versuch', (
        tester,
      ) async {
        final d = await _stored(tester, unreachable: true);
        await _open(tester, mode);
        // „Automatisch“ sucht (FR-0227); ein Gerät außer Reichweite wird
        // nicht verbunden.
        expect(d.sensorFake.scans, 1);
        expect(d.sensorFake.count('h1'), 0);
        expect(_subtitle(tester), 'Verbinde …');
        expect(_button(tester), 'start_sensor_pair');
        // Die Grenzen der Frist prüft der Sensordienst; hier nur ihr Ende.
        await tester.pump(const Duration(seconds: 30));
        expect(_subtitle(tester), 'Nicht gefunden');
        expect(_button(tester), 'start_sensor_retry');
        expect(find.text('Erneut versuchen'), findsOneWidget);
        expect(key('start_sensor_pair'), findsNothing);
        expect(
          tester.getSize(key('start_sensor_retry')).height,
          greaterThanOrEqualTo(48),
        );
        expect(_goEnabled(tester), mode != _Mode.sport);
        await _tap(tester, 'start_sensor_retry');
        expect(d.sensorFake.scans, 2);
        expect(d.sensorFake.count('h1'), 0);
        expect(_subtitle(tester), 'Verbinde …');
        d.sensorFake.reach('h1');
        await _frames(tester);
        expect(d.sensorFake.count('h1'), 1);
        expect(_subtitle(tester), 'Verbunden');
        expect(_goEnabled(tester), isTrue);
        await d.stop(tester);
      });

      for (final (label, granted, device) in [
        ('ohne gespeichertes Gerät', true, false),
        ('ohne Berechtigung', false, true),
      ]) {
        testWidgets('$label, Bluetooth aus: Zeile wie bisher', (tester) async {
          final d = await _stored(
            tester,
            bluetooth: false,
            granted: granted,
            device: device,
          );
          await _open(tester, mode);
          expect(_subtitle(tester), _none(mode));
          expect(_button(tester), 'start_sensor_pair');
          expect(key('start_sensor_bluetooth'), findsNothing);
          expect(d.bluetooth!.reads, 0);
          await d.stop(tester);
        });
      }
    });
  }

  group('„Los“ in jedem Stand (FR-0035, FR-0221)', () {
    for (final mode in _Mode.values) {
      for (final state in ['Bluetooth aus', 'Verbinde …', 'Nicht gefunden']) {
        testWidgets('${mode.name}, $state', (tester) async {
          final d = await _stored(
            tester,
            bluetooth: state != 'Bluetooth aus',
            unreachable: true,
          );
          await _open(tester, mode);
          if (state == 'Nicht gefunden') {
            await tester.pump(const Duration(seconds: 30));
          }
          expect(_subtitle(tester), state);
          if (mode == _Mode.sport) {
            expect(_goEnabled(tester), isFalse);
            await d.stop(tester);
            return;
          }
          await tester.ensureVisible(key('run_start_ready'));
          await tester.tap(key('run_start_ready'));
          await tester.pumpAndSettle();
          expect(find.byType(LiveRunView), findsOneWidget);
          expect(d.lastRun, isNotNull);
          expect(d.lastRun!.activeId, isNull, reason: 'Lauf ohne Puls');
          await d.stop(tester);
        });
      }
    }
  });

  group('Laufender Lauf: Bluetooth aus (FR-0226)', () {
    Future<Device> running(WidgetTester tester) async {
      final d = Device();
      d.runViaSensors = true;
      d.bluetoothOn = true;
      await d.start(tester, const Locale('de'));
      await d.skipSetup(tester);
      await d.sensors.connect('h1', name: 'Gurt h1');
      await tester.pump();
      await tester.tap(key('home_start_run'));
      await tester.pumpAndSettle();
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      return d;
    }

    for (final viaButton in [true, false]) {
      testWidgets('Quelle aktiv, Bluetooth aus: Chip und Karte, Aufzeichnung '
          'läuft, keine Nullen; wieder an (${viaButton ? 'Knopf' : 'Wechsel'})'
          ': derselbe Sensor ist wieder Quelle', (tester) async {
        final d = await running(tester);
        await walk(d, tester, 5, bpm: {'h1': 150});
        expect(text('live_chip_hr'), 'Puls verbunden');
        d.bluetoothOn = false;
        await tester.pump();
        await tester.pump();
        expect(text('live_chip_hr'), 'Bluetooth aus');
        expect(
          text('run_sensor_status'),
          startsWith('Bluetooth ist ausgeschaltet. Ohne Bluetooth'),
        );
        expect(key('run_bluetooth_enable'), findsOneWidget);
        expect(
          tester.getSize(key('run_bluetooth_enable')).height,
          greaterThanOrEqualTo(48),
        );
        // Die Aufzeichnung läuft weiter, ohne Pulswerte und ohne Neuverbinden.
        final before = d.sensorFake.count('h1');
        await walk(d, tester, 20, from: 5);
        expect(text('live_chip_hr'), 'Bluetooth aus');
        expect(find.text('Puls verbindet neu'), findsNothing);
        expect(find.textContaining('nicht gefunden'), findsNothing);
        expect(find.textContaining('Nicht gefunden'), findsNothing);
        expect(text('run_hr'), 'nicht verfügbar');
        expect(d.sensorFake.count('h1'), before);
        if (viaButton) {
          await tester.tap(key('run_bluetooth_enable'));
          await tester.pump();
          expect(d.bluetooth!.enableRequests, 1);
        } else {
          d.bluetoothOn = true;
        }
        await tester.pump();
        await walk(d, tester, 3, from: 25, bpm: {'h1': 152});
        expect(text('live_chip_hr'), 'Puls verbunden');
        expect(text('run_sensor_status'), 'Sensor verbunden');
        expect(key('run_bluetooth_enable'), findsNothing);
        expect(text('run_hr'), '152 bpm');
        final raw = await finishAndRead(d, tester);
        expect(raw.positions, hasLength(28), reason: 'GPS durchgehend');
        final bpms = raw.heartRates.map((r) => r.value.bpm);
        expect(bpms.where((b) => b <= 0), isEmpty, reason: 'keine Nullwerte');
        expect(bpms.toSet(), {150, 152});
        expect(d.lastRun!.switches, isEmpty);
        expect(d.lastRun!.segments.map((s) => s.deviceId), ['h1', 'h1']);
        await d.stop(tester);
      });
    }

    testWidgets('Lauf mit gespeichertem Gerät bei Bluetooth aus gestartet: '
        'Chip und Karte mit Knopf; nach dem Einschalten liefert der Gurt Werte '
        'für diesen Lauf', (tester) async {
      final d = await _stored(tester, bluetooth: false);
      await _open(tester, _Mode.gps);
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      expect(text('live_chip_hr'), 'Bluetooth aus');
      expect(
        text('run_sensor_status'),
        startsWith('Bluetooth ist ausgeschaltet. Ohne Bluetooth'),
      );
      expect(key('run_bluetooth_enable'), findsOneWidget);
      expect(d.sensorFake.connects, isEmpty);
      await walk(d, tester, 3);
      await tester.tap(key('run_bluetooth_enable'));
      await tester.pump();
      await tester.pump();
      await walk(d, tester, 3, from: 3, bpm: {'h1': 140});
      expect(text('live_chip_hr'), 'Puls verbunden');
      expect(text('run_hr'), '140 bpm');
      final raw = await finishAndRead(d, tester);
      expect(raw.heartRates.map((r) => r.value.bpm).toSet(), {140});
      await d.stop(tester);
    });

    testWidgets(
      'bewusst getrennt, dann Bluetooth aus: bleibt „Puls getrennt“',
      (tester) async {
        final d = await running(tester);
        await walk(d, tester, 3, bpm: {'h1': 150});
        d.sensors.disconnect('h1');
        await tester.pump();
        expect(text('live_chip_hr'), 'Puls getrennt');
        d.bluetoothOn = false;
        await tester.pump();
        await tester.pump();
        await walk(d, tester, 3, from: 3);
        expect(text('live_chip_hr'), 'Puls getrennt');
        expect(text('run_sensor_status'), startsWith('Sensor getrennt'));
        expect(key('run_bluetooth_enable'), findsNothing);
        await d.stop(tester);
      },
    );

    testWidgets('ohne gespeichertes Gerät, Bluetooth aus: unverändert', (
      tester,
    ) async {
      final d = await _stored(tester, bluetooth: false, device: false);
      await _open(tester, _Mode.gps);
      await tester.tap(key('run_start_ready'));
      await tester.pumpAndSettle();
      await walk(d, tester, 3);
      expect(text('live_chip_hr'), 'Kein Puls');
      expect(text('run_sensor_status'), startsWith('Kein Sensor verbunden'));
      expect(key('run_bluetooth_enable'), findsNothing);
      await d.stop(tester);
    });
  });
}
