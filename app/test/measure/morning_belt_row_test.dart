import 'dart:async';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/measure/morning_belt.dart';
import 'package:running_app/features/measure/morning_launcher.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ui.dart';

import 'measure_support.dart';

// WP37 C2: Gurtzeile im Einstieg der Morgenmessung. Synthetische Geräte.

class _Counting extends FakeHeartRateSensor {
  final calls = <String>[];

  /// Geräte, deren Versuch schweigt, bis [reach] sie erreichbar macht.
  final unreachable = <String>{};
  final _waiting = <String, StreamController<HeartRateEvent>>{};

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    calls.add(deviceId);
    if (!unreachable.contains(deviceId)) return super.connect(deviceId);
    final c = StreamController<HeartRateEvent>();
    _waiting[deviceId] = c;
    return c.stream;
  }

  /// Das Gerät wird erreichbar; ein wartender Versuch verbindet jetzt.
  void reach(String deviceId) {
    unreachable.remove(deviceId);
    final c = _waiting.remove(deviceId);
    if (c == null || !c.hasListener) return;
    c.addStream(super.connect(deviceId)).ignore();
  }
}

final _clock = FakeClock(DateTime.utc(2026, 11, 10, 6));

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 4; i++) {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
  }
}

/// Sitzung des letzten [_pump] (für ein erneutes Öffnen des Einstiegs).
late StorageSession _session;

/// Öffnet den Einstieg über einen Host mit Gurtquelle; [known]: bekannte
/// Geräte (das erste zuletzt genutzt).
Future<(_Counting, SensorManager)> _pump(
  WidgetTester t, {
  required List<String> known,
  required bool dark,
  String lang = 'de',
  FakeBluetoothSwitch? bluetooth,
  bool granted = true,
  Set<String> unreachable = const {},
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final session = await t.runAsync(() => FakeStorage().open(testKey));
  final sensor = _Counting()..unreachable.addAll(unreachable);
  final manager = SensorManager(
    sensor: sensor,
    clock: _clock,
    requestPermissions: () async {},
    bluetoothGranted: () async => granted,
    bluetooth: bluetooth,
  );
  addTearDown(manager.dispose);
  await t.runAsync(() async {
    for (final id in known) {
      await session!.devices.upsert(
        id,
        displayName: 'Gurt $id',
        at: _clock.now(),
      );
    }
    if (known.isNotEmpty) {
      await session!.devices.markUsed(known.first, at: _clock.now());
    }
    await manager.attachStore(session!.devices);
  });
  _session = session!;
  await _host(t, session, manager, dark: dark, lang: lang);
  return (sensor, manager);
}

/// Öffnet den Einstieg (neu) mit dem Dienst [manager].
Future<void> _host(
  WidgetTester t,
  StorageSession session,
  SensorManager manager, {
  bool dark = false,
  String lang = 'de',
}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: dark ? RamuriTheme.dark : RamuriTheme.light,
      locale: Locale(lang),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MorningMeasureHost(
        camera: FakePpgCamera(),
        store: (session as MorningStorage).morning,
        settings: session.settings,
        clock: _clock,
        autoTick: false,
        belt: MorningBelt(
          readings: manager.activeReadings,
          connected: () => manager.selector.activeId != null,
          developerMode: () async => false,
          sensors: manager,
        ),
      ),
    ),
  );
  await _settle(t);
}

