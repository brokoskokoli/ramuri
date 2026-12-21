import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';
import 'package:running_app/features/plan/plan_screen.dart';
import 'package:running_app/features/readiness/battery_card.dart';
import 'package:running_app/ui/format/plan_texts.dart';
import 'package:running_app/features/settings/app_settings.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/offload_scope.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';
import 'history_summary_test.dart' show started;
import 'support/settle_storage.dart';

final Uint8List _key = Uint8List.fromList(List.generate(32, (i) => i));

/// Mittwoch, 11.11.2026, mittags.
final _now = DateTime(2026, 11, 11, 12);
final _today = DateTime.utc(2026, 11, 11);
final _monday = DateTime.utc(2026, 11, 9);

TrainingGoal _goal({
  GoalType type = GoalType.distance,
  DateTime? target,
  Set<int> days = const {2, 4, 6},
  DateTime? createdAt,
  ContinuousRun30 canRun30 = ContinuousRun30.yes,
}) => TrainingGoal(
  type: type,
  distance: type == GoalType.open ? null : GoalDistance.tenKilometers,
  targetSeconds: type == GoalType.time ? 55 * 60.0 : null,
  targetDate: type == GoalType.open
      ? null
      : (target ?? DateTime.utc(2027, 3, 14)),
  runDays: days,
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: createdAt ?? DateTime.utc(2026, 11, 1),
  hardSessionEnabled: type == GoalType.time,
  canRun30: canRun30,
);

/// Controller mit festem Stand (für Hinweise, die ein echter Plan selten
/// zugleich hat).
class _Fixed extends PlanController {
  _Fixed(StorageSession session, Clock clock, this.fixed)
    : super(session: session, clock: clock);
  final PlanViewState fixed;
  @override
  PlanViewState get state => fixed;
  @override
  Future<void> open() async {}
  @override
  Future<List<PlanUnit>> unitsBetween(DateTime from, DateTime to) async =>
      const [];
}

