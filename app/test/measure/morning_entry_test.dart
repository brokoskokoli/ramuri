import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/measure/morning_entry.dart';
import 'package:running_app/features/measure/morning_trend_screen.dart';
import 'package:running_app/features/measure/resting_measure_launcher.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ui.dart';

import '../history_summary_test.dart' show started;
import 'measure_support.dart';
import '../support/settle_storage.dart';

// Sichtbarkeit der Morgenmessung (FR-0217, K62 Punkt 1) und ihre Einstiege auf
// Heute und im Profil. Alle Werte synthetisch.

Map<ValidationQuantity, ValidationState> _state(
  ValidationState hr,
  ValidationState supine,
) => {
  ValidationQuantity.restingHr: hr,
  ValidationQuantity.lnRmssdSupine: supine,
};

final _clock = FakeClock(DateTime.utc(2026, 11, 10, 8, 0));

Future<StorageSession> _session({required bool dev}) async {
  final s = await FakeStorage().open(testKey);
  if (dev) await SettingsDeveloperModeStore(s.settings, _clock).set(true);
  return s;
}

MorningMeasurement _today({double bpm = 52.4, double? rmssd = 48}) =>
    MorningMeasurement(
      measuredAt: DateTime.utc(2026, 11, 10, 6, 42),
      utcOffset: Duration.zero,
      posture: RestingPosture.lying,
      deviceManufacturer: 'T',
      deviceModel: 'M',
      method: ppgMethod,
      methodVersion: ppgMethodVersion,
      quality: PpgQuality.good,
      restingHrBpm: bpm,
      rmssdMs: rmssd,
      cameraIntervalsMs: const [],
      beforeValidation: true,
      outsideWindow: false,
    );

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool dark,
  bool camera = true,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  Widget home = Scaffold(body: SingleChildScrollView(child: child));
  if (camera) home = PpgCameraScope(camera: FakePpgCamera(), child: home);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? RamuriTheme.dark : RamuriTheme.light,
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
  );
  await settleStorage(
    tester,
    what: 'Morgenkarte geladen',
    frame: Duration.zero,
  );
}