void main() {
  for (final dark in [false, true]) {
    final mode = dark ? 'dunkel' : 'hell';

    testWidgets('bekannter Gurt: ohne Rückfrage verbunden ($mode)', (t) async {
      final (sensor, _) = await _pump(t, known: ['g1', 'g2'], dark: dark);
      expect(sensor.calls, ['g1']);
      expect(tester(t, 'morning_gurt_text').data, 'verbunden: Gurt g1');
      expect(find.byKey(const Key('morning_gurt_pick')), findsNothing);
      expect(find.byKey(const Key('morning_gurt_note')), findsNothing);
    });

    testWidgets('ohne Gurt: „kein Gurt“, Hinweis, Knopf 48 dp, Auswahl und '
        'zurück ($mode)', (t) async {
      final (sensor, _) = await _pump(t, known: [], dark: dark);
      expect(sensor.calls, isEmpty);
      expect(tester(t, 'morning_gurt_text').data, 'kein Gurt');
      expect(
        tester(t, 'morning_gurt_note').data,
        contains('fehlen die Vergleichswerte vom Brustgurt'),
      );
      final pick = find.byKey(const Key('morning_gurt_pick'));
      expect(t.getSize(pick).height, greaterThanOrEqualTo(48));
      await t.tap(pick);
      await t.pumpAndSettle();
      expect(find.text('Pulssensoren'), findsOneWidget);
      expect(find.byKey(const Key('morning_start')), findsNothing);
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('morning_start')), findsOneWidget);
      expect(find.byKey(const Key('morning_gurt_pick')), findsOneWidget);
    });
  }

  testWidgets('englisch: Texte der Zeile', (t) async {
    await _pump(t, known: [], dark: false, lang: 'en');
    expect(tester(t, 'morning_gurt_text').data, 'no strap');
    expect(find.text('Connect strap'), findsOneWidget);
  });

  group('Bluetooth aus beim Öffnen (FR-0226)', () {
    testWidgets('Einstieg offen: nach dem Einschalten verbindet der Gurt von '
        'selbst', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final (sensor, manager) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: bt,
      );
      expect(sensor.calls, isEmpty);
      expect(manager.connectionStatus, SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await _settle(t);
      expect(sensor.calls, ['g1']);
    });

    testWidgets('Einstieg ohne Aufzeichnung geschlossen: nach dem Einschalten '
        'kein Versuch', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final (sensor, manager) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: bt,
      );
      expect(manager.connectionStatus, SensorConnectionStatus.bluetoothOff);
      await t.pumpWidget(const SizedBox());
      expect(manager.connectionStatus, SensorConnectionStatus.none);
      bt.on = true;
      await _settle(t);
      expect(sensor.calls, isEmpty);
    });
  });

  group('Verbindungsstand in der Gurtzeile (FR-0226)', () {
    testWidgets('Bluetooth aus beim Öffnen: Titel, Hinweis, Knopf; nie '
        '„verbinde …“; Einschalten → „verbinde …“ und „verbunden“ ohne '
        'weiteren Tipp', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final (sensor, manager) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: bt,
        unreachable: {'g1'},
      );
      final seen = <String>[];
      void record() => seen.add(tester(t, 'morning_gurt_text').data!);
      record();
      expect(tester(t, 'morning_gurt_text').data, 'Bluetooth aus');
      expect(
        tester(t, 'morning_gurt_note').data,
        contains('Bluetooth ist ausgeschaltet. Schalte es ein'),
      );
      final button = find.byKey(const Key('morning_gurt_bluetooth'));
      expect(button, findsOneWidget);
      expect(t.getSize(button).height, greaterThanOrEqualTo(48));
      expect(find.text('Bluetooth einschalten'), findsOneWidget);
      expect(find.byKey(const Key('morning_gurt_pick')), findsNothing);
      await t.pump(const Duration(seconds: 40));
      record();
      expect(sensor.calls, isEmpty);
      expect(seen, isNot(contains('verbinde …')));
      await t.tap(button);
      await _settle(t);
      expect(bt.enableRequests, 1);
      expect(tester(t, 'morning_gurt_text').data, 'verbinde …');
      expect(
        tester(t, 'morning_gurt_note').data,
        contains('sucht den zuletzt genutzten Gurt'),
      );
      expect(find.byKey(const Key('morning_gurt_bluetooth')), findsNothing);
      sensor.reach('g1');
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'verbunden: Gurt g1');
      expect(find.byKey(const Key('morning_gurt_note')), findsNothing);
      expect(manager.connectionStatus, SensorConnectionStatus.connected);
    });

    testWidgets('Bluetooth aus, Einschalten abgelehnt: Zeile bleibt', (
      t,
    ) async {
      final bt = FakeBluetoothSwitch(false)..acceptEnable = false;
      final (sensor, _) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: bt,
      );
      await t.tap(find.byKey(const Key('morning_gurt_bluetooth')));
      await _settle(t);
      expect(bt.enableRequests, 1);
      expect(tester(t, 'morning_gurt_text').data, 'Bluetooth aus');
      expect(find.byKey(const Key('morning_gurt_bluetooth')), findsOneWidget);
      expect(sensor.calls, isEmpty);
      expect(t.takeException(), isNull);
    });

    testWidgets('Gerät nicht erreichbar: „verbinde …“, nach der Frist „nicht '
        'gefunden“ mit Knopf; Tipp → neuer Versuch, dann „verbunden“', (
      t,
    ) async {
      final (sensor, _) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: FakeBluetoothSwitch(),
        unreachable: {'g1'},
      );
      expect(sensor.calls, ['g1']);
      expect(tester(t, 'morning_gurt_text').data, 'verbinde …');
      expect(find.byKey(const Key('morning_gurt_retry')), findsNothing);
      await t.pump(const Duration(seconds: 30));
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'nicht gefunden');
      expect(
        tester(t, 'morning_gurt_note').data,
        contains('Der zuletzt genutzte Gurt wurde nicht gefunden'),
      );
      final retry = find.byKey(const Key('morning_gurt_retry'));
      expect(retry, findsOneWidget);
      expect(t.getSize(retry).height, greaterThanOrEqualTo(48));
      expect(find.text('Erneut versuchen'), findsOneWidget);
      expect(find.byKey(const Key('morning_gurt_pick')), findsNothing);
      await t.tap(retry);
      await _settle(t);
      expect(sensor.calls, ['g1', 'g1']);
      expect(tester(t, 'morning_gurt_text').data, 'verbinde …');
      sensor.reach('g1');
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'verbunden: Gurt g1');
    });

    testWidgets('Gurt war verbunden, Abbruch ohne Aufzeichnung: nach der '
        'Frist „nicht gefunden“ statt „verbinde …“; erneutes Öffnen beginnt '
        'einen neuen Versuch', (t) async {
      final (sensor, manager) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: FakeBluetoothSwitch(),
      );
      expect(tester(t, 'morning_gurt_text').data, 'verbunden: Gurt g1');
      sensor.unreachable.add('g1');
      await sensor.drop('g1');
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'verbinde …');
      await t.pump(const Duration(seconds: 30));
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'nicht gefunden');
      await t.pump(const Duration(minutes: 5));
      await _settle(t);
      expect(tester(t, 'morning_gurt_text').data, 'nicht gefunden');
      final before = sensor.calls.length;
      // Einstieg schließen und wieder öffnen.
      await t.pumpWidget(const SizedBox());
      await _host(t, _session, manager);
      expect(sensor.calls.length, before + 1);
      expect(tester(t, 'morning_gurt_text').data, 'verbinde …');
      // Frist des neuen Versuchs ablaufen lassen (kein offener Timer).
      await t.pump(const Duration(seconds: 30));
    });

    for (final (label, known, granted) in [
      ('ohne gespeichertes Gerät', <String>[], true),
      ('ohne Berechtigung', ['g1'], false),
    ]) {
      testWidgets('$label, Bluetooth aus: „kein Gurt“ wie bisher', (t) async {
        final bt = FakeBluetoothSwitch(false);
        final (sensor, _) = await _pump(
          t,
          known: known,
          dark: false,
          bluetooth: bt,
          granted: granted,
        );
        expect(tester(t, 'morning_gurt_text').data, 'kein Gurt');
        expect(find.byKey(const Key('morning_gurt_pick')), findsOneWidget);
        expect(find.byKey(const Key('morning_gurt_bluetooth')), findsNothing);
        expect(bt.reads, 0);
        expect(sensor.calls, isEmpty);
      });
    }

    for (final state in [
      'verbunden: Gurt g1',
      'Bluetooth aus',
      'verbinde …',
      'nicht gefunden',
      'kein Gurt',
    ]) {
      testWidgets('„$state“: Titel ist eine Live-Region, die Ruhephase '
          'startet', (t) async {
        final handle = t.ensureSemantics();
        await _pump(
          t,
          known: state == 'kein Gurt' ? [] : ['g1'],
          dark: false,
          bluetooth: FakeBluetoothSwitch(state != 'Bluetooth aus'),
          unreachable: state == 'verbunden: Gurt g1' ? {} : {'g1'},
        );
        if (state == 'nicht gefunden') {
          await t.pump(const Duration(seconds: 30));
          await _settle(t);
        }
        expect(tester(t, 'morning_gurt_text').data, state);
        final node = t.getSemantics(find.byKey(const Key('morning_gurt_text')));
        expect(node.label, state);
        expect(
          node.getSemanticsData().flagsCollection.isLiveRegion,
          isTrue,
          reason: 'Live-Region',
        );
        await t.tap(find.byKey(const Key('morning_start')));
        await _settle(t);
        expect(find.byKey(const Key('morning_start')), findsNothing);
        expect(find.byKey(const Key('morning_gurt')), findsNothing);
        // Frist eines offenen Versuchs ablaufen lassen (kein offener Timer).
        await t.pump(const Duration(seconds: 30));
        handle.dispose();
      });
    }

    testWidgets('Einstieg erneut geöffnet, während die Zeile des vorigen '
        'noch angemeldet ist: kein Neuaufbau während des Aufbaus', (t) async {
      final bt = FakeBluetoothSwitch(false);
      final (sensor, manager) = await _pump(
        t,
        known: ['g1'],
        dark: false,
        bluetooth: bt,
      );
      expect(manager.connectionStatus, SensorConnectionStatus.bluetoothOff);
      // Zweiter Einstieg über dem ersten (Zeile des ersten bleibt im Baum
      // und hört auf den Dienst).
      unawaited(
        Navigator.of(t.element(find.byKey(const Key('morning_gurt')))).push(
          MaterialPageRoute<void>(
            builder: (_) => MorningMeasureHost(
              camera: FakePpgCamera(),
              store: (_session as MorningStorage).morning,
              settings: _session.settings,
              clock: _clock,
              autoTick: false,
              belt: MorningBelt(
                readings: manager.activeReadings,
                connected: () => manager.selector.activeId != null,
                developerMode: () async => false,
                sensors: manager,
              ),
            ),
          ),
        ),
      );
      await t.pump();
      expect(t.takeException(), isNull);
      await _settle(t);
      expect(t.takeException(), isNull);
      // Der zweite Einstieg versucht das Verbinden weiterhin von selbst.
      expect(manager.connectionStatus, SensorConnectionStatus.bluetoothOff);
      bt.on = true;
      await _settle(t);
      expect(sensor.calls, ['g1']);
    });

    testWidgets('englisch: Texte der neuen Stände', (t) async {
      await _pump(
        t,
        known: ['g1'],
        dark: false,
        lang: 'en',
        bluetooth: FakeBluetoothSwitch(false),
      );
      expect(tester(t, 'morning_gurt_text').data, 'Bluetooth off');
      expect(find.text('Turn on Bluetooth'), findsOneWidget);
    });
  });
}

Text tester(WidgetTester t, String key) => t.widget<Text>(find.byKey(Key(key)));
