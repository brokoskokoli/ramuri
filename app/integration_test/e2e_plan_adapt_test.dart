// E2E: Plananpassung an Erholung (FR-0157, FR-0158, FR-0216, PAR-173) in der
// echten App mit echtem Speicher. Ziel und Plan, Morgenmessungen (Kamera, mit
// Schlafangabe am Messtag) und Entwicklermodus werden direkt in den Speicher
// geschrieben; die feste Uhr steht um 09:00 Ortszeit am Tag der ersten harten
// Einheit des Plans, der Wert dieses Tages liegt im Band "Erholung empfohlen".
// Szenarien in Reihenfolge, jedes baut auf dem Stand des vorigen auf:
//  1 "fix" (Vorgabe): Plan bleibt, unter der Karte "Erholung" steht die
//    Empfehlung mit "Locker laufen"; Abbrechen im Dialog laesst den Plan
//  2 Wechsel auf "adaptiv" im Plan: die harte Einheit von heute wird locker
//    (Fassung feedback, Grund readiness), "Heute" zeigt "Plan angepasst" statt
//    der Empfehlung
//  3 zurueck auf "fix": die Einheit kehrt zurueck (Grund adaptationFixed),
//    die Empfehlung steht wieder da
// Vorher, eigener Fall ohne Morgenmessungen (FR-0224, PAR-241): Nachtrag
// "Kraft Beine/Hüfte", "mittel", gestern ueber den Verlauf; "adaptiv" lockert
// die harte Einheit von heute mit Begruendung, "fix" stellt sie her und
// "Heute" zeigt Text 1 mit "Locker laufen", Loeschen nimmt den Hinweis weg.
// Danach eigener Fall Morgenfrage "Beine" (FR-0225, PAR-244): bei "adaptiv"
// macht Angabe 5 die harte Einheit von heute locker (Grund legFeeling,
// Begruendung im Plan), Angabe 3 holt sie zurueck; bei "fix" zeigt Angabe 5
// nur den Hinweis mit "Locker laufen", der Plan bleibt; Angabe wird geloescht.
// Ausgabe: Zeilen "E2E_<zeit> ...", synthetische Werte. Marker "SHOT <name>".
import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/intl.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/system_clock.dart';

import 'support/e2e_support.dart';

/// Uhr mit festem "jetzt", Versatz der Systemzeitzone (Emulator).
class _FixedClock implements Clock {
  _FixedClock(this.at);
  final DateTime at;
  final _sw = Stopwatch()..start();
  @override
  DateTime now() => at;
  @override
  Duration monotonic() => _sw.elapsed;
  @override
  Duration utcOffsetAt(DateTime t) => const SystemClock().utcOffsetAt(t);
}

DateTime _today(Clock c) {
  final n = c.now();
  final l = n.toUtc().add(c.utcOffsetAt(n));
  return DateTime(l.year, l.month, l.day);
}

/// Lokale Zeit am Tag [d] plus [days] Tage, in UTC.
DateTime _at(DateTime d, int days, int h, [int min = 0]) =>
    DateTime(d.year, d.month, d.day + days, h, min).toUtc();

/// Ortstag [d] als Plantag (UTC-Mitternacht).
DateTime _planDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);

TrainingGoal _goal(DateTime created) => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: DateTime.utc(created.year + 1, created.month, 1),
  runDays: const {2, 4, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: created,
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.yes,
);

/// Kamera-Morgenmessung am Tag [day] relativ zu [d] (0 = Messtag): Ruhepuls
/// und RMSSD im Normalbereich, am Messtag auffaellig und mit kurzer Nacht.
MorningMeasurement _morning(DateTime d, int day) => MorningMeasurement(
  measuredAt: _at(d, day, 7),
  utcOffset: DateTime(d.year, d.month, d.day + day, 7).timeZoneOffset,
  posture: RestingPosture.lying,
  deviceManufacturer: 'E2E',
  deviceModel: 'AVD',
  method: 'ppg',
  methodVersion: 1,
  quality: PpgQuality.good,
  restingHrBpm: day == 0 ? 66.0 : 56.0 + (day.abs() % 4),
  rmssdMs: day == 0 ? 30.0 : 44.0 + (day.abs() % 5) * 2,
  timingNoiseMs: 5,
  cameraIntervalsMs: const [],
  beforeValidation: false,
  outsideWindow: false,
  sleepBand: day == 0 ? SleepBand.under5 : null,
);

