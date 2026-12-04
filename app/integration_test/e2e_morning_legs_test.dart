// E2E: Morgenfrage „Beine“ auf „Heute“ (FR-0225, PAR-243). Mit Plan steht die
// Karte zu jeder Uhrzeit; eine Stufe wird gespeichert, dieselbe Stufe erneut
// loescht sie, „Beschwerden melden“ oeffnet den Ablauf des Warnsignals
// (FR-0203) und wird abgebrochen, nach einem Neustart der App steht die
// Angabe von heute noch. Zweiter Fall (PAR-244): feste Planlage mit
// Intervallen heute; bei „adaptiv“ macht Angabe 5 daraus einen lockeren Lauf
// mit Begruendung im Plan, Angabe 3 holt die harte Einheit zurueck; bei „fix“
// zeigt Angabe 5 nur den Hinweis mit „Locker laufen“, der Plan bleibt. Am Ende
// werden Angabe, Modus und Einheiten wiederhergestellt.
// Gepruft wird gegen den Speicher und sichtbare Keys.
// Laeuft in der Sammlung (all_test.dart). Synthetische Daten, Ausgabe nur
// Zaehler.
import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/l10n/app_localizations.dart';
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
  final today = calendarDay(_clock.now());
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

/// Schreibt eine Fassung, in der die Einheit von heute [kind] ist (bzw. die
/// Einheiten [units] ab heute, wenn gesetzt); sonst wie die letzte Fassung.
/// Fehlt heute eine Einheit, wird bei [kind] eine eingefuegt.
/// Ergebnis: die Einheiten ab heute vor dem Schreiben (zum Wiederherstellen).
Future<List<PlanUnit>> _writeToday(
  StorageSession s, {
  PlanUnitKind? kind,
  List<PlanUnit>? units,
}) async {
  final plans = (s as PlanStorage).plans;
  final last = (await plans.history()).last;
  final all = await plans.unitsBetween(
    planDay(last.inputs.anchor),
    planFarFuture,
  );
  final today = _today();
  final fromToday = [
    for (final u in all)
      if (!u.day.isBefore(today)) u,
  ];
  final base = [...(units ?? fromToday)];
  // Ist heute kein Lauftag (Lauftage des Ziels), gibt es keine Einheit von
  // heute: dann eine einfuegen, Phase und Woche von der naechsten Einheit.
  if (kind != null && !base.any((u) => u.day == today)) {
    final ref = fromToday.isNotEmpty ? fromToday.first : all.last;
    base
      ..add(
        PlanUnit(
          day: today,
          kind: kind,
          phase: ref.phase,
          weekIndex: ref.weekIndex,
          minutes: 45,
          segments: const [],
        ),
      )
      ..sort((a, b) => a.day.compareTo(b.day));
  }
  await plans.writeVersion(
    PlanVersionDraft(
      createdAt: _clock.now(),
      validFrom: today,
      trigger: last.trigger,
      reason: last.reason,
      version: last.version,
      inputs: last.inputs,
      summary: last.summary,
      units: [
        for (final u in base)
          if (kind != null && u.day == today)
            // Offen und nicht festgehalten, damit die Lockerung greifen darf.
            PlanUnit(
              day: u.day,
              kind: kind,
              phase: u.phase,
              weekIndex: u.weekIndex,
              minutes: u.minutes,
              segments: u.segments,
            )
          else
            PlanUnit(
              day: u.day,
              kind: u.kind,
              phase: u.phase,
              weekIndex: u.weekIndex,
              minutes: u.minutes,
              segments: u.segments,
              pinned: u.pinned,
              fixed: u.fixed,
            ),
      ],
      readState: planUnitsFingerprint(all),
    ),
  );
  return fromToday;
}

Future<PlanUnit?> _unitToday(WidgetTester t, StorageSession s) =>
    t.runAsync<PlanUnit?>(() => (s as PlanStorage).plans.unitOn(_today()));