Future<void> _pump(
  WidgetTester tester, {
  required StorageSession session,
  required Clock clock,
  PlanController? controller,
  String locale = 'de',
  Brightness brightness = Brightness.light,
  VoidCallback? onCreateGoal,
  Future<void> Function(BuildContext, PlanUnit)? onStartUnit,
  double width = 411,
  double scale = 1,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final settings = await AppSettings.load(session.settings, clock);
  final holder = AppSettingsHolder()..attach(settings);
  await tester.pumpWidget(
    OffloadScope(
      offload: inlineOffload,
      child: AppSettingsScope(
        holder: holder,
        child: localizedApp(
          locale: Locale(locale),
          brightness: brightness,
          home: PlanScreen(
            loadSuggestions: (offload) => loadBatteryPreview(
              session,
              clock,
              offload,
              RecalculationService(
                session: session,
                clock: clock,
                calculation: ValueCalculationService(
                  session: session,
                  clock: clock,
                  algorithms: AlgorithmRegistry.standard(),
                ),
              ),
            ),
            session: session,
            clock: clock,
            controller: controller,
            onCreateGoal: onCreateGoal,
            onStartUnit: onStartUnit,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Speicher mit Ziel und erster Fassung (über den echten Controller).
Future<(StorageSession, FakeClock)> _withPlan(TrainingGoal goal) async {
  final session = await FakeStorage().open(_key);
  final clock = LocalFakeClock(_now);
  final c = PlanController(
    session: session,
    clock: clock,
    reader: PlanDataReader(
      session: session,
      clock: clock,
      loadRuns: () async => const [],
    ),
  );
  expect(await c.saveGoal(goal), PlanActionResult.done);
  c.dispose();
  return (session, clock);
}

PlanViewState _hintState({required bool ruleVersionOld}) => _state(
  ruleVersionOld: ruleVersionOld,
  unplacedByWeek: const {0: 15},
  hardOmissions: const {0: HardOmission.noRecoveryDay},
  droppedDaysByWeek: {
    0: [_monday.add(const Duration(days: 4))],
  },
  pinnedConflicts: [
    PinnedConflict(
      kind: PinnedConflictKind.spacing,
      day: _today,
      otherDay: _today.add(const Duration(days: 1)),
    ),
  ],
  walkRunStaysAtWeek: 3,
  hardFit: HardFitStatus.partialAtPeak,
);

/// Fester Stand mit 6 Planwochen (2 Einstieg, 3 Aufbau, 1 Reduktion), die
/// [firstWeekOffset] Wochen vor (negativ) oder nach dieser Woche beginnen.
PlanViewState _state({
  bool ruleVersionOld = false,
  GoalType type = GoalType.time,
  int firstWeekOffset = 0,
  Map<int, int> unplacedByWeek = const {},
  Map<int, HardOmission> hardOmissions = const {},
  Map<int, List<DateTime>> droppedDaysByWeek = const {},
  List<PinnedConflict> pinnedConflicts = const [],
  int? walkRunStaysAtWeek,
  bool walkRunNoWeekFits = false,
  HardFitStatus hardFit = HardFitStatus.notApplicable,
  GoalAssessment? assessment,
  List<PlanUnit> weekUnits = const [],
  double? easyPaceSecondsPerKm,
  int easyRunCount = 0,
  int anchorWeeksEarlier = 0,
  List<int>? weekMinutes,
}) {
  final goal = _goal(type: type);
  final base = PlanInputs.forNewGoal(goal, _today);
  final first = _monday.add(Duration(days: 7 * firstWeekOffset));
  // Wie die Rechnung: die Wochen beginnen mit [first], der Anker liegt
  // [anchorWeeksEarlier] Wochen davor (Nummern ab dem Anker).
  final inputs = PlanInputs(
    anchor: first.subtract(Duration(days: 7 * anchorWeeksEarlier)),
    startWeeklyMinutes: base.startWeeklyMinutes,
    today: _today,
    easyPaceSecondsPerKm: easyPaceSecondsPerKm,
    easyRunCount: easyRunCount,
  );
  final weeks = [
    for (var i = 0; i < 6; i++)
      PlanWeek(
        index: i + anchorWeeksEarlier,
        start: first.add(Duration(days: 7 * i)),
        minutes: weekMinutes?[i] ?? 120,
        phase: i < 2
            ? PlanPhase.entry
            : (i < 5 ? PlanPhase.build : PlanPhase.reduction),
        kind: WeekKind.climbing,
      ),
  ];
  final version = PlanVersionRecord(
    id: 1,
    goalId: 1,
    createdAt: _now,
    validFrom: _today,
    trigger: PlanTrigger.create,
    reason: 'create',
    version: ruleVersionOld
        ? const PlanVersion(parameterVersion: 0)
        : PlanVersion.current,
    inputsJson: jsonEncode(inputs.toJson()),
    summaryJson: '{}',
  );
  final hints = GeneratedPlan(
    version: PlanVersion.current,
    weeks: weeks,
    units: const [],
    frozenUnits: const [],
    unplacedByWeek: unplacedByWeek,
    hardOmissions: hardOmissions,
    droppedDaysByWeek: droppedDaysByWeek,
    pinnedConflicts: pinnedConflicts,
    walkRunStaysAtWeek: walkRunStaysAtWeek,
    walkRunNoWeekFits: walkRunNoWeekFits,
    hardFit: hardFit,
  );
  return PlanViewState.ready(
    goal: goal,
    version: version,
    hints: hints,
    lastChange: null,
    weekUnits: weekUnits,
    assessment: assessment,
  );
}

void main() {
  testWidgets('Plan pausieren, Vorschläge öffnen und Ziel fortsetzen', (
    tester,
  ) async {
    final (session, clock) = await tester.runAsync(
      () => _withPlan(_goal()),
    ) as (StorageSession, FakeClock);
    await session.manualTrainings.add(
      ManualTraining(
        day: _today,
        kind: ManualTrainingKind.run,
        duration: const Duration(minutes: 40),
        rpe: 7,
      ),
    );
    await _pump(tester, session: session, clock: clock);
    await tester.tap(key('plan_menu'));
    await tester.pumpAndSettle();
    await tester.tap(key('plan_pause'));
    await tester.pumpAndSettle();
    expect(key('body_battery'), findsOneWidget);
    expect(find.text('Heute pausieren.'), findsOneWidget);
    expect(key('plan_list'), findsNothing);
    await tester.tap(key('plan_resume'));
    await tester.pumpAndSettle();
    expect(key('plan_list'), findsOneWidget);
    expect(key('body_battery'), findsNothing);
  });

  group('Navigation (FR-0208)', () {
    testWidgets('fünf Bereiche, Plan an zweiter Stelle, Profil rechts', (
      tester,
    ) async {
      await started(tester);
      final labels = tester
          .widgetList<NavigationDestination>(find.byType(NavigationDestination))
          .map((d) => d.label)
          .toList();
      expect(labels, ['Heute', 'Plan', 'Verlauf', 'Fortschritt', 'Profil']);
      await tester.tap(key('home_plan'));
      await tester.pumpAndSettle();
      expect(key('plan_empty'), findsOneWidget);
      expect(key('plan_create_goal'), findsOneWidget);
      // Zurück aus Plan führt zu Heute.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(key('home_screen'), findsOneWidget);
    });

    testWidgets('englisch: Today, Plan, History, Progress, Profile', (
      tester,
    ) async {
      await started(tester, locale: 'en');
      final labels = tester
          .widgetList<NavigationDestination>(find.byType(NavigationDestination))
          .map((d) => d.label)
          .toList();
      expect(labels, ['Today', 'Plan', 'History', 'Progress', 'Profile']);
    });

    testWidgets('Wochenschritt: vorige Woche und zurück; vor der ersten '
        'Planwoche ist „vorige Woche“ gesperrt', (tester) async {
      final d = await started(tester);
      // Montag, 1.6.2026: Ziel mit Plan anlegen.
      final c = PlanController(
        session: d.session,
        clock: d.clock,
        reader: PlanDataReader(
          session: d.session,
          clock: d.clock,
          loadRuns: () async => const [],
        ),
      );
      expect(
        await tester.runAsync(
          () => c.saveGoal(
            _goal(
              target: DateTime.utc(2026, 10, 4),
              createdAt: DateTime.utc(2026, 6, 1),
            ),
          ),
        ),
        PlanActionResult.done,
      );
      c.dispose();
      await tester.tap(key('home_plan'));
      await tester.pumpAndSettle();
      IconButton button(String k) => tester.widget<IconButton>(key(k));
      String summary() =>
          tester.widget<Text>(key('plan_week_summary')).data ?? '';

      expect(find.text('Woche 1'), findsOneWidget);
      final first = summary();
      expect(button('plan_week_previous').onPressed, isNull);
      expect(button('plan_week_next').onPressed, isNotNull);

      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 3'), findsOneWidget);
      final third = summary();

      await tester.tap(key('plan_week_previous'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 2'), findsOneWidget);
      expect(button('plan_week_previous').onPressed, isNotNull);

      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 3'), findsOneWidget);
      expect(summary(), third);

      await tester.tap(key('plan_week_previous'));
      await tester.pumpAndSettle();
      await tester.tap(key('plan_week_previous'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 1'), findsOneWidget);
      expect(summary(), first);
      expect(button('plan_week_previous').onPressed, isNull);
      // Gesperrt: Tippen ändert nichts.
      await tester.tap(key('plan_week_previous'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Woche 1'), findsOneWidget);
    });

    testWidgets('Woche und Scrollposition bleiben beim Tab-Wechsel', (
      tester,
    ) async {
      final d = await started(tester);
      // Niedrig genug, dass die Plan-Seite scrollt.
      tester.view.physicalSize = const Size(411, 640);
      await tester.pumpAndSettle();
      // Montag, 1.6.2026: Ziel mit Plan anlegen.
      final c = PlanController(
        session: d.session,
        clock: d.clock,
        reader: PlanDataReader(
          session: d.session,
          clock: d.clock,
          loadRuns: () async => const [],
        ),
      );
      expect(
        await tester.runAsync(
          () => c.saveGoal(
            _goal(
              target: DateTime.utc(2026, 10, 4),
              createdAt: DateTime.utc(2026, 6, 1),
            ),
          ),
        ),
        PlanActionResult.done,
      );
      c.dispose();
      await tester.tap(key('home_plan'));
      await tester.pumpAndSettle();
      expect(key('plan_list'), findsOneWidget);
      expect(find.text('Woche 1'), findsOneWidget);
      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 2'), findsOneWidget);
      await tester.drag(key('plan_list'), const Offset(0, -150));
      await tester.pumpAndSettle();
      final offset = tester
          .state<ScrollableState>(
            find.descendant(
              of: key('plan_list'),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      expect(offset, greaterThan(0));
      await tester.tap(key('home_history'));
      await tester.pumpAndSettle();
      expect(key('plan_list'), findsNothing);
      await tester.tap(key('home_plan'));
      await tester.pumpAndSettle();
      expect(find.text('Woche 2'), findsOneWidget);
      final again = tester
          .state<ScrollableState>(
            find.descendant(
              of: key('plan_list'),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      expect(again, offset);
    });
  });

  group('Plan-Seite', () {
    for (final brightness in Brightness.values) {
      testWidgets('leer: Einstieg „Ziel anlegen“ (${brightness.name})', (
        tester,
      ) async {
        final session = await FakeStorage().open(_key);
        var taps = 0;
        await _pump(
          tester,
          session: session,
          clock: LocalFakeClock(_now),
          brightness: brightness,
          onCreateGoal: () => taps++,
        );
        expect(find.text('Noch kein Plan'), findsOneWidget);
        await tester.tap(key('plan_create_goal'));
        expect(taps, 1);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('leer, englisch', (tester) async {
      final session = await FakeStorage().open(_key);
      await _pump(
        tester,
        session: session,
        clock: LocalFakeClock(_now),
        locale: 'en',
      );
      expect(find.text('No plan yet'), findsOneWidget);
      expect(find.text('Set a goal'), findsOneWidget);
    });

    for (final (locale, brightness) in [
      ('de', Brightness.light),
      ('de', Brightness.dark),
      ('en', Brightness.light),
      ('en', Brightness.dark),
    ]) {
      testWidgets('mit Plan: Ziel, Phasen, Einschätzung, Woche '
          '($locale, ${brightness.name})', (tester) async {
        final (session, clock) = await tester.runAsync(
          () => _withPlan(_goal()),
        ) as (StorageSession, FakeClock);
        await _pump(
          tester,
          session: session,
          clock: clock,
          locale: locale,
          brightness: brightness,
        );
        final de = locale == 'de';
        expect(
          find.text(de ? '10 km durchlaufen' : 'Run 10 km'),
          findsOneWidget,
        );
        // Phasenbalken mit Kurzformen (OQ-0077).
        expect(key('plan_phase_bar'), findsOneWidget);
        expect(key('plan_phase_build'), findsOneWidget);
        expect(find.text(de ? 'Reduktion' : 'Taper'), findsOneWidget);
        // Einschätzung mit Grundlage (PAR-206).
        expect(key('plan_assessment'), findsOneWidget);
        expect(key('plan_assessment_basis'), findsOneWidget);
        // Woche: Wochenziel als Zeit, ohne lockeres Tempo keine Kilometer.
        expect(find.text(de ? 'Woche 1' : 'Week 1'), findsOneWidget);
        final summary = tester.widget<Text>(key('plan_week_summary')).data!;
        expect(summary, matches(RegExp(r'· \d+(:\d\d)? (min|h)$')));
        expect(summary, isNot(contains('km')));
        // Mo (9.11.) ohne Lauf: Ruhetag; Lauftage Di, Do, Sa ab heute (Mi).
        expect(
          find.descendant(
            of: key('plan_day_2026-11-09'),
            matching: find.text(de ? 'Ruhetag' : 'Rest day'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Tap auf eine Einheit: Beschreibung und Grundlage (FR-0143)', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal()),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session: session, clock: clock);
      // Donnerstag, 12.11., ist ein Lauftag ab heute.
      await tester.tap(key('plan_day_2026-11-12'));
      await tester.pumpAndSettle();
      expect(key('plan_unit_detail'), findsOneWidget);
      expect(key('plan_unit_purpose'), findsOneWidget);
      expect(key('plan_unit_duration'), findsOneWidget);
      expect(key('plan_unit_basis'), findsWidgets);
      expect(find.textContaining('Vorgabe nach Gefühl'), findsWidgets);
      expect(find.textContaining('Anstrengung'), findsWidgets);
    });

    testWidgets('Zeitziel: Einschätzung ohne Daten', (tester) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal(type: GoalType.time)),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session: session, clock: clock);
      expect(find.text('10 km unter 55 min'), findsOneWidget);
      expect(
        find.text('Noch nicht genug Daten für eine Einschätzung'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Grundlage: deine Referenzzeit oder deine Läufe der letzten 4 Wochen',
        ),
        findsOneWidget,
      );
    });

    testWidgets('offenes Ziel: Regelmäßigkeit statt Einschätzung', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal(type: GoalType.open)),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session: session, clock: clock);
      expect(find.text('Fitter werden'), findsOneWidget);
      // Bis heute ist keine Einheit fällig: keine „0 von 0“-Zeile, aber die
      // Grundlage der Regelmäßigkeit.
      expect(find.textContaining('0 von 0'), findsNothing);
      expect(
        find.textContaining('hier zählt, dass du regelmäßig läufst'),
        findsOneWidget,
      );
    });
  });

  group('Hinweise aus dem Controller', () {
    for (final locale in ['de', 'en']) {
      testWidgets('alle als ruhige Zeilen ($locale)', (tester) async {
        final session = await FakeStorage().open(_key);
        final clock = LocalFakeClock(_now);
        await _pump(
          tester,
          session: session,
          clock: clock,
          locale: locale,
          controller: _Fixed(session, clock, _hintState(ruleVersionOld: true)),
        );
        for (final k in [
          'plan_hint_rule_version',
          'plan_hint_conflict_0',
          'plan_hint_hard_fit',
          'plan_hint_walk_run_stays',
          'plan_hint_dropped',
          'plan_hint_unplaced',
          'plan_hint_hard_omission',
        ]) {
          expect(key(k), findsOneWidget, reason: k);
        }
        final de = locale == 'de';
        expect(
          find.text(
            de
                ? 'Die harte Einheit passt nur in einen Teil der Wochen, weil '
                      'nicht jede Form in deine maximale Zeit je Einheit passt.'
                : 'The hard session fits only some weeks, because not every '
                      'form fits your maximum time per session.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            de
                ? 'Die Geh-Lauf-Abfolge bleibt bei Woche 4, weil die nächste '
                      'nicht in deine maximale Zeit je Einheit passt.'
                : 'The walk-run sequence stays at week 4, because the next '
                      'one does not fit your maximum time per session.',
          ),
          findsOneWidget,
        );
        // Der wegfallende Freitag steht in der Woche.
        expect(
          find.descendant(
            of: key('plan_day_2026-11-13'),
            matching: find.text(
              de ? 'Lauftag entfällt' : 'Running day dropped',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('entfallener Tag als Ruhetag festgelegt: „Ruhetag“, kein '
        '„Lauftag entfällt“', (tester) async {
      final friday = DateTime.utc(2026, 11, 13);
      final (session, clock) = await tester.runAsync(() async {
        final (session, clock) = await _withPlan(_goal());
        // Fassung, deren Hinweise den freien Freitag als entfallen melden
        // (wie nach einer Budgetkürzung).
        final plans = (session as PlanStorage).plans;
        final v = (await plans.history()).last;
        final units = await plans.unitsBetween(v.inputs.anchor, planFarFuture);
        final summary = Map<String, Object?>.of(v.summary);
        final hints = Map<String, Object?>.of(
          summary[planHintsKey]! as Map<String, Object?>,
        );
        hints['droppedDaysByWeek'] = {
          '0': ['2026-11-13'],
        };
        summary[planHintsKey] = hints;
        await plans.writeVersion(
          PlanVersionDraft(
            createdAt: _now,
            validFrom: _today,
            trigger: PlanTrigger.manual,
            reason: 'test',
            version: v.version,
            inputs: v.inputs,
            summary: summary,
            units: [
              for (final u in units)
                if (!u.day.isBefore(_today) && u.runId == null) u,
            ],
            readState: planUnitsFingerprint(units),
          ),
        );
        return (session, clock);
      }) as (StorageSession, FakeClock);
      Finder dayText(String t) => find.descendant(
        of: key('plan_day_2026-11-13'),
        matching: find.text(t),
      );

      await _pump(tester, session: session, clock: clock);
      expect(dayText('Lauftag entfällt'), findsOneWidget);
      expect(key('plan_hint_dropped'), findsOneWidget);

      await tester.runAsync(() async {
        final c = PlanController(session: session, clock: clock);
        expect(
          await c.setRestDay(friday, expectedUnitId: null),
          PlanActionResult.done,
        );
        c.dispose();
      });
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, session: session, clock: clock);
      expect(dayText('Ruhetag'), findsOneWidget);
      expect(dayText('Lauftag entfällt'), findsNothing);
      // Die Wochenzahl zählt den Ruhetag des Nutzers nicht mit.
      expect(key('plan_hint_dropped'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('aktuelle Regelversion: kein Hinweis darauf', (tester) async {
      final session = await FakeStorage().open(_key);
      final clock = LocalFakeClock(_now);
      await _pump(
        tester,
        session: session,
        clock: clock,
        controller: _Fixed(session, clock, _hintState(ruleVersionOld: false)),
      );
      expect(key('plan_hint_rule_version'), findsNothing);
      expect(key('plan_hint_conflict_0'), findsOneWidget);
    });
  });

  group('Wochenzeile, Einschätzung und Wochenkopf', () {
    PlanUnit unit(
      DateTime day, {
      int? runId,
      PlanUnitKind kind = PlanUnitKind.easy,
    }) => PlanUnit(
      day: day,
      kind: kind,
      phase: PlanPhase.entry,
      weekIndex: 0,
      minutes: 30,
      segments: const [],
      runId: runId,
    );

    Future<void> pumpFixed(
      WidgetTester tester,
      PlanViewState state, {
      String locale = 'de',
      Brightness brightness = Brightness.light,
      Future<void> Function(BuildContext, PlanUnit)? onStartUnit,
      double width = 411,
      double scale = 1,
    }) async {
      final session = await FakeStorage().open(_key);
      final clock = LocalFakeClock(_now);
      await _pump(
        tester,
        session: session,
        clock: clock,
        locale: locale,
        brightness: brightness,
        controller: _Fixed(session, clock, state),
        onStartUnit: onStartUnit,
        width: width,
        scale: scale,
      );
    }

    String dayKey(DateTime d) =>
        'plan_day_${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';

    /// Eine Woche mit jeder Art: Mo locker (gelaufen), Di lang, Mi (heute)
    /// Tempo, Do Ruhetag, Fr Intervalle, Sa Steigerung, So Geh-Lauf.
    List<PlanUnit> mixedWeek() => [
      unit(_monday, runId: 3),
      unit(_monday.add(const Duration(days: 1)), kind: PlanUnitKind.long),
      unit(_today, kind: PlanUnitKind.tempo),
      unit(_monday.add(const Duration(days: 3)), kind: PlanUnitKind.rest),
      unit(_monday.add(const Duration(days: 4)), kind: PlanUnitKind.intervals),
      unit(
        _monday.add(const Duration(days: 5)),
        kind: PlanUnitKind.progressive,
      ),
      unit(_monday.add(const Duration(days: 6)), kind: PlanUnitKind.walkRun),
    ];

    for (final locale in ['de', 'en']) {
      testWidgets('Wochenzeile: zweite Zeile mit der Zielsetzung der Art, '
          'heute mit „heute“, Ruhetag ohne (FR-0142, $locale)', (tester) async {
        final l = lookupAppLocalizations(Locale(locale));
        await pumpFixed(
          tester,
          _state(weekUnits: mixedWeek()),
          locale: locale,
          onStartUnit: (_, _) async {},
        );
        String? subline(DateTime d) {
          final f = find.descendant(
            of: key(dayKey(d)),
            matching: key('plan_day_purpose'),
          );
          if (f.evaluate().isEmpty) return null;
          return tester.widget<Text>(f).data;
        }

        String stripped(PlanUnitKind k) {
          final t = planKindPurpose(l, k);
          return t.endsWith('.') ? t.substring(0, t.length - 1) : t;
        }

        for (final u in mixedWeek()) {
          final s = subline(u.day);
          if (u.kind == PlanUnitKind.rest) {
            expect(s, isNull, reason: 'Ruhetag ohne Zielsetzung');
            continue;
          }
          expect(s, isNotNull, reason: u.kind.name);
          expect(s, startsWith(stripped(u.kind)), reason: u.kind.name);
          if (planDay(u.day) == planDay(_today)) {
            expect(s, '${stripped(u.kind)} · ${l.planToday}');
          } else {
            expect(s, stripped(u.kind), reason: u.kind.name);
          }
        }
        // „heute“ nur noch in der zweiten Zeile, nicht als eigene Zeile;
        // die Dauer steht nur einmal (in der ersten Zeile).
        expect(find.text(l.planToday), findsNothing);
        expect(
          find.descendant(
            of: key(dayKey(_today)),
            matching: find.text(
              l.planUnitLine(
                planKindName(l, PlanUnitKind.tempo),
                planDurationText(l, 30),
              ),
            ),
          ),
          findsOneWidget,
        );
        // Start, Erledigt-Haken und Ruhetag bleiben.
        expect(
          find.descendant(
            of: key(dayKey(_today)),
            matching: key('plan_day_start'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key(dayKey(_monday)),
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key(dayKey(_monday.add(const Duration(days: 3)))),
            matching: find.text(l.planRestDay),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Wochenzeile: Tippen öffnet weiter die Einheit', (
      tester,
    ) async {
      await pumpFixed(tester, _state(weekUnits: mixedWeek()));
      await tester.tap(key(dayKey(_monday.add(const Duration(days: 1)))));
      await tester.pumpAndSettle();
      expect(key('plan_unit_detail'), findsOneWidget);
      expect(key('plan_unit_purpose'), findsOneWidget);
    });

    for (final locale in ['de', 'en']) {
      for (final brightness in Brightness.values) {
        for (final width in [360.0, 411.0]) {
          for (final scale in [1.0, 1.3]) {
            testWidgets('Wochenzeile mit Zielsetzung: kein Überlauf, Start '
                '≥ 48 dp ($locale, ${brightness.name}, $width dp, '
                'Schrift $scale)', (tester) async {
              await pumpFixed(
                tester,
                _state(weekUnits: mixedWeek()),
                locale: locale,
                brightness: brightness,
                width: width,
                scale: scale,
                onStartUnit: (_, _) async {},
              );
              final today = key(dayKey(_today));
              await tester.ensureVisible(today);
              await tester.pumpAndSettle();
              final start = find.descendant(
                of: today,
                matching: key('plan_day_start'),
              );
              expect(start, findsOneWidget);
              final size = tester.getSize(start);
              expect(size.height, greaterThanOrEqualTo(48));
              expect(size.width, greaterThanOrEqualTo(48));
              final purposes = find.descendant(
                of: key('plan_week'),
                matching: key('plan_day_purpose'),
              );
              expect(purposes, findsNWidgets(6));
              // Die Zeile liegt ganz in ihrer Karte, links vom Start-Knopf.
              final line = find.descendant(
                of: today,
                matching: key('plan_day_purpose'),
              );
              final card = tester.getRect(today);
              final rect = tester.getRect(line);
              expect(card.contains(rect.topLeft), isTrue);
              expect(card.contains(rect.bottomRight), isTrue);
              expect(rect.right, lessThanOrEqualTo(tester.getRect(start).left));
              expect(tester.takeException(), isNull);
            });
          }
        }
      }
    }

    testWidgets('Wochenzeile: „Start“ nur an der heutigen offenen Einheit, '
        'derselbe Weg wie auf „Heute“', (tester) async {
      final started = <PlanUnit>[];
      final tomorrow = _today.add(const Duration(days: 1));
      await pumpFixed(
        tester,
        _state(weekUnits: [unit(_today), unit(tomorrow)]),
        onStartUnit: (_, u) async => started.add(u),
      );
      final start = find.descendant(
        of: key('plan_day_2026-11-11'),
        matching: key('plan_day_start'),
      );
      expect(start, findsOneWidget);
      expect(key('plan_day_start'), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
      expect(tester.getSize(start).height, greaterThanOrEqualTo(48));
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(started.map((u) => u.day), [_today]);
    });

    testWidgets('Wochenzeile: kein „Start“ an erledigter Einheit oder ohne '
        'Weg', (tester) async {
      await pumpFixed(
        tester,
        _state(weekUnits: [unit(_today, runId: 7)]),
        onStartUnit: (_, _) async {},
      );
      expect(key('plan_day_start'), findsNothing);
    });

    testWidgets('Wochenzeile: ohne Weg (Seite ohne Hülle) kein „Start“', (
      tester,
    ) async {
      await pumpFixed(tester, _state(weekUnits: [unit(_today)]));
      expect(key('plan_day_start'), findsNothing);
    });

    testWidgets('Wochenzeile: nach „Start“ lädt der Plan neu', (tester) async {
      final session = await FakeStorage().open(_key);
      final clock = LocalFakeClock(_now);
      final c = _CountingReload(
        session,
        clock,
        _state(weekUnits: [unit(_today)]),
      );
      var started = 0;
      await _pump(
        tester,
        session: session,
        clock: clock,
        controller: c,
        onStartUnit: (_, _) async => started++,
      );
      final before = c.reloads;
      await tester.tap(key('plan_day_start'));
      await tester.pumpAndSettle();
      expect(started, 1);
      expect(c.reloads, before + 1);
    });

    for (final locale in ['de', 'en']) {
      testWidgets('Einschätzung: Zeit bekannt, zu wenige Läufe nennt die '
          'fehlenden Läufe (PAR-206, $locale)', (tester) async {
        await pumpFixed(
          tester,
          locale: locale,
          _state(
            assessment: const GoalAssessment(
              feasibility: GoalFeasibility.notEnoughData,
              reason: FeasibilityReason.tooFewRuns,
            ),
          ),
        );
        expect(
          find.text(
            locale == 'de'
                ? 'Es fehlen noch Läufe: Nötig sind mindestens 3 Läufe in den '
                      'letzten 4 Wochen.'
                : 'More runs are needed: at least 3 runs in the last 4 weeks.',
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('Einschätzung ohne Referenz: kein Hinweis auf Läufe', (
      tester,
    ) async {
      await pumpFixed(
        tester,
        _state(
          assessment: const GoalAssessment(
            feasibility: GoalFeasibility.notEnoughData,
            reason: FeasibilityReason.noReference,
          ),
        ),
      );
      expect(find.textContaining('Es fehlen noch Läufe'), findsNothing);
    });

    for (final locale in ['de', 'en']) {
      testWidgets('Geh-Lauf-Plan: Hinweis nach PAR-115 im Wortlaut ($locale)', (
        tester,
      ) async {
        final (session, clock) = await tester.runAsync(
          () => _withPlan(_goal(canRun30: ContinuousRun30.no)),
        ) as (StorageSession, FakeClock);
        await _pump(tester, session: session, clock: clock, locale: locale);
        expect(
          find.descendant(
            of: key('plan_hint_walk_run_care'),
            matching: find.text(
              locale == 'de'
                  ? 'Hör auf, wenn sich etwas nicht richtig anfühlt. Wenn du '
                        'dir Sorgen um deine Gesundheit machst, sprich vorher '
                        'mit einer Ärztin oder einem Arzt.'
                  : "Stop if something doesn't feel right. If you are "
                        'worried about your health, talk to a doctor first.',
            ),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('Plan ohne Geh-Lauf: kein PAR-115-Hinweis', (tester) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal()),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session: session, clock: clock);
      expect(key('plan_hint_walk_run_care'), findsNothing);
    });

    testWidgets('keine Geh-Lauf-Woche passt: eigener Hinweis, kein „bleibt“', (
      tester,
    ) async {
      await pumpFixed(
        tester,
        _state(walkRunNoWeekFits: true, walkRunStaysAtWeek: 3),
      );
      expect(
        find.text(
          'Schon die erste Woche der Geh-Lauf-Abfolge passt nicht in deine '
          'maximale Zeit je Einheit.',
        ),
        findsOneWidget,
      );
      expect(key('plan_hint_walk_run_no_week'), findsOneWidget);
      expect(key('plan_hint_walk_run_stays'), findsNothing);
    });

    testWidgets('fehlende harte Einheit: Grund im Wortlaut', (tester) async {
      await pumpFixed(
        tester,
        _state(hardOmissions: const {0: HardOmission.noRecoveryDay}),
      );
      expect(
        find.descendant(
          of: key('plan_hint_hard_omission'),
          matching: find.text(
            'Keine harte Einheit diese Woche: Kein Lauftag hat einen vollen '
            'Tag Abstand zum langen Lauf.',
          ),
        ),
        findsOneWidget,
      );
    });

    for (final (status, text) in [
      (
        HardFitStatus.regulatorBelowFit,
        'Für die harte Einheit reicht deine maximale Wochenzeit nicht; der '
            'Plan bleibt ohne sie.',
      ),
      (
        HardFitStatus.neverFits,
        'Mit deinen Lauftagen und deiner maximalen Zeit je Einheit passt die '
            'harte Einheit in keine Woche.',
      ),
    ]) {
      testWidgets('harte Einheit ${status.name}: Wortlaut', (tester) async {
        await pumpFixed(tester, _state(hardFit: status));
        expect(
          find.descendant(
            of: key('plan_hint_hard_fit'),
            matching: find.text(text),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('Einschätzung „passt“ mit Grundlage im Wortlaut', (
      tester,
    ) async {
      await pumpFixed(
        tester,
        _state(
          type: GoalType.distance,
          assessment: const GoalAssessment(
            feasibility: GoalFeasibility.fits,
            reason: FeasibilityReason.peakReached,
          ),
        ),
      );
      expect(
        tester.widget<Text>(key('plan_assessment')).data,
        'Passt zum Zieldatum',
      );
      expect(
        tester.widget<Text>(key('plan_assessment_basis')).data,
        'Grundlage: deine Wochenzeit, so wie der Plan sie steigert',
      );
    });

    for (final locale in ['de', 'en']) {
      testWidgets('Einschätzung „knapp“ mit Datum ($locale)', (tester) async {
        await pumpFixed(
          tester,
          locale: locale,
          _state(
            type: GoalType.distance,
            assessment: GoalAssessment(
              feasibility: GoalFeasibility.tight,
              reason: FeasibilityReason.peakTooLate,
              fitsFrom: DateTime.utc(2027, 4, 4),
            ),
          ),
        );
        expect(
          tester.widget<Text>(key('plan_assessment')).data,
          locale == 'de'
              ? 'Das wird knapp, ab etwa 4. Apr. 2027 passt es'
              : 'This will be tight; from about Apr 4, 2027 it fits',
        );
      });
    }

    testWidgets('Wochenziel „ca. N km“ mit bekanntem lockerem Tempo', (
      tester,
    ) async {
      // 6:00 min/km, genug lockere Läufe (PAR-205): 120 min = ca. 20 km.
      await pumpFixed(
        tester,
        _state(
          easyPaceSecondsPerKm: 360,
          easyRunCount: const PlanParameters().peakMinEasyRuns,
        ),
      );
      final summary = tester.widget<Text>(key('plan_week_summary')).data!;
      expect(summary, endsWith(' · ca. 20 km'));
    });

    testWidgets('Wochenkopf ab der dritten Woche nach dem Anker: Zeit und '
        'Nummer der Woche von heute', (tester) async {
      // Anker zwei Wochen vor dieser Woche; die Rechnung beginnt mit dieser
      // Woche (Nummer 3). Jede Woche hat eine eigene Zeit.
      await pumpFixed(
        tester,
        _state(
          anchorWeeksEarlier: 2,
          weekMinutes: [100, 110, 120, 130, 140, 150],
        ),
      );
      expect(tester.widget<Text>(key('plan_week_title')).data, 'Woche 3');
      final summary = tester.widget<Text>(key('plan_week_summary')).data!;
      expect(summary, contains('1:40 h'));
      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(key('plan_week_title')).data, 'Woche 4');
      expect(
        tester.widget<Text>(key('plan_week_summary')).data!,
        contains('1:50 h'),
      );
    });

    test('planWeekMinutes: Woche über den Montag, nicht über die Position ab '
        'dem Anker', () {
      final s = _state(
        anchorWeeksEarlier: 2,
        weekMinutes: [100, 110, 120, 130, 140, 150],
      );
      int at(int weeks) => planWeekMinutes(
        hints: s.hints,
        monday: _monday.add(Duration(days: 7 * weeks)),
        units: const [],
      );
      expect(at(0), 100);
      expect(at(1), 110);
      expect(at(5), 150);
      // Außerhalb der Rechnung: Summe der Einheiten (hier keine).
      expect(at(6), 0);
      expect(at(-1), 0);
    });

    testWidgets('zu wenige lockere Läufe: keine Kilometer', (tester) async {
      await pumpFixed(
        tester,
        _state(
          easyPaceSecondsPerKm: 360,
          easyRunCount: const PlanParameters().peakMinEasyRuns - 1,
        ),
      );
      final summary = tester.widget<Text>(key('plan_week_summary')).data!;
      expect(summary, isNot(contains('km')));
    });

    for (final locale in ['de', 'en']) {
      testWidgets(
        'Phasenbalken: voller Phasenname für Screenreader ($locale)',
        (tester) async {
          final handle = tester.ensureSemantics();
          // Diese Woche ist die sechste und letzte: Reduktion.
          await pumpFixed(tester, locale: locale, _state(firstWeekOffset: -5));
          // Die Karte fasst ihre Semantik zusammen; der Balken steht darin.
          expect(
            tester.getSemantics(key('plan_phase_bar')).label,
            contains(
              locale == 'de'
                  ? 'Phase Reduktion vor Wettkampf, Woche 6 von 6'
                  : 'Phase Taper before the race, week 6 of 6',
            ),
          );
          handle.dispose();
        },
      );
    }

    testWidgets('Phasenbalken: Screenreader zählt die Woche ab dem Anker wie '
        'der Wochenkopf', (tester) async {
      final handle = tester.ensureSemantics();
      // Anker drei Wochen vor dieser Woche; die Rechnung beginnt eine Woche
      // vor heute (Nummern 3 bis 8, diese Woche ist die vierte von acht).
      await pumpFixed(
        tester,
        _state(firstWeekOffset: -1, anchorWeeksEarlier: 2),
      );
      expect(tester.widget<Text>(key('plan_week_title')).data, 'Woche 4');
      expect(
        tester.getSemantics(key('plan_phase_bar')).label,
        contains('Phase Einstieg, Woche 4 von 8'),
      );
      handle.dispose();
    });

    testWidgets('heutige Einheit hebt sich ab (dunkel)', (tester) async {
      await pumpFixed(
        tester,
        brightness: Brightness.dark,
        _state(
          weekUnits: [unit(_today), unit(_today.add(const Duration(days: 1)))],
        ),
      );
      RamuriCardTone tone(String k) => tester.widget<RamuriCard>(key(k)).tone;
      expect(tone('plan_day_2026-11-11'), RamuriCardTone.panel);
      expect(tone('plan_day_2026-11-12'), RamuriCardTone.surface);
    });

    testWidgets('Regelmäßigkeit zählt nur Einheiten bis heute', (tester) async {
      // Mo gelaufen, Mi (heute) offen, Fr und So noch nicht dran.
      await pumpFixed(
        tester,
        _state(
          type: GoalType.open,
          assessment: const GoalAssessment(
            feasibility: null,
            reason: FeasibilityReason.showRegularity,
          ),
          weekUnits: [
            unit(_monday, runId: 1),
            unit(_today),
            unit(_monday.add(const Duration(days: 4))),
            unit(_monday.add(const Duration(days: 6))),
          ],
        ),
      );
      expect(
        tester.widget<Text>(key('plan_assessment')).data,
        'Diese Woche: 1 von 2 Einheiten gelaufen',
      );
    });

    testWidgets('Regelmäßigkeit: ohne fällige Einheit keine „0 von 0“-Zeile', (
      tester,
    ) async {
      // E2E API 36: Do und Sa geplant, heute ist Mi; bis heute nichts fällig.
      await pumpFixed(
        tester,
        _state(
          type: GoalType.open,
          assessment: const GoalAssessment(
            feasibility: null,
            reason: FeasibilityReason.showRegularity,
          ),
          weekUnits: [
            unit(_today.add(const Duration(days: 1))),
            unit(_today.add(const Duration(days: 3))),
          ],
        ),
      );
      expect(key('plan_assessment'), findsNothing);
      expect(find.textContaining('0 von 0'), findsNothing);
      expect(
        tester.widget<Text>(key('plan_assessment_basis')).data,
        'Ohne Zieldatum gibt es keine Einschätzung; hier zählt, dass du '
        'regelmäßig läufst.',
      );
    });

    testWidgets('Woche lässt sich nicht laden: Fehlerzeile statt Spinner', (
      tester,
    ) async {
      final session = await FakeStorage().open(_key);
      final clock = LocalFakeClock(_now);
      await _pump(
        tester,
        session: session,
        clock: clock,
        controller: _Failing(session, clock, _state()),
      );
      await tester.tap(key('plan_week_next'));
      await tester.pumpAndSettle();
      expect(key('plan_week_failed'), findsOneWidget);
      expect(find.text('Der Plan ließ sich nicht laden.'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    for (final locale in ['de', 'en']) {
      testWidgets('Ziel der Einheit nach PAR-109 ($locale)', (tester) async {
        await pumpFixed(
          tester,
          locale: locale,
          _state(weekUnits: [unit(_today.add(const Duration(days: 1)))]),
        );
        await tester.tap(key('plan_day_2026-11-12'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(key('plan_unit_purpose')).data,
          locale == 'de' ? 'Aerobe Grundlage.' : 'Aerobic base.',
        );
      });
    }

    test('Ziel je Einheitentyp nach dem Wortlaut von PAR-109 bis PAR-115', () {
      final de = lookupAppLocalizations(const Locale('de'));
      // Wortlaut „Ziel: …“ aus docs/phase-2-3-rules.md als Satz mit Punkt.
      const expected = {
        PlanUnitKind.easy: 'Aerobe Grundlage.', // PAR-109
        PlanUnitKind.long:
            'Ausdauer und Gewöhnung an längere Dauer.', // PAR-110
        PlanUnitKind.intervals: 'Hohe aerobe Beanspruchung.', // PAR-112
        PlanUnitKind.tempo:
            'Anhaltend hohes Tempo unterhalb der Intervallintensität.',
        PlanUnitKind.progressive:
            'Kontrollierte Steigerung am Ende einer lockeren Einheit.',
        PlanUnitKind.walkRun: 'Gewöhnung und Datenbasis.', // PAR-115
        // Kein PAR-Ziel für den Ruhetag, eigener Text.
        PlanUnitKind.rest: 'Ein Tag ohne Lauf.',
      };
      expect(expected.keys.toSet(), PlanUnitKind.values.toSet());
      for (final k in PlanUnitKind.values) {
        expect(planKindPurpose(de, k), expected[k], reason: k.name);
      }
      // en gibt dieselben Aussagen wieder: je Typ ein eigener Text.
      final en = lookupAppLocalizations(const Locale('en'));
      final enTexts = PlanUnitKind.values
          .map((k) => planKindPurpose(en, k))
          .toSet();
      expect(enTexts, hasLength(PlanUnitKind.values.length));
      expect(
        enTexts.intersection(expected.values.toSet()),
        isEmpty,
        reason: 'en darf nicht den deutschen Text tragen',
      );
    });
  });

  group('Neu berechnen auf der Plan-Seite', () {
    /// Plan mit Ziel, darin Sa 14.11. auf So 15.11. verschoben (ohne
    /// Bestätigung, wie eine abweichende ältere Fassung), und bestätigter
    /// Termin Do 12.11. → Fr 13.11. Eine Neuberechnung muss damit eine neue
    /// Fassung schreiben (die Einheit vom So kehrt auf den Lauftag zurück).
    Future<(StorageSession, FakeClock)> stalePlan() async {
      final (session, clock) = await _withPlan(_goal());
      final plans = (session as PlanStorage).plans;
      final last = (await plans.history()).last;
      final future = await plans.unitsBetween(_today, planFarFuture);
      final sat = DateTime.utc(2026, 11, 14);
      expect(future.where((u) => u.day == sat), hasLength(1));
      await plans.writeVersion(
        PlanVersionDraft(
          createdAt: _now,
          validFrom: _today,
          trigger: PlanTrigger.run,
          reason: 'run',
          version: last.version,
          inputs: last.inputs,
          summary: last.summary,
          units: [
            for (final u in future)
              u.day == sat ? u.copyWith(day: DateTime.utc(2026, 11, 15)) : u,
          ],
          readState: planUnitsFingerprint(
            await plans.unitsBetween(last.inputs.anchor, planFarFuture),
          ),
        ),
      );
      final c = PlanController(
        session: session,
        clock: clock,
        reader: PlanDataReader(
          session: session,
          clock: clock,
          loadRuns: () async => const [],
        ),
      );
      await c.open();
      final thu = (await c.unitsBetween(
        DateTime.utc(2026, 11, 12),
        DateTime.utc(2026, 11, 12),
      )).single;
      expect(
        await c.confirmMove(thu.id!, DateTime.utc(2026, 11, 13)),
        PlanActionResult.done,
      );
      c.dispose();
      return (session, clock);
    }

    /// Speicher zu Ende kommen lassen (fünf Frames ohne Echtzeit-Pausen), dann
    /// die Animationen.
    Future<void> settle(WidgetTester tester) async {
      await observeFrames(tester, 5, frame: Duration.zero);
      await tester.pumpAndSettle();
    }

    testWidgets('„Neu berechnen“ nach Rückfrage: neue Fassung mit Auslöser '
        'manual, bestätigter Termin bleibt (ADR-0010)', (tester) async {
      final (session, clock) =
          await tester.runAsync(stalePlan) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      Future<List<PlanUnit>> fri() => plans.unitsBetween(
        DateTime.utc(2026, 11, 13),
        DateTime.utc(2026, 11, 13),
      );
      final before = (await tester.runAsync(fri))!.single;
      expect(before.pinned, isTrue);
      final versions = (await tester.runAsync(plans.history))!.length;
      await _pump(tester, session: session, clock: clock);
      await tester.ensureVisible(key('plan_recalculate'));
      expect(find.text('Neu berechnen'), findsOneWidget);
      await tester.tap(key('plan_recalculate'));
      await tester.pumpAndSettle();
      // Rückfrage sagt ehrlich, was bleibt und was sich ändern kann.
      expect(key('plan_recalculate_dialog'), findsOneWidget);
      expect(find.text('Plan neu berechnen?'), findsOneWidget);
      expect(
        find.text(
          'Die App rechnet den Plan ab heute neu. Termine, die du bestätigt '
          'hast, und erledigte Einheiten bleiben. Andere Einheiten können auf '
          'andere Tage rücken, und ihre Art, Dauer und Intensität können sich '
          'ändern.',
        ),
        findsOneWidget,
      );
      await tester.tap(key('plan_recalculate_confirm'));
      await settle(tester);
      expect(
        find.text('Plan neu berechnet. Bestätigte Termine bleiben.'),
        findsOneWidget,
      );
      final history = (await tester.runAsync(plans.history))!;
      expect(history, hasLength(versions + 1));
      expect(history.last.trigger, PlanTrigger.manual);
      final after = (await tester.runAsync(fri))!.single;
      expect(after.pinned, isTrue);
      expect(after.day, before.day);
      expect(after.kind, before.kind);
      // Die nicht bestätigte Einheit vom So kehrt auf den Lauftag zurück.
      final sun = (await tester.runAsync(
        () => plans.unitsBetween(
          DateTime.utc(2026, 11, 14),
          DateTime.utc(2026, 11, 15),
        ),
      ))!;
      expect(sun.map((u) => u.day), [DateTime.utc(2026, 11, 14)]);
    });

    testWidgets('„Neu berechnen“: Abbrechen ändert nichts', (tester) async {
      final (session, clock) =
          await tester.runAsync(stalePlan) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      Future<String> state() async => planUnitsFingerprint(
        await plans.unitsBetween(DateTime.utc(2000), planFarFuture),
      );
      final before = (await tester.runAsync(state))!;
      final versions = (await tester.runAsync(plans.history))!.length;
      await _pump(tester, session: session, clock: clock);
      await tester.ensureVisible(key('plan_recalculate'));
      await tester.tap(key('plan_recalculate'));
      await tester.pumpAndSettle();
      expect(key('plan_recalculate_dialog'), findsOneWidget);
      await tester.tap(key('plan_recalculate_cancel'));
      await settle(tester);
      expect(key('plan_recalculate_dialog'), findsNothing);
      expect(key('plan_recalculated'), findsNothing);
      expect((await tester.runAsync(plans.history))!, hasLength(versions));
      expect((await tester.runAsync(state))!, before);
      // Danach ist der Knopf wieder bereit: die Rückfrage kommt erneut.
      await tester.tap(key('plan_recalculate'));
      await tester.pumpAndSettle();
      expect(key('plan_recalculate_dialog'), findsOneWidget);
    });

    testWidgets('„Neu berechnen“: Doppeltipp rechnet nur einmal', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal()),
      ) as (StorageSession, FakeClock);
      final c = _HeldRecalc(session, clock);
      addTearDown(c.dispose);
      await _pump(tester, session: session, clock: clock, controller: c);
      await tester.ensureVisible(key('plan_recalculate'));
      // Zweimal tippen, bevor die Rückfrage steht.
      await tester.tap(key('plan_recalculate'));
      await tester.tap(key('plan_recalculate'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(key('plan_recalculate_dialog'), findsOneWidget);
      await tester.tap(key('plan_recalculate_confirm'));
      await tester.pump();
      expect(c.calls, 1);
      // Während der Rechnung ist der Knopf gesperrt.
      await tester.tap(key('plan_recalculate'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(key('plan_recalculate_dialog'), findsNothing);
      expect(c.calls, 1);
      c.hold.complete();
      await tester.pumpAndSettle();
      expect(c.calls, 1);
      expect(
        find.text('Plan neu berechnet. Bestätigte Termine bleiben.'),
        findsOneWidget,
      );
    });

    testWidgets('„Neu berechnen“ scheitert: Meldung, alter Plan bleibt', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal()),
      ) as (StorageSession, FakeClock);
      final c = _FailingRecalc(session, clock);
      addTearDown(c.dispose);
      await _pump(tester, session: session, clock: clock, controller: c);
      await tester.ensureVisible(key('plan_recalculate'));
      await tester.tap(key('plan_recalculate'));
      await tester.pumpAndSettle();
      await tester.tap(key('plan_recalculate_confirm'));
      await tester.pumpAndSettle();
      expect(c.calls, 1);
      expect(
        find.text(
          'Der Plan ließ sich gerade nicht neu berechnen. Dein bisheriger '
          'Plan bleibt.',
        ),
        findsOneWidget,
      );
      expect(key('plan_goal_card'), findsOneWidget);
    });

    for (final locale in ['de', 'en']) {
      for (final width in [320.0, 360.0, 411.0]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          testWidgets('Phasenleiste: jede Kurzform ganz lesbar ($locale, '
              '$width dp, Schrift $scale)', (tester) async {
            final (session, clock) = await tester.runAsync(
              () => _withPlan(_goal()),
            ) as (StorageSession, FakeClock);
            await _pump(
              tester,
              session: session,
              clock: clock,
              locale: locale,
              width: width,
              scale: scale,
            );
            for (final phase in PlanPhase.values) {
              final label = find.descendant(
                of: key('plan_phase_${phase.name}'),
                matching: find.byType(RichText),
              );
              expect(label, findsOneWidget, reason: phase.name);
              final paragraph = tester.renderObject<RenderParagraph>(label);
              expect(
                paragraph.didExceedMaxLines,
                isFalse,
                reason: '${phase.name} abgeschnitten',
              );
              expect(
                paragraph.size.width,
                greaterThanOrEqualTo(
                  paragraph.getMaxIntrinsicWidth(double.infinity) - 0.01,
                ),
                reason: '${phase.name} zu schmal',
              );
            }
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  });
  group('Geh-Lauf beenden auf der Plan-Seite (PAR-065)', () {
    Future<void> settle(WidgetTester tester) async {
      await observeFrames(tester, 5, frame: Duration.zero);
      await tester.pumpAndSettle();
    }

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(key('plan_menu'));
      await tester.pumpAndSettle();
    }

    Future<String> fingerprint(StorageSession session) async =>
        planUnitsFingerprint(
          await (session as PlanStorage).plans.unitsBetween(
            DateTime.utc(2000),
            planFarFuture,
          ),
        );

    testWidgets('ohne Geh-Lauf-Abfolge kein Menüeintrag', (tester) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal()),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session: session, clock: clock);
      await openMenu(tester);
      expect(key('plan_menu_report'), findsOneWidget);
      expect(key('plan_menu_walk_end'), findsNothing);
    });

    testWidgets('Abbrechen ändert weder Ziel noch Einheiten', (tester) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal(canRun30: ContinuousRun30.no)),
      ) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      final goals = (session as GoalStorage).goals;
      final before = (await tester.runAsync(() => fingerprint(session)))!;
      final versions = (await tester.runAsync(plans.history))!.length;
      final goal = (await tester.runAsync(goals.goal))!;
      await _pump(tester, session: session, clock: clock);
      await openMenu(tester);
      expect(find.text('30 min am Stück möglich'), findsOneWidget);
      await tester.tap(key('plan_menu_walk_end'));
      await tester.pumpAndSettle();
      expect(key('plan_walk_end_dialog'), findsOneWidget);
      expect(find.text('Geh-Lauf-Abfolge beenden?'), findsOneWidget);
      expect(
        find.textContaining('Die App leitet das nicht aus deinen Läufen ab.'),
        findsOneWidget,
      );
      await tester.tap(key('plan_walk_end_cancel'));
      await settle(tester);
      expect(key('plan_walk_end_dialog'), findsNothing);
      expect(key('plan_walk_end_result'), findsNothing);
      expect((await tester.runAsync(plans.history))!, hasLength(versions));
      expect((await tester.runAsync(() => fingerprint(session)))!, before);
      final after = (await tester.runAsync(goals.goal))!;
      expect(after.canRun30, goal.canRun30);
      expect(after.createdAt, goal.createdAt);
      // Die Aktion bleibt angeboten.
      await openMenu(tester);
      expect(key('plan_menu_walk_end'), findsOneWidget);
    });

    testWidgets('Bestätigen: neue Fassung, Erfolgsmeldung, Aktion entfällt', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(_goal(canRun30: ContinuousRun30.no)),
      ) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      final versions = (await tester.runAsync(plans.history))!.length;
      await _pump(tester, session: session, clock: clock);
      await openMenu(tester);
      await tester.tap(key('plan_menu_walk_end'));
      await tester.pumpAndSettle();
      await tester.tap(key('plan_walk_end_confirm'));
      await settle(tester);
      expect(
        find.text(
          'Die Geh-Lauf-Abfolge ist beendet. Ab heute stehen durchgehende '
          'Läufe im Plan.',
        ),
        findsOneWidget,
      );
      final history = (await tester.runAsync(plans.history))!;
      expect(history, hasLength(versions + 1));
      expect(history.last.reason, walkRunEndedReason);
      final future = (await tester.runAsync(
        () => plans.unitsBetween(_today, planFarFuture),
      ))!;
      expect(future.where((u) => u.kind == PlanUnitKind.walkRun), isEmpty);
      await openMenu(tester);
      expect(key('plan_menu_walk_end'), findsNothing);
    });

    for (final result in [
      PlanActionResult.failed,
      PlanActionResult.rejected,
      PlanActionResult.notFound,
    ]) {
      testWidgets('nicht gespeichert (${result.name}): Erklärung, keine '
          'Erfolgsmeldung', (tester) async {
        final (session, clock) = await tester.runAsync(
          () => _withPlan(_goal(canRun30: ContinuousRun30.no)),
        ) as (StorageSession, FakeClock);
        final c = _FailingWalkEnd(session, clock, result);
        addTearDown(c.dispose);
        await _pump(tester, session: session, clock: clock, controller: c);
        await openMenu(tester);
        await tester.tap(key('plan_menu_walk_end'));
        await tester.pumpAndSettle();
        await tester.tap(key('plan_walk_end_confirm'));
        await settle(tester);
        expect(c.calls, 1);
        expect(key('plan_walk_end_result'), findsOneWidget);
        expect(
          find.textContaining('Die Geh-Lauf-Abfolge ist beendet.'),
          findsNothing,
        );
        expect(find.textContaining('unverändert'), findsOneWidget);
      });
    }
  });
}

/// Wie [_Fixed], aber andere Wochen lassen sich nicht laden.
class _Failing extends _Fixed {
  _Failing(super.session, super.clock, super.fixed);
  @override
  Future<List<PlanUnit>> unitsBetween(DateTime from, DateTime to) =>
      Future.error(const StorageException(StorageFailure.notFound));
}

/// Controller, dessen „Neu berechnen“ scheitert.
/// Rechnet erst nach [hold] fertig (Doppeltipp-Schutz).
class _HeldRecalc extends PlanController {
  _HeldRecalc(StorageSession session, Clock clock)
    : super(
        session: session,
        clock: clock,
        reader: PlanDataReader(
          session: session,
          clock: clock,
          loadRuns: () async => const [],
        ),
      );
  int calls = 0;
  final hold = Completer<void>();
  @override
  Future<PlanActionResult> recalculate() async {
    calls++;
    await hold.future;
    return PlanActionResult.done;
  }
}

/// Fester Stand, zählt [reload] (Neuladen nach „Start“).
class _CountingReload extends _Fixed {
  _CountingReload(super.session, super.clock, super.fixed);
  int reloads = 0;
  @override
  Future<void> reload() async => reloads++;
}

class _FailingRecalc extends PlanController {
  _FailingRecalc(StorageSession session, Clock clock)
    : super(
        session: session,
        clock: clock,
        reader: PlanDataReader(
          session: session,
          clock: clock,
          loadRuns: () async => const [],
        ),
      );
  int calls = 0;
  @override
  Future<PlanActionResult> recalculate() async {
    calls++;
    return PlanActionResult.failed;
  }
}

/// Controller, dessen „30 min am Stück möglich“ nichts speichert.
class _FailingWalkEnd extends PlanController {
  _FailingWalkEnd(StorageSession session, Clock clock, this.result)
    : super(
        session: session,
        clock: clock,
        reader: PlanDataReader(
          session: session,
          clock: clock,
          loadRuns: () async => const [],
        ),
      );
  final PlanActionResult result;
  int calls = 0;
  @override
  Future<PlanActionResult> endWalkRun() async {
    calls++;
    return result;
  }
}
