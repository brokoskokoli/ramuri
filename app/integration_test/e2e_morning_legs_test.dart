// E2E: Morgenfrage „Beine“ auf „Heute“ (FR-0225, PAR-243). Mit Plan steht die
// Karte zu jeder Uhrzeit; eine Stufe wird gespeichert, dieselbe Stufe erneut
// loescht sie, „Beschwerden melden“ oeffnet den Ablauf des Warnsignals
// (FR-0203) und wird abgebrochen, nach einem Neustart der App steht die
// Angabe von heute noch. Gepruft wird gegen den Speicher und sichtbare Keys.
// Laeuft in der Sammlung (all_test.dart). Synthetische Daten, Ausgabe nur
// Zaehler.
import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/system_clock.dart';

import 'support/e2e_support.dart';

const _clock = SystemClock();

/// Ortstag der Systemuhr, wie ihn die Karte beim Tippen nimmt.
DateTime _today() => localCalendarDay(_clock.now(), _clock);

/// Stufe [level] ist auf der Karte als gewaehlt dargestellt.
bool _shownSelected(int level) => find
    .descendant(
      of: find.byKey(Key('home_legs_level_$level')),
      matching: find.byType(FilledButton),
    )
    .evaluate()
    .isNotEmpty;

/// Keine Stufe ist als gewaehlt dargestellt.
bool _noneSelected() => find
    .descendant(
      of: find.byKey(const Key('home_legs_card')),
      matching: find.byType(FilledButton),
    )
    .evaluate()
    .isEmpty;

Future<LegFeeling?> _stored(WidgetTester t, StorageSession s) async =>
    t.runAsync<LegFeeling?>(
      () => (s as LegFeelingStorage).legFeelings.legFeeling(_today()),
    );

/// Ziel anlegen, falls keins da ist (wie im Warnsignal-Test von
/// e2e_plan_test.dart); ohne Plan steht die Karte nicht.
Future<void> _ensurePlan(WidgetTester t, StorageSession s) async {
  if (await t.runAsync(() => (s as GoalStorage).goals.goal()) != null) return;
  final c = PlanController(session: s, clock: _clock);
  final today = calendarDay(_clock.now(), _clock);
  await t.runAsync(
    () => c.saveGoal(
      TrainingGoal(
        type: GoalType.distance,
        distance: GoalDistance.tenKilometers,
        targetDate: today.add(const Duration(days: 140)),
        runDays: const {2, 4, 6},
        maxSessionSeconds: 7200,
        weeklyCapSeconds: 240 * 60.0,
        createdAt: today,
        hardSessionEnabled: false,
        canRun30: ContinuousRun30.yes,
      ),
    ),
  );
  c.dispose();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Morgenfrage Beine: waehlen, loeschen, melden, Neustart', (
    t,
  ) async {
    step('LEGS start');
    final w = buildWorld();
    await startApp(t, w);
    await setupIfShown(t);
    final s = await session(t, w);
    expect(
      await t.runAsync(() => (s as WarningStorage).warning.read()),
      isNull,
      reason: 'Test erwartet kein aktives Warnsignal',
    );
    await _ensurePlan(t, s);
    // Frischer Stand fuer heute (ein frueherer Lauf kann eine Angabe haben).
    await t.runAsync(
      () => (s as LegFeelingStorage).legFeelings.setLegFeeling(_today(), null),
    );
    // Neu starten, damit „Heute“ Plan und Stand sicher neu laedt.
    final w1 = buildWorld();
    await startApp(t, w1);
    await setupIfShown(t);
    final s1 = await session(t, w1);
    await waitFor(t, () => has('home_legs_card'), 'Karte home_legs_card');
    expect(_noneSelected(), isTrue, reason: 'ohne Angabe von heute');

    step('LEGS waehlen');
    await tapKey(t, 'home_legs_level_4');
    await waitFor(t, () => _shownSelected(4), 'home_legs_level_4 gewaehlt');
    expect(await _stored(t, s1), LegFeeling.worse);
    log('LEGS gespeichert level=4');

    step('LEGS loeschen');
    await tapKey(t, 'home_legs_level_4');
    await waitFor(t, _noneSelected, 'home_legs_level_4 nicht mehr gewaehlt');
    expect(await _stored(t, s1), isNull, reason: 'gleiche Stufe loescht');

    step('LEGS melden_abbrechen');
    await tapKey(t, 'home_legs_report');
    await waitFor(t, () => has('plan_warning_dialog'), 'Rueckfrage Melden');
    await tapDialog(t, 'plan_warning_cancel');
    // Abbrechen aendert nichts; Wirkung: die Karte ist wieder bedienbar.
    await waitFor(
      t,
      () => hittable(t, find.byKey(const Key('home_legs_report'))),
      'home_legs_report bedienbar nach plan_warning_cancel',
    );
    expect(find.byType(ErrorWidget), findsNothing);
    expect(
      await t.runAsync(() => (s1 as WarningStorage).warning.read()),
      isNull,
      reason: 'Abbrechen meldet kein Warnsignal',
    );
    expect(has('home_legs_card'), isTrue);

    step('LEGS neustart');
    await tapKey(t, 'home_legs_level_2');
    await waitFor(t, () => _shownSelected(2), 'home_legs_level_2 gewaehlt');
    expect(await _stored(t, s1), LegFeeling.better);
    final w2 = buildWorld();
    await startApp(t, w2);
    await setupIfShown(t);
    final s2 = await session(t, w2);
    await waitFor(t, () => has('home_legs_card'), 'Karte nach Neustart');
    await waitFor(
      t,
      () => _shownSelected(2),
      'home_legs_level_2 nach Neustart gewaehlt',
    );
    expect(await _stored(t, s2), LegFeeling.better);
    log('LEGS neustart level=2');

    // Aufraeumen: gleiche Stufe erneut loescht die Angabe.
    await tapKey(t, 'home_legs_level_2');
    await waitFor(t, _noneSelected, 'home_legs_level_2 nicht mehr gewaehlt');
    expect(await _stored(t, s2), isNull);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