void main() {
  // Alle Stände von lnRMSSD liegend, je mit und ohne Entwicklermodus. Für alle
  // erst bei „bestanden“; im Entwicklermodus immer.
  for (final supine in ValidationState.values) {
    for (final dev in [false, true]) {
      final shown = dev || supine == ValidationState.passed;
      final label =
          'lnRMSSD liegend ${supine.name}, Modus ${dev ? 'an' : 'aus'}';
      testWidgets('Heute: $label -> Karte ${shown ? 'da' : 'weg'}', (
        tester,
      ) async {
        final s = await _session(dev: dev);
        await _pump(
          tester,
          MorningCard(
            session: s,
            clock: _clock,
            validationState: _state(ValidationState.passed, supine),
          ),
          dark: false,
        );
        expect(
          find.byKey(const Key('morning_card')),
          shown ? findsOneWidget : findsNothing,
        );
      });

      testWidgets('Profil: $label -> Eintrag ${shown ? 'da' : 'weg'}', (
        tester,
      ) async {
        final s = await _session(dev: dev);
        await _pump(
          tester,
          MorningTile(
            session: s,
            clock: _clock,
            validationState: _state(ValidationState.passed, supine),
          ),
          dark: false,
        );
        expect(
          find.byKey(const Key('overview_morning')),
          shown ? findsOneWidget : findsNothing,
        );
      });
    }
  }

  testWidgets('Ruhepuls und sitzend bestanden, lnRMSSD liegend nicht: '
      'ohne Modus nirgends', (tester) async {
    final s = await _session(dev: false);
    final st = _state(ValidationState.passed, ValidationState.failed);
    await _pump(
      tester,
      Column(
        children: [
          MorningCard(session: s, clock: _clock, validationState: st),
          MorningTile(session: s, clock: _clock, validationState: st),
        ],
      ),
      dark: false,
    );
    expect(find.byKey(const Key('morning_card')), findsNothing);
    expect(find.byKey(const Key('overview_morning')), findsNothing);
  });

  testWidgets('ohne Kamera kein Einstieg', (tester) async {
    final s = await _session(dev: true);
    await _pump(
      tester,
      Column(
        children: [
          MorningCard(session: s, clock: _clock),
          MorningTile(session: s, clock: _clock),
        ],
      ),
      dark: false,
      camera: false,
    );
    expect(find.byKey(const Key('morning_card')), findsNothing);
    expect(find.byKey(const Key('overview_morning')), findsNothing);
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dunkel' : 'hell';

    testWidgets('Karte offen ($mode): Text, Start, Hinweis Entwicklermodus', (
      tester,
    ) async {
      final s = await _session(dev: true);
      await _pump(
        tester,
        MorningCard(session: s, clock: _clock),
        dark: dark,
      );
      expect(find.text('Morgenmessung'), findsOneWidget);
      expect(
        find.text(
          'Heute noch nicht gemessen. 2 min Ruhe, dann 60 s mit der Kamera.',
        ),
        findsOneWidget,
      );
      expect(find.text('Jetzt messen'), findsOneWidget);
      expect(find.byKey(const Key('morning_dev_hint')), findsOneWidget);
      expect(find.text('Entwicklermodus aktiv'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('morning_card_history')));
      await tester.tap(find.byKey(const Key('morning_card_history')));
      await tester.pumpAndSettle();
      expect(find.byType(MorningTrendScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('measure_back')));
      await tester.pumpAndSettle();
      final size = tester.getSize(find.byKey(const Key('morning_card_start')));
      expect(size.height, greaterThanOrEqualTo(48));

      await tester.tap(find.byKey(const Key('morning_card_start')));
      await tester.pumpAndSettle();
      // Der Ablauf beginnt mit dem Einstieg der Morgenmessung.
      expect(find.byKey(const Key('morning_start')), findsOneWidget);
      // Die Haltung ist ueber stabile Schluessel waehlbar (E2E, sprachfrei).
      String note() => (tester.widget(
        find.byKey(const Key('morning_pose_note')),
      ) as Text).data!;
      final lying = note();
      await tester.tap(find.byKey(const Key('morning_posture_sitting')));
      await tester.pump();
      expect(note(), isNot(lying));
      await tester.tap(find.byKey(const Key('morning_posture_lying')));
      await tester.pump();
      expect(note(), lying);
    });

    testWidgets('Karte mit heutiger Messung ($mode), ohne Modus kein Hinweis', (
      tester,
    ) async {
      final s = await _session(dev: false);
      await s.settings.set(
        SettingKeys.morningCameraRmssdOptIn,
        '1',
        at: _clock.now(),
      );
      await (s as MorningStorage).morning.add(_today());
      await _pump(
        tester,
        MorningCard(
          session: s,
          clock: _clock,
          validationState: _state(
            ValidationState.passed,
            ValidationState.passed,
          ),
        ),
        dark: dark,
      );
      expect(find.text('Heute 06:42, liegend'), findsOneWidget);
      expect(find.text('52,4'), findsOneWidget);
      expect(find.text('48'), findsOneWidget);
      expect(find.byKey(const Key('morning_card_start')), findsNothing);
      expect(find.byKey(const Key('morning_dev_hint')), findsNothing);
      // Nach der Freischaltung ohne Modus dieselbe Markierung wie auf Morgenwerte.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('morning_card_rmssd_mark')))
            .data,
        'experimentell, mit einem Brustgurt verglichen (ein Handy)',
      );
    });

    testWidgets('Karte ($mode): Schrift lesbar auf dem Panel-Hintergrund', (
      tester,
    ) async {
      final s = await _session(dev: true);
      final ok = _state(ValidationState.passed, ValidationState.passed);
      Future<void> check(List<Finder> texts) async {
        final panel = tester
            .widget<Material>(
              find
                  .descendant(
                    of: find.byKey(const Key('morning_card')),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color!;
        for (final f in texts) {
          expect(f, findsOneWidget);
          final style = DefaultTextStyle.of(tester.element(f)).style
              .merge(tester.widget<Text>(f).style);
          final l1 = style.color!.computeLuminance();
          final l2 = panel.computeLuminance();
          final ratio =
              (l1 > l2 ? l1 + 0.05 : l2 + 0.05) /
              (l1 > l2 ? l2 + 0.05 : l1 + 0.05);
          expect(ratio, greaterThanOrEqualTo(4.5), reason: '$f');
        }
      }

      await _pump(
        tester,
        MorningCard(session: s, clock: _clock, validationState: ok),
        dark: dark,
      );
      await check([
        find.text('Morgenmessung'),
        find.byKey(const Key('morning_card_open')),
        find.byKey(const Key('morning_dev_hint')),
      ]);

      await (s as MorningStorage).morning.add(_today());
      await _pump(
        tester,
        MorningCard(
          key: UniqueKey(),
          session: s,
          clock: _clock,
          validationState: ok,
        ),
        dark: dark,
      );
      await check([
        find.text('Morgenmessung'),
        find.byKey(const Key('morning_card_when')),
        find.text('52,4'),
      ]);
    });

    testWidgets('Karte im Entwicklermodus ($mode): keine Markierung', (
      tester,
    ) async {
      final s = await _session(dev: true);
      await (s as MorningStorage).morning.add(_today());
      await _pump(
        tester,
        MorningCard(
          session: s,
          clock: _clock,
          validationState: _state(
            ValidationState.passed,
            ValidationState.passed,
          ),
        ),
        dark: dark,
      );
      expect(find.text('48'), findsOneWidget);
      expect(find.byKey(const Key('morning_card_rmssd_mark')), findsNothing);
    });
  }

  testWidgets('Karte mit zählender Messung am Morgen: Werte und Noch '
      'einmal messen, das den Ablauf mit Einstieg öffnet', (tester) async {
    final s = await _session(dev: true);
    await (s as MorningStorage).morning.add(_today());
    await _pump(tester, MorningCard(session: s, clock: _clock), dark: false);
    expect(find.text('52,4'), findsOneWidget);
    expect(find.byKey(const Key('morning_card_start')), findsNothing);
    final again = find.byKey(const Key('morning_card_again'));
    expect(again, findsOneWidget);
    expect(
      find.descendant(of: again, matching: find.text('Noch einmal messen')),
      findsOneWidget,
    );
    expect(tester.getSize(again).height, greaterThanOrEqualTo(48));
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pumpAndSettle();
    // Der normale Ablauf: Einstieg, Start dort beginnt die Ruhephase.
    expect(find.byKey(const Key('morning_start')), findsOneWidget);
  });

  // Kein Zeitfenster (PAR-160K): auch am Nachmittag „Noch einmal messen“.
  testWidgets('Karte mit zählender Messung, Uhr 15:00: Werte und Noch '
      'einmal messen', (tester) async {
    final s = await _session(dev: true);
    await (s as MorningStorage).morning.add(_today());
    final late = FakeClock(DateTime.utc(2026, 11, 10, 15, 0));
    await _pump(tester, MorningCard(session: s, clock: late), dark: false);
    expect(find.text('52,4'), findsOneWidget);
    final again = find.byKey(const Key('morning_card_again'));
    expect(again, findsOneWidget);
    expect(
      find.descendant(of: again, matching: find.text('Noch einmal messen')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('morning_card_start')), findsNothing);
  });

  testWidgets('Karte nach Umwahl auf Morgenwerte: Werte der gewählten', (
    tester,
  ) async {
    final s = await _session(dev: true);
    final store = (s as MorningStorage).morning;
    await store.add(_today());
    final t = _today();
    final at = t.measuredAt.add(const Duration(minutes: 20));
    await store.add(
      MorningMeasurement(
        measuredAt: at,
        utcOffset: t.utcOffset,
        posture: RestingPosture.sitting,
        deviceManufacturer: t.deviceManufacturer,
        deviceModel: t.deviceModel,
        method: t.method,
        methodVersion: t.methodVersion,
        quality: PpgQuality.good,
        restingHrBpm: 57.1,
        rmssdMs: 41,
        cameraIntervalsMs: const [],
        beforeValidation: true,
        outsideWindow: false,
      ),
    );
    await _pump(
      tester,
      MorningCard(
        session: s,
        clock: _clock,
        // Dasselbe Gerät wie die Messungen: Morgenwerte zeigen seine Reihe.
        device: () async => (manufacturer: 'T', model: 'M'),
      ),
      dark: false,
    );
    expect(find.text('52,4'), findsOneWidget);
    expect(find.text('57,1'), findsNothing);

    // Umwahl über die Liste der Morgenwerte, dann zurück zur Karte.
    await tester.ensureVisible(find.byKey(const Key('morning_card_history')));
    await tester.tap(find.byKey(const Key('morning_card_history')));
    final row = find.byKey(Key('morning_choose_${at.millisecondsSinceEpoch}'));
    await settleStorage(
      tester,
      until: () => row.evaluate().isNotEmpty,
      what: 'Morgenwerte geladen',
    );
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('morning_choose_confirm')));
    await settleStorage(tester, what: 'Wahl gespeichert');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    expect(find.byType(MorningTrendScreen), findsNothing);
    await settleStorage(
      tester,
      until: () => find.text('57,1').evaluate().isNotEmpty,
      what: 'Morgenkarte nach der Wahl geladen',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('morning_card_when'))).data,
      contains('07:02'),
    );
    expect(find.text('57,1'), findsOneWidget);
    expect(find.text('52,4'), findsNothing);
  });

  testWidgets('Zurück aus der Morgenmessung: Karte lädt neu ohne Fehler', (
    tester,
  ) async {
    final s = await _session(dev: true);
    await _pump(tester, MorningCard(session: s, clock: _clock), dark: false);
    await tester.tap(find.byKey(const Key('morning_card_start')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_start')), findsOneWidget);
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    await settleStorage(
      tester,
      what: 'Morgenkarte nach der Rückkehr geladen',
      frame: Duration.zero,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('morning_card_start')), findsOneWidget);
  });

  // FR-0215 (Umsetzung): Nach dem eigenen Messablauf lädt die Karte neu. Der
  // Speicher ändert sich, solange die Messseite offen ist; nach der Rückkehr
  // zeigt die Karte den neuen Stand.
  testWidgets('Start, Messung gespeichert, zurück: Karte zeigt die Messung', (
    tester,
  ) async {
    final s = await _session(dev: true);
    await _pump(tester, MorningCard(session: s, clock: _clock), dark: false);
    expect(find.byKey(const Key('morning_card_start')), findsOneWidget);
    expect(find.text('52,4'), findsNothing);
    await tester.tap(find.byKey(const Key('morning_card_start')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_start')), findsOneWidget);

    // Gültige Messung von heute im Fenster (Uhr 08:00 UTC, Fenster 4 bis 11 Uhr).
    await (s as MorningStorage).morning.add(_today());
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    await settleStorage(
      tester,
      until: () => find.text('52,4').evaluate().isNotEmpty,
      what: 'Morgenkarte nach der Messung geladen',
    );
    expect(find.text('52,4'), findsOneWidget);
    expect(find.byKey(const Key('morning_card_again')), findsOneWidget);
    expect(find.byKey(const Key('morning_card_start')), findsNothing);
  });

  testWidgets('Noch einmal messen, stattdessen gewählt, zurück: Karte zeigt '
      'die gewählte Messung', (tester) async {
    final s = await _session(dev: true);
    final store = (s as MorningStorage).morning;
    await store.add(_today());
    await _pump(tester, MorningCard(session: s, clock: _clock), dark: false);
    expect(find.text('52,4'), findsOneWidget);
    final again = find.byKey(const Key('morning_card_again'));
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_start')), findsOneWidget);

    // Zweite gültige Messung 20 Minuten später, als gültige gewählt.
    final t = _today();
    final id = await store.add(
      MorningMeasurement(
        measuredAt: t.measuredAt.add(const Duration(minutes: 20)),
        utcOffset: t.utcOffset,
        posture: t.posture,
        deviceManufacturer: t.deviceManufacturer,
        deviceModel: t.deviceModel,
        method: t.method,
        methodVersion: t.methodVersion,
        quality: PpgQuality.good,
        restingHrBpm: 57.1,
        rmssdMs: 41,
        cameraIntervalsMs: const [],
        beforeValidation: true,
        outsideWindow: false,
      ),
    );
    await store.choose(id);
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    await settleStorage(
      tester,
      until: () => find.text('57,1').evaluate().isNotEmpty,
      what: 'Morgenkarte nach der Wahl geladen',
    );
    expect(find.text('57,1'), findsOneWidget);
    expect(find.text('52,4'), findsNothing);
  });

  testWidgets('Messung von gestern: Karte ist wieder offen', (tester) async {
    final s = await _session(dev: true);
    final y = _today();
    await (s as MorningStorage).morning.add(
      MorningMeasurement(
        measuredAt: y.measuredAt.subtract(const Duration(days: 1)),
        utcOffset: y.utcOffset,
        posture: y.posture,
        deviceManufacturer: y.deviceManufacturer,
        deviceModel: y.deviceModel,
        method: y.method,
        methodVersion: y.methodVersion,
        quality: y.quality,
        restingHrBpm: y.restingHrBpm,
        rmssdMs: y.rmssdMs,
        cameraIntervalsMs: const [],
        beforeValidation: true,
        outsideWindow: false,
      ),
    );
    await _pump(tester, MorningCard(session: s, clock: _clock), dark: false);
    expect(find.byKey(const Key('morning_card_start')), findsOneWidget);
  });

  testWidgets('Übersicht: Einschalten des Entwicklermodus (Über) zeigt den '
      'Eintrag nach der Rückkehr ohne erneutes Öffnen', (tester) async {
    await started(tester);
    await tester.tap(find.byKey(const Key('home_overview')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('overview_morning')), findsNothing);

    await tester.tap(find.byKey(const Key('overview_about')));
    await tester.pumpAndSettle();
    for (var i = 0; i < 10; i++) {
      await tester.tap(find.byKey(const Key('about_version')));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('overview_morning')), findsOneWidget);
    expect(find.byKey(const Key('overview_morning_values')), findsOneWidget);
  });

  testWidgets('App: ohne Entwicklermodus nirgends, mit Modus auf Heute und in '
      'der Übersicht', (tester) async {
    final d = await started(tester);
    expect(find.byKey(const Key('morning_card')), findsNothing);
    await tester.tap(find.byKey(const Key('home_overview')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('overview_morning')), findsNothing);

    await SettingsDeveloperModeStore(d.session.settings, d.clock).set(true);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home_overview')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('overview_morning')), findsOneWidget);
    await tester.tap(find.byKey(const Key('overview_morning_values')));
    await tester.pumpAndSettle();
    expect(find.byType(MorningTrendScreen), findsOneWidget);
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('overview_morning')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_start')), findsOneWidget);
    await tester.tap(find.byKey(const Key('measure_back')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_card')), findsOneWidget);
    expect(find.text('Entwicklermodus aktiv'), findsOneWidget);

    // Modus aus: Einstieg verschwindet wieder.
    await SettingsDeveloperModeStore(d.session.settings, d.clock).set(false);
    await tester.tap(find.byKey(const Key('home_overview')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('morning_card')), findsNothing);
  });
}
