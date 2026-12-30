import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_harness.dart';

Future<void> _open(Device d, WidgetTester tester) async {
  await d.skipSetup(tester);
  await openOverview(tester);
  await tester.tap(find.byKey(const Key('overview_zones')));
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, List<String> v) async {
  for (var i = 0; i < v.length; i++) {
    await tester.enterText(find.byKey(Key('zone_bound_$i')), v[i]);
  }
}

void main() {
  // FR-0064: Erklärung der Zonen bei großer Schrift und mit Screenreader.
  testWidgets('Zonenerklärung bei großer Schrift und Screenreader erreichbar', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final d = Device();
    await d.start(tester, const Locale('de'));
    await _open(d, tester);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    final title = find.byKey(const Key('zones_guide_title'));
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Was bedeuten die Zonen?'), findsOneWidget);
    for (final key in [
      'zones_guide_intro',
      for (var i = 1; i <= 5; i++) 'zones_guide_$i',
      'zones_guide_talk',
      'zones_save',
      'zones_reset',
    ]) {
      final f = find.byKey(Key(key));
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      // Lange Absätze sind bei doppelter Schrift höher als der Bildschirm:
      // geprüft wird, dass ihr Anfang in den sichtbaren Bereich gescrollt ist.
      final top = tester.getRect(f).top;
      expect(top, inInclusiveRange(0, 640), reason: key);
      final text = tester.widgetList<Text>(
        find.descendant(of: f, matching: find.byType(Text), matchRoot: true),
      );
      for (final t in text) {
        expect(find.bySemanticsLabel(t.data!), findsWidgets, reason: key);
      }
    }
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  for (final (locale, approx, noDiagnosis, talk) in [
    (
      const Locale('de'),
      'Näherung',
      'keine Zone ist eine Diagnose',
      'Gesprächstest',
    ),
    (
      const Locale('en'),
      'approximation',
      'no zone is a diagnosis',
      'talk test',
    ),
  ]) {
    testWidgets('Zonen erklären, Grenzen speichern und zurücksetzen: $locale', (
      tester,
    ) async {
      final d = Device();
      await d.start(tester, locale);
      await _open(d, tester);
      expect(find.byKey(const Key('zones_guide_intro')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('zones_guide')));
      await tester.tap(find.byKey(const Key('zones_guide')));
      await tester.pumpAndSettle();
      String text(String key) =>
          tester.widget<Text>(find.byKey(Key(key))).data!;
      final intro = text('zones_guide_intro');
      expect(intro, contains(approx));
      expect(intro, contains(noDiagnosis));
      final names = locale.languageCode == 'de'
          ? ['Sehr leicht', 'Leicht', 'Moderat', 'Hoch', 'Sehr hoch']
          : ['Very light', 'Light', 'Moderate', 'High', 'Very high'];
      final example = locale.languageCode == 'de'
          ? 'Zum Beispiel'
          : 'For example';
      for (var i = 1; i <= 5; i++) {
        final line = text('zones_guide_$i');
        expect(line, startsWith('Zone $i · ${names[i - 1]}:'));
        expect(line, contains(example));
      }
      expect(text('zones_guide_talk'), contains(talk));
      await tester.ensureVisible(find.byKey(const Key('zone_bound_1')));
      await _enter(tester, ['40', '50', '60', '70', '80']);
      await tester.ensureVisible(find.byKey(const Key('zones_save')));
      await tester.tap(find.byKey(const Key('zones_save')));
      await tester.pumpAndSettle();
      expect(
        await d.session.settings.get(SettingKeys.reserveZoneBounds),
        '40,50,60,70,80,100',
      );
      await tester.ensureVisible(find.byKey(const Key('zones_reset')));
      await tester.tap(find.byKey(const Key('zones_reset')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('zone_bound_0')))
            .controller!
            .text,
        '50',
      );
      expect(
        await d.session.settings.get(SettingKeys.reserveZoneBounds),
        '50,60,70,80,90,100',
      );
    });
  }

  testWidgets('Zoneneditor: Standard, Näherungshinweis, speichern (FR-0061)', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await _open(d, tester);
    expect(find.textContaining('Näherung'), findsOneWidget);
    expect(find.textContaining('keine gemessenen Schwellen'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('zone_bound_1')))
          .controller!
          .text,
      '60',
    );

    await _enter(tester, ['40', '50', '60', '70', '80']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(
      await d.session.settings.get(SettingKeys.reserveZoneBounds),
      '40,50,60,70,80,100',
    );
    expect(find.byKey(const Key('zones_error')), findsNothing);
  });

  testWidgets('Zoneneditor: Obergrenze Zone 5 fest 100, nicht editierbar', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await _open(d, tester);
    final upper = tester.widget<TextField>(
      find.byKey(const Key('zone_bound_5')),
    );
    expect(upper.enabled, isFalse);
    expect(upper.controller!.text, '100');
    await _enter(tester, ['0', '60', '70', '80', '90']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(
      await d.session.settings.get(SettingKeys.reserveZoneBounds),
      '0,60,70,80,90,100',
    );
  });

  testWidgets('Zoneneditor: ungültig wird gemeldet und nicht gespeichert', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('en'));
    await _open(d, tester);

    await _enter(tester, ['50', '70', '60', '80', '90']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Limit 3 must be greater'), findsOneWidget);
    expect(await d.session.settings.get(SettingKeys.reserveZoneBounds), isNull);

    await _enter(tester, ['50', '60', '70', '80', '101']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Limit 5: only 0 to 100'), findsOneWidget);

    // Grenze 5 nicht über Grenze 4: aufsteigend verletzt, nicht "unter 100 %".
    await _enter(tester, ['50', '60', '70', '80', '75']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Limit 5 must be greater'), findsOneWidget);
    expect(find.textContaining('below 100'), findsNothing);

    await _enter(tester, ['50', '60', '70', '80', '100']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Limit 5 must be below 100'), findsOneWidget);
    expect(find.textContaining('Limit 6'), findsNothing);

    await _enter(tester, ['50', '60', '', '80', '90']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Limit 3: please enter a whole number'),
      findsOneWidget,
    );
    expect(await d.session.settings.get(SettingKeys.reserveZoneBounds), isNull);
  });

  testWidgets('Zoneneditor: Zurücksetzen und gespeicherte Werte beim Öffnen', (
    tester,
  ) async {
    final d = Device();
    await d.start(tester, const Locale('de'));
    await _open(d, tester);
    await _enter(tester, ['40', '50', '60', '70', '80']);
    await tester.tap(find.byKey(const Key('zones_save')));
    await tester.pumpAndSettle();

    // Seite neu öffnen: gespeicherte Werte stehen drin.
    await tester.tap(find.byTooltip('Zurück'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('overview_zones')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('zone_bound_0')))
          .controller!
          .text,
      '40',
    );

    await tester.tap(find.byKey(const Key('zones_reset')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('zone_bound_0')))
          .controller!
          .text,
      '50',
    );
    expect(
      await d.session.settings.get(SettingKeys.reserveZoneBounds),
      '50,60,70,80,90,100',
    );
  });
}
