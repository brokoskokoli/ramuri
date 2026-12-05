// WP33 Teil D: Morgen-Erinnerung in der App (Schalter auf Morgenwerte,
// Neuplanung beim Öffnen, Ausschalten des Entwicklermodus, Alles löschen,
// Tippen) und der Boot-Pfad (plant sie nicht). Fake-Scheduler, keine Werte.
import 'dart:io';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/measure/morning_trend_screen.dart';
import 'package:running_app/features/reminders/reminder_controller.dart';
import 'package:running_app/features/settings/developer_settings_screen.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ui.dart';

import 'measure/measure_support.dart';
import 'helpers/local_clock.dart';

final _clock = LocalFakeClock(DateTime(2026, 11, 15, 5));

// Übergebener Stand vor der Validierung; der Standardstand ist bestanden
// (DEC-0079), die Zweige bleiben für einen anderen Stand.
const _notChecked = {
  ValidationQuantity.restingHr: ValidationState.notChecked,
  ValidationQuantity.lnRmssdSupine: ValidationState.notChecked,
};

Future<(StorageSession, FakeReminderScheduler, ReminderController)> _setup(
  WidgetTester tester, {
  Widget Function(StorageSession session)? home,
  bool dev = true,
  bool enabled = false,
  String locale = 'de',
  Map<ValidationQuantity, ValidationState> state = ppgValidationState,
}) async {
  final session = (await tester.runAsync(() => FakeStorage().open(testKey)))!;
  await tester.runAsync(() async {
    await SettingsDeveloperModeStore(session.settings, _clock).set(dev);
    await MorningReminderSettings(enabled: enabled)
        .save(session.settings, at: _clock.now());
  });
  final scheduler = FakeReminderScheduler(granted: true);
  final controller = ReminderController(
    scheduler: scheduler,
    clock: _clock,
    validationState: state,
  );
  addTearDown(controller.dispose);
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ReminderScope(
      controller: controller,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale(locale),
        theme: RamuriTheme.light,
        home: Builder(
          builder: (context) {
            controller.texts = AppReminderTexts(
              AppLocalizations.of(context),
              MaterialLocalizations.of(context),
              use24h: true,
            );
            return home?.call(session) ??
                MorningTrendScreen(
                  session: session,
                  clock: _clock,
                  device: () async => (manufacturer: 'T', model: 'M'),
                );
          },
        ),
      ),
    ),
  );
  controller.attach(session);
  await tester.pumpAndSettle();
  return (session, scheduler, controller);
}

Future<void> _returnToApp(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump();
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpAndSettle();
}