/// Ziel und Plan ab [today] (Ortstag); Ergebnis: Tag der ersten harten
/// Einheit ab heute (Ortstag), die [accept] erfuellt.
Future<DateTime> _seedPlan(
  StorageSession s,
  DateTime today, {
  bool Function(DateTime day) accept = _any,
}) async {
  final day = _planDay(today);
  final goal = _goal(day);
  await (s as GoalStorage).goals.save(goal, today: day);
  final plans = (s as PlanStorage).plans;
  await recalculatePlan(
    plans: plans,
    settings: s.settings,
    trigger: PlanTrigger.create,
    today: day,
    now: DateTime.now().toUtc(),
    inputs: PlanInputs.forNewGoal(goal, day).copyWith(startWeeklyMinutes: 180),
    warning: (s as WarningStorage).warning,
  );
  for (var n = 0; n < 28; n++) {
    final u = await plans.unitOn(day.add(Duration(days: n)));
    final local = DateTime(today.year, today.month, today.day + n);
    if (u != null && u.isHard && recoveryEasable(u) && accept(local)) {
      return local;
    }
  }
  fail('keine harte Einheit in vier Wochen');
}

bool _any(DateTime _) => true;

/// Wartet, bis die Einheit am Ortstag [d] [ok] erfuellt (die Pruefung laeuft
/// nach dem Tippen im Hintergrund).
Future<void> _waitKind(
  WidgetTester t,
  StorageSession s,
  DateTime d,
  bool Function(PlanUnit u) ok,
  String what,
) async {
  final end = DateTime.now().add(const Duration(seconds: 40));
  while (true) {
    final u = await _unit(t, s, d);
    if (u != null && ok(u)) return;
    if (DateTime.now().isAfter(end)) fail('nach 40 s nicht erreicht: $what');
    await pumpFor(t, const Duration(milliseconds: 200));
  }
}

/// Stufe [level] der Morgenfrage "Beine" ist als gewaehlt dargestellt.
bool _legsSelected(int level) => find
    .descendant(
      of: find.byKey(Key('home_legs_level_$level')),
      matching: find.byType(FilledButton),
    )
    .evaluate()
    .isNotEmpty;

/// Keine Stufe der Morgenfrage "Beine" ist als gewaehlt dargestellt.
bool _legsNoneSelected() => find
    .descendant(
      of: find.byKey(const Key('home_legs_card')),
      matching: find.byType(FilledButton),
    )
    .evaluate()
    .isEmpty;

Future<PlanUnit?> _unit(WidgetTester t, StorageSession s, DateTime d) =>
    t.runAsync<PlanUnit?>(() => (s as PlanStorage).plans.unitOn(_planDay(d)));

Future<List<PlanVersionRecord>> _history(WidgetTester t, StorageSession s) =>
    t.runAsync(() => (s as PlanStorage).plans.history()).then((h) => h!);

Future<PlanAdaptationMode?> _mode(WidgetTester t, StorageSession s) =>
    t.runAsync(() => SettingsPlanAdaptationStore(s.settings).read());

/// "Heute" mit Karte "Erholung" (Import und Erholung geladen).
Future<void> _onHome(WidgetTester t) async {
  await waitFor(t, () => has('home_overview'), 'Heute');
  await waitFor(t, () => has('readiness_card'), 'Karte Erholung');
}

/// Plan-Tab, Schalter in den gebauten Bereich holen und [key] tippen.
/// "Heute" ist eine Liste, die nur die sichtbaren Karten baut: nach dem Tipp
/// auf die Morgenfrage (unten) liegt die Hinweiskarte oben ausserhalb und
/// fehlt im Baum. Darum vor der Pruefung an den Anfang der Liste springen.
Finder _homeList() => find.descendant(
  of: find.byKey(const Key('home_screen')),
  matching: find.byType(Scrollable),
);

