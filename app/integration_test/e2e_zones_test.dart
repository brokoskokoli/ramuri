import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Pulszonen erklären und Einstellungen speichern', (t) async {
    final w = buildWorld();
    await startApp(t, w);
    await setupIfShown(t);
    final s = await session(t, w);
    final previous = await t.runAsync(
      () => ReserveZoneSettings.load(s.settings),
    );
    addTearDown(() async {
      await t.runAsync(
        () => ReserveZoneSettings.save(
          s.settings,
          previous!,
          at: w.deps.clock.now(),
        ),
      );
    });
    await t.runAsync(
      () => ReserveZoneSettings.reset(s.settings, at: w.deps.clock.now()),
    );
    step('ZONES start');
    await tapKey(t, 'home_overview');
    await tapKey(t, 'overview_zones');
    step('ZONES erklaerung');
    await tapKey(t, 'zones_guide_title');
    expect(has('zones_guide_intro'), isTrue);
    for (var i = 1; i <= 5; i++) {
      expect(has('zones_guide_$i'), isTrue);
    }
    expect(has('zones_guide_talk'), isTrue);
    await tapKey(t, 'zones_guide_title');
    step('ZONES speichern');
    final bound = find.byKey(const Key('zone_bound_1'));
    await t.ensureVisible(bound);
    await t.enterText(bound, '61');
    FocusManager.instance.primaryFocus?.unfocus();
    await tapKey(t, 'zones_save');
    expect(
      await t.runAsync(() => s.settings.get(SettingKeys.reserveZoneBounds)),
      '50,61,70,80,90,100',
    );
    await pumpFor(t, const Duration(milliseconds: 300));
  });
}