/// Wartet, bis die Einheit von heute [ok] erfuellt (Pruefung laeuft nach dem
/// Tippen im Hintergrund).
Future<void> _waitUnit(
  WidgetTester t,
  StorageSession s,
  bool Function(PlanUnit u) ok,
  String what,
) async {
  final end = DateTime.now().add(const Duration(seconds: 40));
  while (true) {
    final u = await _unitToday(t, s);
    if (u != null && ok(u)) return;
    if (DateTime.now().isAfter(end)) fail('nach 40 s nicht erreicht: $what');
    await pumpFor(t, const Duration(milliseconds: 200));
  }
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

  testWidgets(
    'Morgenfrage Beine wirkt auf den Plan: adaptiv lockert bei 5, 3 holt '
    'die harte Einheit zurueck, fix zeigt bei 5 nur den Hinweis',
    (t) async {
      step('LEGSPLAN start');
      final w = buildWorld();
      await startApp(t, w);
      await setupIfShown(t);
      final s = await session(t, w);
      await _ensurePlan(t, s);
      final store = SettingsPlanAdaptationStore(s.settings);
      final mode = (await t.runAsync(store.read))!;
      await t.runAsync(
        () =>
            (s as LegFeelingStorage).legFeelings.setLegFeeling(_today(), null),
      );
      // Feste Planlage: heute Intervalle, offen; Modus „adaptiv“.
      final original = (await t.runAsync(
        () => _writeToday(s, kind: PlanUnitKind.intervals),
      ))!;
      await t.runAsync(
        () => store.set(PlanAdaptationMode.adaptive, at: _clock.now()),
      );
      final w1 = buildWorld();
      await startApp(t, w1);
      await setupIfShown(t);
      final s1 = await session(t, w1);
      await waitFor(t, () => has('home_legs_card'), 'Karte home_legs_card');
      expect((await _unitToday(t, s1))!.kind, PlanUnitKind.intervals);

      step('LEGSPLAN adaptiv_5');
      await tapKey(t, 'home_legs_level_5');
      await _waitUnit(
        t,
        s1,
        (u) => u.kind == PlanUnitKind.easy,
        'lockerer Lauf nach Angabe 5',
      );
      final h = await t.runAsync(() => (s1 as PlanStorage).plans.history());
      expect(h!.last.reason, planReasonLegFeeling);
      await tapKey(t, 'home_plan');
      await waitFor(t, () => has('plan_change_reason'), 'Begruendung im Plan');
      final l = AppLocalizations.of(
        t.element(find.byKey(const Key('plan_change_reason'))),
      );
      expect(txt('plan_change_reason'), contains(l.planAdaptReasonLegFeeling));
      log('LEGSPLAN gelockert');

      step('LEGSPLAN adaptiv_3');
      await tapKey(t, 'home_today');
      await waitFor(t, () => has('home_legs_card'), 'Karte home_legs_card');
      await tapKey(t, 'home_legs_level_3');
      await waitFor(t, () => _shownSelected(3), 'home_legs_level_3 gewaehlt');
      await _waitUnit(
        t,
        s1,
        (u) => u.kind == PlanUnitKind.intervals,
        'harte Einheit nach Angabe 3',
      );

      step('LEGSPLAN fix_5');
      await t.runAsync(
        () => store.set(PlanAdaptationMode.fixed, at: _clock.now()),
      );
      final versions = (await t.runAsync(
        () => (s1 as PlanStorage).plans.history(),
      ))!.length;
      await tapKey(t, 'home_legs_level_5');
      await waitFor(t, () => _shownSelected(5), 'home_legs_level_5 gewaehlt');
      await waitFor(
        t,
        () => has('home_recovery_easy'),
        'Hinweis mit home_recovery_easy',
      );
      expect(
        txt('home_recovery_text'),
        l.recoveryLegFeelingMuchWorse,
        reason: 'Text Stufe 5, fix',
      );
      expect((await _unitToday(t, s1))!.kind, PlanUnitKind.intervals);
      expect(
        (await t.runAsync(() => (s1 as PlanStorage).plans.history()))!,
        hasLength(versions),
        reason: 'fix schreibt keine Fassung',
      );
      log('LEGSPLAN fix_hinweis');

      // Aufraeumen: Angabe loeschen, Modus und Einheiten wiederherstellen.
      await tapKey(t, 'home_legs_level_5');
      await waitFor(t, _noneSelected, 'home_legs_level_5 nicht mehr gewaehlt');
      await t.runAsync(() => store.set(mode, at: _clock.now()));
      await t.runAsync(() => _writeToday(s1, units: original));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