/// Gegenstueck zu [_homeToTop]: zur Morgenfrage unten scrollen, bis [key]
/// gebaut ist.
Future<void> _homeScrollTo(WidgetTester t, String key) => t.scrollUntilVisible(
  find.byKey(Key(key)),
  300,
  scrollable: _homeList().first,
);

Future<void> _homeToTop(WidgetTester t) async {
  final list = _homeList();
  await waitFor(t, () => list.evaluate().isNotEmpty, 'Liste von Heute');
  t.state<ScrollableState>(list.first).position.jumpTo(0);
  await pumpFor(t, const Duration(milliseconds: 300));
}

/// Wartet, bis die Morgenfrage "Beine" gebaut ist. Sie steht unter den
/// Karten von "Heute" (darunter die Karte der Tagesmessung, die ohne
/// Entwicklermodus erscheint) und liegt oft ausserhalb des gebauten Bereichs:
/// von oben schrittweise nach unten scrollen, bis sie im Baum ist.
Future<void> _waitLegsCard(WidgetTester t) async {
  final end = DateTime.now().add(const Duration(seconds: 40));
  while (true) {
    await _homeToTop(t);
    final pos = t.state<ScrollableState>(_homeList().first).position;
    while (!has('home_legs_card') && pos.pixels < pos.maxScrollExtent) {
      pos.jumpTo((pos.pixels + 300).clamp(0, pos.maxScrollExtent).toDouble());
      await pumpFor(t, const Duration(milliseconds: 200));
    }
    if (has('home_legs_card')) return;
    if (DateTime.now().isAfter(end)) {
      fail('nach 40 s nicht erreicht: Karte home_legs_card');
    }
    await pumpFor(t, const Duration(milliseconds: 500));
  }
}