void main() {
  Future<(StorageSession, FakeReminderScheduler, ReminderController)> onTrend(
    WidgetTester tester, {
    bool dev = true,
    bool enabled = false,
    Map<ValidationQuantity, ValidationState> state = ppgValidationState,
  }) => _setup(tester, dev: dev, enabled: enabled, state: state);

  testWidgets('Schalter auf Morgenwerte plant, Zeit wählbar, aus streicht', (
    tester,
  ) async {
    final (_, sched, _) = await onTrend(tester);
    expect(find.text('Aus'), findsOneWidget);
    await tester.tap(find.byKey(const Key('morning_reminder_switch')));
    await tester.pumpAndSettle();
    expect(find.text('Täglich um 06:30'), findsOneWidget);
    expect(sched.morningAt, DateTime(2026, 11, 15, 6, 30).toUtc());
    expect(sched.morningLabels?.channelName, 'Tagesmessung');
    await tester.tap(find.byKey(const Key('morning_reminder_switch')));
    await tester.pumpAndSettle();
    expect(sched.morningAt, isNull);
    expect(find.text('Aus'), findsOneWidget);
  });

  // Name der Messung (FR-0215): nur die Texte der Erinnerung ändern sich;
  // Kennung des Kanals und Zeitpunkt bleiben, die Texte tragen keine Werte
  // (SEC-0001).
  for (final (locale, title, body, toggle) in [
    (
      'de',
      'Tagesmessung',
      'Zeit für deine Tagesmessung.',
      'Erinnerung an die Tagesmessung',
    ),
    (
      'en',
      'Daily measurement',
      'Time for your daily measurement.',
      'Daily measurement reminder',
    ),
  ]) {
    testWidgets('eingeschaltet ($locale): Texte der Tagesmessung, Kanal und '
        'Zeitpunkt wie bisher', (tester) async {
      final (_, sched, c) = await _setup(tester, enabled: true, locale: locale);
      expect(c.morning.enabled, isTrue);
      expect(sched.morningAt, DateTime(2026, 11, 15, 6, 30).toUtc());
      final labels = sched.morningLabels!;
      expect(labels.title, title);
      expect(labels.body, body);
      expect(labels.channelName, title);
      for (final t in [labels.title, labels.body, labels.channelName]) {
        expect(t, isNot(matches(RegExp(r'[0-9]'))), reason: t);
      }
      expect(find.text(toggle), findsOneWidget);
      // Dieselbe Kennung wie vor der Umbenennung: Android benennt den
      // vorhandenen Kanal um, statt einen zweiten anzulegen.
      final kotlin = File(
        'android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/'
        'MorningReminder.kt',
      ).readAsStringSync();
      expect(
        RegExp(r'const val NOTIFICATION_CHANNEL_ID = "([^"]*)"')
            .firstMatch(kotlin)
            ?.group(1),
        'morning_reminders',
      );
    });
  }

  testWidgets('Berechtigung abgelehnt: Schalter bleibt aus', (tester) async {
    final (_, sched, c) = await onTrend(tester);
    sched.granted = false;
    await tester.tap(find.byKey(const Key('morning_reminder_switch')));
    await tester.pumpAndSettle();
    expect(sched.morningAt, isNull);
    expect(c.morningActive, isFalse);
    expect(find.byKey(const Key('morning_reminder_denied')), findsOneWidget);
  });

  testWidgets('Neuplanung beim Öffnen: eingeschaltet und erreichbar', (
    tester,
  ) async {
    final (_, sched, _) = await onTrend(tester, enabled: true);
    expect(sched.morningAt, DateTime(2026, 11, 15, 6, 30).toUtc());
    sched.morningAt = null; // vom System vergessen (Neustart)
    await _returnToApp(tester);
    expect(sched.morningAt, DateTime(2026, 11, 15, 6, 30).toUtc());
  });

  testWidgets('ohne Erreichbarkeit wird keine geplant', (tester) async {
    final (_, sched, _) = await onTrend(
      tester,
      dev: false,
      enabled: true,
      state: _notChecked,
    );
    await _returnToApp(tester);
    expect(sched.morningAt, isNull);
    expect(sched.morningScheduleCount, 0);
  });

  testWidgets('Standardstand (DEC-0079): ohne Entwicklermodus geplant', (
    tester,
  ) async {
    final (_, sched, _) = await onTrend(tester, dev: false, enabled: true);
    await _returnToApp(tester);
    expect(sched.morningAt, isNotNull);
  });

  testWidgets('Standardstand: Ausschalten des Entwicklermodus lässt die '
      'Erinnerung stehen', (tester) async {
    late SettingsDeveloperModeStore store;
    final (_, sched, _) = await _setup(
      tester,
      enabled: true,
      home: (session) {
        store = SettingsDeveloperModeStore(session.settings, _clock);
        return DeveloperSettingsScreen(developerMode: store);
      },
    );
    expect(sched.morningAt, isNotNull);
    await tester.dragUntilVisible(
      find.byType(Switch),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(store.read), isFalse);
    expect(sched.morningAt, isNotNull);
  });

  testWidgets('Ausschalten des Entwicklermodus streicht die Erinnerung '
      '(Stand nicht geprüft)', (tester) async {
    late SettingsDeveloperModeStore store;
    final (_, sched, _) = await _setup(
      tester,
      enabled: true,
      state: _notChecked,
      home: (session) {
        store = SettingsDeveloperModeStore(session.settings, _clock);
        return DeveloperSettingsScreen(developerMode: store);
      },
    );
    expect(sched.morningAt, isNotNull);
    // Entwicklereinstellungen: Schalter „Entwicklermodus“ aus.
    await tester.dragUntilVisible(
      find.byType(Switch),
      find.byType(ListView),
      const Offset(0, -200),
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(store.read), isFalse);
    expect(sched.morningAt, isNull);
  });

  testWidgets('„Alles löschen“ (cancelAll) streicht die Erinnerung', (
    tester,
  ) async {
    final (_, sched, c) = await onTrend(tester, enabled: true);
    expect(sched.morningAt, isNotNull);
    await tester.runAsync(c.cancelAll);
    expect(sched.morningAt, isNull);
    expect(c.morning.enabled, isFalse);
  });

  testWidgets('Tippen auf die Erinnerung öffnet die Morgenmessung', (
    tester,
  ) async {
    final (_, sched, c) = await onTrend(tester, enabled: true);
    var opened = 0;
    c.onOpenMorning = () => opened++;
    sched.launchTarget = 'other';
    await _returnToApp(tester);
    expect(opened, 0);
    sched.launchTarget = 'morning';
    await _returnToApp(tester);
    expect(opened, 1);
    await _returnToApp(tester);
    expect(opened, 1, reason: 'Anliegen wird mit dem Lesen gelöscht');
  });

  test('Boot-Pfad plant die Morgen-Erinnerung nicht (Kotlin-Quelle)', () {
    final dir = 'android/app/src/main/kotlin/io/github/brokoskokoli/ramuri';
    final receiver = File('$dir/TrainingReminderReceiver.kt')
        .readAsStringSync();
    // Der Zweig mit Neustart und Update ruft nur die Trainings-Erinnerungen.
    final bootArm = RegExp(
      r'ACTION_BOOT_COMPLETED,[^>]*?->\s*(\S+)',
      dotAll: true,
    ).firstMatch(receiver)!;
    expect(bootArm.group(0), isNot(contains('MorningReminder')));
    expect(bootArm.group(1), 'TrainingReminders.fire(context)');
    expect(
      RegExp(r'MorningReminder\.ACTION_FIRE\s*->').hasMatch(receiver),
      isTrue,
    );
    // Kein eigener Speicher: nichts für den Neustart abgelegt (SEC-0009).
    final morning = File('$dir/MorningReminder.kt').readAsStringSync();
    expect(morning, isNot(contains('getSharedPreferences')));
    expect(morning, isNot(contains('BOOT_COMPLETED')));
    expect(
      File('$dir/TrainingReminders.kt')
          .readAsStringSync()
          .contains('MorningReminder.fire'),
      isFalse,
    );
  });
}