Future<void> _switchTo(WidgetTester t, String key) async {
  await tapKey(t, 'home_plan');
  await waitFor(t, () => has('plan_list'), 'Plan offen');
  await t.scrollUntilVisible(
    find.byKey(Key(key)),
    300,
    scrollable: find
        .descendant(
          of: find.byKey(const Key('plan_list')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tapKey(t, key);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Beintraining gestern: adaptiv lockert mit Begruendung, fix zeigt den '
    'Hinweis, Loeschen nimmt ihn weg',
    reportingFailures((t) async {
      step('PLANLEGS L0 start');
      final w = buildWorld();
      await startApp(t, w);
      await setupIfShown(t);
      final s = await session(t, w);
      await t.pumpWidget(const SizedBox());
      await pumpFor(t, const Duration(seconds: 1));
      final today = _today(w.deps.clock);
      // "Gestern" muss im Monat der Datumswahl liegen: kein Monatserster.
      final d = (await t.runAsync(
        () => _seedPlan(s, today, accept: (day) => day.day > 1),
      ))!;
      final clock = _FixedClock(_at(d, 0, 9));
      log('L0 harter_tag=${_planDay(d).toIso8601String().substring(0, 10)}');
      await t.runAsync(
        () => s.settings.set(
          planLastCheckDayKey,
          isoDay(_planDay(d)),
          at: clock.now(),
        ),
      );
      final hard = (await _unit(t, s, d))!;
      expect(hard.isHard, isTrue, reason: 'L0 harte Einheit heute');

      step('PLANLEGS L1 adaptiv');
      final w1 = buildWorld(clock: clock);
      await startApp(t, w1);
      await waitFor(t, () => has('home_overview'), 'Heute');
      await _switchTo(t, 'plan_adapt_adaptive');
      final end1 = DateTime.now().add(const Duration(seconds: 40));
      while (await _mode(t, s) != PlanAdaptationMode.adaptive) {
        if (DateTime.now().isAfter(end1)) {
          fail('nach 40 s nicht erreicht: Modus adaptiv');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      expect(
        (await _unit(t, s, d))!.isHard,
        isTrue,
        reason: 'L1 ohne Nachtrag bleibt die Einheit hart',
      );

      step('PLANLEGS L2 nachtrag_gestern');
      await tapKey(t, 'home_history');
      await waitFor(t, () => has('manual_add'), 'Verlauf mit manual_add');
      await tapKey(t, 'manual_add');
      await waitFor(t, () => has('manual_date'), 'Nachtrag offen');
      await tapKey(t, 'manual_date');
      final yesterday = DateTime(d.year, d.month, d.day - 1);
      final dayCell = find.text('${yesterday.day}');
      await waitFor(t, () => dayCell.evaluate().isNotEmpty, 'Datumswahl offen');
      await t.tap(dayCell.last);
      await pumpFor(t, const Duration(milliseconds: 500));
      await t.tap(find.text('OK').last);
      await waitFor(
        t,
        () => find.text('OK').evaluate().isEmpty,
        'Datumswahl geschlossen',
      );
      await tapKey(t, 'manual_kind_strength_legs');
      await waitFor(
        t,
        () => has('manual_leg_level_moderate'),
        'Stufe sichtbar',
      );
      await tapKey(t, 'manual_leg_level_moderate');
      final minutes = find.byKey(const Key('manual_minutes'));
      await t.ensureVisible(minutes);
      await t.enterText(minutes, '45');
      FocusManager.instance.primaryFocus?.unfocus();
      await waitKeyboardClosed(t, 'manual_rpe_7');
      await tapKey(t, 'manual_rpe_7');
      await tapKey(t, 'manual_save');
      await waitFor(t, () => !has('manual_save'), 'Nachtrag gespeichert');
      final stored = (await t.runAsync(() => s.manualTrainings.list()))!;
      expect(stored, hasLength(1), reason: 'L2 ein Nachtrag');
      final id = stored.single.id;
      expect(stored.single.training.kind, ManualTrainingKind.strengthLegs);
      expect(stored.single.training.legLevel, LegTrainingLevel.moderate);
      final end2 = DateTime.now().add(const Duration(seconds: 40));
      while ((await _unit(t, s, d))!.isHard) {
        if (DateTime.now().isAfter(end2)) {
          fail('nach 40 s nicht erreicht: Einheit locker nach Beintraining');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      final h2 = await _history(t, s);
      expect(h2.last.reason, planReasonLegTraining, reason: 'L2 Grund');
      expect(
        (await _unit(t, s, d))!.kind,
        PlanUnitKind.easy,
        reason: 'L2 lockerer Lauf heute',
      );
      await tapKey(t, 'home_plan');
      await waitFor(t, () => has('plan_change_reason'), 'Begruendung im Plan');
      final l = AppLocalizations.of(
        t.element(find.byKey(const Key('plan_change_reason'))),
      );
      final format = DateFormat.MMMEd(l.localeName);
      final reason = l.planAdaptReasonLegTraining(
        LegTrainingLevel.moderate.name,
        format.format(_planDay(yesterday)),
        format.format(_planDay(d)),
      );
      log('L2 grund=${txt('plan_change_reason')}');
      expect(txt('plan_change_reason'), contains(reason));
      await shot(t, 'l2_plan');

      step('PLANLEGS L3 fix_hinweis');
      await _switchTo(t, 'plan_adapt_fixed');
      final end3 = DateTime.now().add(const Duration(seconds: 40));
      while (!(await _unit(t, s, d))!.isHard) {
        if (DateTime.now().isAfter(end3)) {
          fail('nach 40 s nicht erreicht: Einheit zurueck nach fix');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'L3 urspruengliche Art',
      );
      await tapKey(t, 'home_today');
      await waitFor(t, () => has('home_recovery_text'), 'Hinweis auf Heute');
      log('L3 hinweis=${txt('home_recovery_text')}');
      expect(
        txt('home_recovery_text'),
        startsWith(l.recoveryLegTraining(1, LegTrainingLevel.moderate.name)),
        reason: 'L3 Text 1',
      );
      expect(has('home_recovery_easy'), isTrue, reason: 'L3 Locker laufen');
      await shot(t, 'l3_heute');

      step('PLANLEGS L4 loeschen');
      await tapKey(t, 'home_history');
      await waitFor(
        t,
        () => has('manual_delete_$id'),
        'Zeile manual_delete_$id',
      );
      await tapKey(t, 'manual_delete_$id');
      await waitFor(t, () => has('manual_delete_confirm'), 'Rueckfrage');
      await tapDialog(t, 'manual_delete_confirm');
      await waitFor(t, () => !has('manual_training_$id'), 'Zeile entfernt');
      await tapKey(t, 'home_today');
      await waitFor(t, () => has('home_overview'), 'Heute');
      await waitFor(
        t,
        () => !has('home_recovery_easy'),
        'kein Hinweis nach Loeschen',
      );
      if (has('home_recovery_text')) {
        expect(
          txt('home_recovery_text'),
          isNot(
            startsWith(
              l.recoveryLegTraining(1, LegTrainingLevel.moderate.name),
            ),
          ),
          reason: 'L4 kein Beintrainingshinweis',
        );
      }
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'L4 harte Einheit bleibt',
      );
      // Karte "Plan angepasst" als gesehen bestaetigen: der folgende Fall
      // beginnt ohne offene Karte.
      await waitFor(t, () => has('plan_change_seen'), 'Karte Plan angepasst');
      await tapKey(t, 'plan_change_seen');
      await waitFor(
        t,
        () => !has('plan_change_card'),
        'Karte nach plan_change_seen weg',
      );
      log('L4 ok');
    }),
  );

  testWidgets(
    'Morgenfrage Beine: adaptiv lockert bei 5 mit Begruendung, 3 holt die '
    'harte Einheit zurueck, fix zeigt bei 5 nur den Hinweis',
    reportingFailures((t) async {
      step('PLANLEGSFEEL F0 start');
      final w = buildWorld();
      await startApp(t, w);
      await setupIfShown(t);
      final s = await session(t, w);
      await t.pumpWidget(const SizedBox());
      await pumpFor(t, const Duration(seconds: 1));
      final today = _today(w.deps.clock);
      final d = (await t.runAsync(() => _seedPlan(s, today)))!;
      final clock = _FixedClock(_at(d, 0, 9));
      log('F0 harter_tag=${_planDay(d).toIso8601String().substring(0, 10)}');
      final store = SettingsPlanAdaptationStore(s.settings);
      await t.runAsync(() async {
        await s.settings.set(
          planLastCheckDayKey,
          isoDay(_planDay(d)),
          at: clock.now(),
        );
        await store.set(PlanAdaptationMode.adaptive, at: clock.now());
      });
      final hard = (await _unit(t, s, d))!;
      expect(hard.isHard, isTrue, reason: 'F0 harte Einheit heute');
      expect(
        await t.runAsync(
          () => (s as LegFeelingStorage).legFeelings.legFeeling(_planDay(d)),
        ),
        isNull,
        reason: 'F0 keine Angabe',
      );

      step('PLANLEGSFEEL F1 adaptiv_5');
      final w1 = buildWorld(clock: clock);
      await startApp(t, w1);
      await waitFor(t, () => has('home_overview'), 'Heute');
      await _waitLegsCard(t);
      expect(
        (await _unit(t, s, d))!.isHard,
        isTrue,
        reason: 'F1 ohne Angabe bleibt die Einheit hart',
      );
      await tapKey(t, 'home_legs_level_5');
      await _waitKind(t, s, d, (u) => !u.isHard, 'locker nach Angabe 5');
      expect(
        (await _history(t, s)).last.reason,
        planReasonLegFeeling,
        reason: 'F1 Grund',
      );
      expect(
        (await _unit(t, s, d))!.kind,
        PlanUnitKind.easy,
        reason: 'F1 lockerer Lauf heute',
      );
      await tapKey(t, 'home_plan');
      await waitFor(t, () => has('plan_change_reason'), 'Begruendung im Plan');
      final l = AppLocalizations.of(
        t.element(find.byKey(const Key('plan_change_reason'))),
      );
      log('F1 grund=${txt('plan_change_reason')}');
      expect(txt('plan_change_reason'), contains(l.planAdaptReasonLegFeeling));
      await shot(t, 'f1_plan');

      step('PLANLEGSFEEL F2 adaptiv_3');
      await tapKey(t, 'home_today');
      await _waitLegsCard(t);
      await tapKey(t, 'home_legs_level_3');
      await waitFor(t, () => _legsSelected(3), 'home_legs_level_3 gewaehlt');
      await _waitKind(t, s, d, (u) => u.isHard, 'hart nach Angabe 3');
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'F2 urspruengliche Art',
      );

      step('PLANLEGSFEEL F3 fix_5');
      await _switchTo(t, 'plan_adapt_fixed');
      final end3 = DateTime.now().add(const Duration(seconds: 40));
      while (await _mode(t, s) != PlanAdaptationMode.fixed) {
        if (DateTime.now().isAfter(end3)) {
          fail('nach 40 s nicht erreicht: Modus fix');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      await tapKey(t, 'home_today');
      await _waitLegsCard(t);
      final versions = (await _history(t, s)).length;
      await tapKey(t, 'home_legs_level_5');
      await waitFor(t, () => _legsSelected(5), 'home_legs_level_5 gewaehlt');
      log('F3 vor_scroll hinweis=${has('home_recovery_text')}');
      await _homeToTop(t);
      await waitFor(
        t,
        () => has('home_recovery_easy'),
        'Hinweis mit home_recovery_easy',
      );
      log('F3 hinweis=${txt('home_recovery_text')}');
      expect(
        txt('home_recovery_text'),
        l.recoveryLegFeelingMuchWorse,
        reason: 'F3 Text Stufe 5, fix',
      );
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'F3 Plan bleibt bei fix',
      );
      expect(
        await _history(t, s),
        hasLength(versions),
        reason: 'F3 fix schreibt keine Fassung',
      );
      await shot(t, 'f3_heute');

      // Aufraeumen: Angabe loeschen (der naechste Fall beginnt ohne Angabe,
      // Modus bleibt "fix" wie die Vorgabe), Karte "Plan angepasst" als
      // gesehen bestaetigen.
      await _homeScrollTo(t, 'home_legs_level_5');
      await tapKey(t, 'home_legs_level_5');
      await waitFor(t, _legsNoneSelected, 'keine Stufe mehr gewaehlt');
      expect(
        await t.runAsync(
          () => (s as LegFeelingStorage).legFeelings.legFeeling(_planDay(d)),
        ),
        isNull,
        reason: 'F4 Angabe geloescht',
      );
      // Die Karte steht oben: dorthin zurueck, sonst ist sie nicht gebaut.
      await _homeToTop(t);
      await waitFor(t, () => has('plan_change_seen'), 'Karte Plan angepasst');
      await tapKey(t, 'plan_change_seen');
      await waitFor(
        t,
        () => !has('plan_change_card'),
        'Karte nach plan_change_seen weg',
      );
      log('F4 ok');
    }),
  );

  testWidgets(
    'Plananpassung an Erholung: fix mit Empfehlung, adaptiv lockert, zurueck',
    reportingFailures((t) async {
      step('PLANADAPT S0 start');
      final w = buildWorld();
      await startApp(t, w);
      await setupIfShown(t);
      final s = await session(t, w);
      // App vor dem Schreiben beenden: sonst reagiert die laufende App (echte
      // Uhr) auf das neue Ziel und rechnet den Plan neu, waehrend geseedet
      // wird, und die harte Einheit am Messtag kann wegfallen.
      await t.pumpWidget(const SizedBox());
      await pumpFor(t, const Duration(seconds: 1));
      final today = _today(w.deps.clock);
      final d = (await t.runAsync(() => _seedPlan(s, today)))!;
      final clock = _FixedClock(_at(d, 0, 9));
      log(
        'S0 heute=${_planDay(today).toIso8601String().substring(0, 10)} '
        'harter_tag=${_planDay(d).toIso8601String().substring(0, 10)}',
      );
      await t.runAsync(() async {
        // Pruefung der Woche gilt als erledigt: sonst rechnet das Oeffnen des
        // Plans die Woche neu, bevor der Schalter getestet ist.
        await s.settings.set(
          planLastCheckDayKey,
          isoDay(_planDay(d)),
          at: clock.now(),
        );
        for (var day = -27; day <= 0; day++) {
          await (s as MorningStorage).morning.add(_morning(d, day));
        }
        await SettingsDeveloperModeStore(s.settings, clock).set(true);
      });
      expect(
        await _mode(t, s),
        PlanAdaptationMode.fixed,
        reason: 'S0 Vorgabe fix',
      );
      final hard = (await _unit(t, s, d))!;
      expect(hard.isHard, isTrue, reason: 'S0 harte Einheit am Messtag');
      final versions0 = (await _history(t, s)).length;

      step('PLANADAPT S1 fix_empfehlung');
      final w1 = buildWorld(clock: clock);
      await startApp(t, w1);
      await _onHome(t);
      await waitFor(
        t,
        () => has('plan_adapt_recommendation'),
        'Empfehlung bei fix',
      );
      log('S1 text=${txt('plan_adapt_recommendation_text')}');
      expect(
        has('plan_change_card'),
        isFalse,
        reason: 'S1 keine Karte Plan angepasst',
      );
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'S1 Einheit unveraendert',
      );
      expect(
        (await _history(t, s)).length,
        versions0,
        reason: 'S1 keine neue Fassung',
      );
      await shot(t, 's1_fix');
      await tapKey(t, 'plan_adapt_easy_run');
      await waitFor(t, () => has('home_easy_dialog'), 'Dialog locker laufen');
      await tapDialog(t, 'home_easy_cancel');
      // Abbrechen aendert nichts; Wirkung: plan_adapt_easy_run wieder
      // bedienbar (solange der Dialog offen ist, liegt er davor).
      await waitFor(
        t,
        () => hittable(t, find.byKey(const Key('plan_adapt_easy_run'))),
        'plan_adapt_easy_run bedienbar nach home_easy_cancel',
      );
      expect(find.byType(ErrorWidget), findsNothing);
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'S1 Abbrechen laesst den Plan',
      );
      expect(
        has('plan_adapt_recommendation'),
        isTrue,
        reason: 'S1 Empfehlung bleibt nach Abbrechen',
      );

      step('PLANADAPT S2 adaptiv');
      await _switchTo(t, 'plan_adapt_adaptive');
      final end2 = DateTime.now().add(const Duration(seconds: 40));
      PlanUnit? eased;
      while (true) {
        eased = await _unit(t, s, d);
        if (eased != null && !eased.isHard) break;
        if (DateTime.now().isAfter(end2)) {
          fail('nach 40 s nicht erreicht: Einheit locker nach adaptiv');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      final h2 = await _history(t, s);
      log('S2 art=${eased.kind.name} minuten=${eased.minutes}');
      expect(
        await _mode(t, s),
        PlanAdaptationMode.adaptive,
        reason: 'S2 Modus adaptiv',
      );
      expect(h2.length, versions0 + 1, reason: 'S2 genau eine Fassung');
      expect(
        h2.last.trigger,
        PlanTrigger.feedback,
        reason: 'S2 Ausloeser feedback',
      );
      expect(h2.last.reason, planReasonReadiness, reason: 'S2 Grund readiness');
      expect(eased.minutes, hard.minutes, reason: 'S2 gleiche Minuten');
      await shot(t, 's2_plan');
      await tapKey(t, 'home_today');
      await _onHome(t);
      await waitFor(t, () => has('plan_change_card'), 'Karte Plan angepasst');
      expect(
        has('plan_adapt_recommendation'),
        isFalse,
        reason: 'S2 keine Empfehlung bei adaptiv',
      );
      await shot(t, 's2_heute');

      step('PLANADAPT S3 zurueck_fix');
      await _switchTo(t, 'plan_adapt_fixed');
      final end3 = DateTime.now().add(const Duration(seconds: 40));
      while (true) {
        final u = await _unit(t, s, d);
        if (u != null && u.isHard) break;
        if (DateTime.now().isAfter(end3)) {
          fail('nach 40 s nicht erreicht: Einheit zurueck nach fix');
        }
        await pumpFor(t, const Duration(milliseconds: 200));
      }
      final h3 = await _history(t, s);
      expect(
        (await _unit(t, s, d))!.kind,
        hard.kind,
        reason: 'S3 urspruengliche Art',
      );
      expect(h3.length, versions0 + 2, reason: 'S3 eine weitere Fassung');
      expect(
        h3.last.reason,
        planReasonAdaptationFixed,
        reason: 'S3 Grund adaptationFixed',
      );
      await tapKey(t, 'home_today');
      await _onHome(t);
      await waitFor(
        t,
        () => has('plan_adapt_recommendation'),
        'Empfehlung wieder bei fix',
      );
      await shot(t, 's3_heute');
      log('S3 ok');
    }),
  );
}
