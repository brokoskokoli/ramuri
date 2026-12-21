import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:running_app/features/plan/plan_change_card.dart';
import 'package:running_app/l10n/app_localizations_de.dart';
import 'package:running_app/l10n/app_localizations_en.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';
import 'package:running_app/features/plan/plan_screen.dart';
import 'package:running_app/features/settings/app_settings.dart';
import 'package:running_app/offload_scope.dart';

import 'app_harness.dart';
import 'support/settle_storage.dart';

/// WP23 Teil C2: Karte „Plan angepasst“ (PAR-204, FR-0170), Verlauf der
/// Änderungen und Vorschlag „Woche wiederholen“ (PAR-140).

final Uint8List _k = Uint8List.fromList(List.generate(32, (i) => i));
final _now = DateTime(2026, 11, 11, 12); // Mittwoch

Finder key(String k) => find.byKey(Key(k));

TrainingGoal _goal({ContinuousRun30 canRun30 = ContinuousRun30.yes}) =>
    TrainingGoal(
      type: GoalType.distance,
      distance: GoalDistance.tenKilometers,
      targetDate: DateTime.utc(2027, 3, 14),
      runDays: const {2, 4, 6},
      maxSessionSeconds: 7200,
      weeklyCapSeconds: 240 * 60.0,
      createdAt: DateTime.utc(2026, 11, 1),
      hardSessionEnabled: false,
      canRun30: canRun30,
    );

PlanController _controller(StorageSession s, Clock c) => PlanController(
  session: s,
  clock: c,
  reader: PlanDataReader(session: s, clock: c, loadRuns: () async => const []),
);

Future<(StorageSession, FakeClock)> _withPlan({
  ContinuousRun30 canRun30 = ContinuousRun30.yes,
}) async {
  final session = await FakeStorage().open(_k);
  final clock = LocalFakeClock(_now);
  final c = _controller(session, clock);
  expect(await c.saveGoal(_goal(canRun30: canRun30)), PlanActionResult.done);
  c.dispose();
  return (session, clock);
}

Future<void> _pump(
  WidgetTester tester,
  StorageSession session,
  Clock clock, {
  Brightness brightness = Brightness.light,
  String locale = 'de',
  double scale = 1,
  double width = 411,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final settings = await AppSettings.load(session.settings, clock);
  final holder = AppSettingsHolder()..attach(settings);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    OffloadScope(
      offload: inlineOffload,
      child: AppSettingsScope(
        holder: holder,
        child: localizedApp(
          locale: Locale(locale),
          brightness: brightness,
          home: PlanScreen(session: session, clock: clock),
        ),
      ),
    ),
  );
  await _settle(tester);
}

/// Speicher zu Ende kommen lassen (fünf Frames ohne Echtzeit-Pausen), dann
/// die Animationen.
Future<void> _settle(WidgetTester tester) async {
  await observeFrames(tester, 5, frame: Duration.zero);
  await tester.pumpAndSettle();
}

Future<void> _report(WidgetTester tester) async {
  await tester.tap(key('plan_menu'));
  await tester.pumpAndSettle();
  await tester.tap(key('plan_menu_report'));
  await tester.pumpAndSettle();
  await tester.tap(key('plan_warning_confirm'));
  await _settle(tester);
  // Die Rückmeldung (Snackbar) verdeckt sonst die Karte.
  await tester.pump(const Duration(seconds: 8));
  await tester.pumpAndSettle();
}

/// Meldet und hebt wieder auf: Die Karte zeigt dann den Grund `warningLifted`
/// (unter Warnsignal ist der Grund `warning` ausgeblendet, K58 D2).
Future<void> _reportAndLift(WidgetTester tester) async {
  await _report(tester);
  await tester.ensureVisible(key('plan_warning_lift'));
  await tester.tap(key('plan_warning_lift'));
  await _settle(tester);
  await tester.pump(const Duration(seconds: 8));
  await tester.pumpAndSettle();
}

/// Eine kleinere Fassung (ohne „larger“) direkt im Speicher.
Future<PlanVersionRecord> _writeMinor(
  PlanRepository plans, {
  required DateTime at,
  PlanTrigger trigger = PlanTrigger.weekly,
  PlanInputs? inputs,
  bool larger = false,
}) async {
  final last = (await plans.history()).last;
  final use = inputs ?? last.inputs.copyWith(today: at);
  return plans.writeVersion(
    PlanVersionDraft(
      createdAt: at,
      validFrom: at,
      trigger: trigger,
      reason: trigger.name,
      version: last.version,
      inputs: use,
      summary: {'larger': larger, 'changedUnitCount': larger ? 2 : 0},
      units: const [],
      readState: planUnitsFingerprint(
        await plans.unitsBetween(use.anchor, planFarFuture),
      ),
    ),
  );
}

void main() {
  group('Karte „Plan angepasst“', () {
    testWidgets('erst bei größerer Änderung, bis „Verstanden“, dann wieder '
        'bei einer neuen', (tester) async {
      final (session, clock) =
          await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      await _pump(tester, session, clock);
      // Die erste Fassung ist keine Änderung.
      expect(key('plan_change_card'), findsNothing);

      await _report(tester);
      // Unter Warnsignal trägt das Banner den Grund: keine zweite Karte.
      expect(key('plan_warning_banner'), findsOneWidget);
      expect(key('plan_change_card'), findsNothing);
      await tester.ensureVisible(key('plan_warning_lift'));
      await tester.tap(key('plan_warning_lift'));
      await _settle(tester);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(key('plan_change_card'), findsOneWidget);
      expect(
        find.text(
          'Du hast die Meldung aufgehoben, deshalb gilt dein Plan wieder.',
        ),
        findsOneWidget,
      );
      // Ohne Terminverschiebung: nur Verstanden und Verlauf.
      expect(key('plan_change_seen'), findsOneWidget);
      expect(
        tester.getSize(key('plan_change_seen')).height,
        greaterThanOrEqualTo(48),
      );

      await tester.tap(key('plan_change_seen'));
      await _settle(tester);
      expect(key('plan_change_card'), findsNothing);
      final seen = await tester.runAsync(
        () => WarningState(session.settings).planChangeSeen(),
      );
      expect(seen, (await tester.runAsync(plans.history))!.last.id);

      // Neuer Aufbau: bleibt weg.
      await _pump(tester, session, clock);
      expect(key('plan_change_card'), findsNothing);

      // Eine neue größere Änderung zeigt sie wieder.
      await tester.runAsync(() => _writeMinor(plans, at: _now, larger: true));
      await _pump(tester, session, clock);
      expect(key('plan_change_card'), findsOneWidget);
      expect(
        find.text('Die wöchentliche Prüfung hat den Plan angepasst.'),
        findsOneWidget,
      );
    });

    testWidgets('eine kleinere Fassung zeigt keine Karte, steht aber im '
        'Verlauf', (tester) async {
      final (session, clock) =
          await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      await tester.runAsync(() => _writeMinor(plans, at: _now));
      await _pump(tester, session, clock);
      expect(key('plan_change_card'), findsNothing);

      await tester.tap(key('plan_menu'));
      await tester.pumpAndSettle();
      await tester.tap(key('plan_menu_history'));
      await _settle(tester);
      expect(key('plan_history'), findsOneWidget);
      final h = (await tester.runAsync(plans.history))!;
      expect(h, hasLength(2));
      for (final v in h) {
        expect(key('plan_history_${v.id}'), findsOneWidget);
      }
      // Weder die erste noch die kleinere Fassung gilt als größere Änderung.
      expect(find.text('Größere Änderung'), findsNothing);
      expect(find.text('Der Plan wurde angelegt.'), findsOneWidget);
      expect(
        find.text('Die wöchentliche Prüfung hat den Plan angepasst.'),
        findsOneWidget,
      );
    });

    testWidgets('Verlauf: größere Änderung gekennzeichnet, Öffnen gilt als '
        'gesehen', (tester) async {
      final (session, clock) =
          await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
      await _pump(tester, session, clock);
      await _reportAndLift(tester);
      expect(key('plan_change_card'), findsOneWidget);
      await tester.tap(key('plan_change_history'));
      await _settle(tester);
      final h = (await tester.runAsync(
        (session as PlanStorage).plans.history,
      ))!;
      expect(key('plan_history_larger_${h.last.id}'), findsOneWidget);
      expect(key('plan_history_larger_${h.first.id}'), findsNothing);
      expect(find.textContaining('Wochenzeit'), findsWidgets);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await _settle(tester);
      expect(key('plan_history'), findsNothing);
      expect(key('plan_change_card'), findsNothing);
    });

    testWidgets('Anteil der Wochenzeit nur, wenn die Fassung ihn selbst '
        'gesetzt hat', (tester) async {
      final (session, clock) =
          await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
      final plans = (session as PlanStorage).plans;
      final first = (await tester.runAsync(plans.history))!.first;
      final monday = DateTime.utc(2026, 11, 9);
      final own = first.inputs.copyWith(
        anchor: monday,
        today: _now,
        lastWeekMinutes: 100,
        achievedShare: 0.4,
      );
      await tester.runAsync(
        () => _writeMinor(plans, at: _now, inputs: own, larger: true),
      );
      await _pump(tester, session, clock);
      expect(key('plan_change_card'), findsOneWidget);
      expect(
        find.textContaining('Du hast 40 % der geplanten Wochenzeit geschafft'),
        findsOneWidget,
      );
      // Veralteter Anteil (Anker einer früheren Woche): kein Prozentsatz.
      final stale = own.copyWith(anchor: DateTime.utc(2026, 11, 2));
      await tester.runAsync(
        () => _writeMinor(plans, at: _now, inputs: stale, larger: true),
      );
      await _pump(tester, session, clock);
      expect(find.textContaining('geschafft'), findsNothing);
      expect(
        find.text('Die wöchentliche Prüfung hat den Plan angepasst.'),
        findsOneWidget,
      );
    });

    for (final (name, brightness, locale, scale, width) in [
      ('dunkel, 320 dp, Schrift 2.0', Brightness.dark, 'de', 2.0, 320.0),
      ('hell, en', Brightness.light, 'en', 1.0, 411.0),
    ]) {
      testWidgets('Karte und Verlauf: $name', (tester) async {
        final (session, clock) =
            await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
        await _pump(
          tester,
          session,
          clock,
          brightness: brightness,
          locale: locale,
          scale: scale,
          width: width,
        );
        await _reportAndLift(tester);
        expect(key('plan_change_card'), findsOneWidget);
        await tester.ensureVisible(key('plan_change_history'));
        for (final k in ['plan_change_seen', 'plan_change_history']) {
          expect(tester.getSize(key(k)).height, greaterThanOrEqualTo(48));
        }
        expect(tester.takeException(), isNull);
        await tester.tap(key('plan_change_history'));
        await _settle(tester);
        expect(key('plan_history'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (locale == 'en') {
          expect(find.text('History of changes'), findsWidgets);
        }
      });
    }
  });

  group('Grund der Wochenanpassung in Karte und Verlauf', () {
    // Echte Fassung der Wochenprüfung aus dem Controller: Plan seit 11.11.,
    // geöffnet Dienstag 24.11., bewertet wird die Woche 16.-22.11.
    final tuesday = DateTime(2026, 11, 24, 12);

    /// [share]: Anteil der geplanten Wochenzeit als freier Lauf am Sa 21.11.
    /// (`null`: kein Lauf); [wellbeing]: Befinden dieses Laufs.
    Future<(StorageSession, FakeClock, PlanVersionRecord)> weekly({
      double? share,
      int? wellbeing,
    }) async {
      final (session, clock) = await _withPlan();
      final runs = <RunFigures>[];
      final c = PlanController(
        session: session,
        clock: clock,
        reader: PlanDataReader(
          session: session,
          clock: clock,
          loadRuns: () async => runs,
        ),
      );
      final plans = (session as PlanStorage).plans;
      if (share != null) {
        final monday = DateTime.utc(2026, 11, 16);
        final planned = (await plans.unitsBetween(
          monday,
          monday.add(const Duration(days: 6)),
        )).fold<int>(0, (a, u) => a + u.minutes);
        final start = DateTime.utc(2026, 11, 21, 8);
        final minutes = (planned * share).round();
        final r = await session.runs.create(startedAt: start);
        await session.runs.setState(
          r.id,
          RunState.finished,
          endedAt: start.add(Duration(minutes: minutes)),
          endedUtcOffset: Duration.zero,
        );
        if (wellbeing != null) {
          await session.subjective.save(
            r.id,
            RunSubjective(wellbeing: wellbeing),
          );
        }
        runs.add(
          RunFigures(
            runId: r.id,
            endedAt: start.add(Duration(minutes: minutes)),
            day: '2026-11-21',
            movingTime: Duration(minutes: minutes),
          ),
        );
      }
      clock.set(tuesday);
      final before = (await plans.history()).length;
      await c.open();
      c.dispose();
      final h = await plans.history();
      expect(h, hasLength(before + 1));
      expect(h.last.trigger, PlanTrigger.weekly);
      return (session, clock, h.last);
    }

    for (final (name, share, wellbeing, reason, de, en) in [
      (
        'repeatWeek',
        null,
        null,
        'repeatWeek',
        'Du hast 0 % der geplanten Wochenzeit geschafft, deshalb bleibt die '
            'Wochenzeit auf dem Stand der letzten Woche.',
        'You completed 0 % of the planned weekly time, so the weekly time '
            'stays at last week\'s level.',
      ),
      (
        'noIncrease',
        0.65,
        null,
        'noIncrease',
        'Du hast 65 % der geplanten Wochenzeit geschafft, deshalb wird die '
            'Wochenzeit vorerst nicht gesteigert.',
        'You completed 65 % of the planned weekly time, so the weekly time '
            'is not increased for now.',
      ),
      (
        'fatigue',
        1.0,
        2,
        'fatigue',
        'Nach deinen letzten Angaben zu Anstrengung oder Befinden ist die '
            'Wochenzeit niedriger und diese Woche gibt es keine harte Einheit.',
        'Based on your latest notes on effort or how you felt, the weekly '
            'time is lower and there is no hard session this week.',
      ),
    ]) {
      for (final (locale, text) in [('de', de), ('en', en)]) {
        testWidgets('$name ($locale): eigener Text in Karte und Verlauf', (
          tester,
        ) async {
          final (session, clock, v) = await tester.runAsync(
            () => weekly(share: share, wellbeing: wellbeing),
          ) as (StorageSession, FakeClock, PlanVersionRecord);
          expect(v.reason, reason);
          await _pump(tester, session, clock, locale: locale);
          expect(key('plan_change_card'), findsOneWidget);
          expect(
            find.descendant(
              of: key('plan_change_card'),
              matching: find.text(text),
            ),
            findsOneWidget,
          );
          await tester.ensureVisible(key('plan_change_history'));
          await tester.tap(key('plan_change_history'));
          await _settle(tester);
          expect(find.text(text), findsWidgets);
          expect(
            find.text(
              locale == 'de'
                  ? 'Der Plan wurde neu berechnet.'
                  : 'The plan was recalculated.',
            ),
            findsNothing,
          );
        });
      }
    }
  });

  test(
    'Zieländerung mit Wochenbewertung: Satz nennt Ziel und Gründe',
    () async {
      final (session, clock) = await _withPlan();
      final plans = (session as PlanStorage).plans;
      clock.set(DateTime(2026, 11, 24, 12));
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
      c.dispose();
      final v = (await plans.history()).last;
      const e = Explanation(
        kind: ExplanationKind.planChange,
        code: 'goalChange,repeatWeek',
        evidence: [],
      );
      expect(
        planChangeReasonText(AppLocalizationsDe(), e, v, previous: null),
        'Dein Ziel hat sich geändert, deshalb wurde der Plan neu berechnet. '
        'Du hast 0 % der geplanten Wochenzeit geschafft, deshalb bleibt die '
        'Wochenzeit auf dem Stand der letzten Woche.',
      );
      expect(
        planChangeReasonText(AppLocalizationsEn(), e, v, previous: null),
        'Your goal changed, so the plan was recalculated. You completed 0 % '
        "of the planned weekly time, so the weekly time stays at last week's "
        'level.',
      );
    },
  );

  test('Grund „30 min am Stück möglich“: eigener Satz (de, en)', () async {
    final (session, _) = await _withPlan();
    final v = (await (session as PlanStorage).plans.history()).last;
    const e = Explanation(
      kind: ExplanationKind.planChange,
      code: walkRunEndedReason,
      evidence: [],
    );
    expect(
      planChangeReasonText(AppLocalizationsDe(), e, v, previous: null),
      'Du hast bestätigt, dass du 30 Minuten am Stück laufen kannst. Die '
      'Geh-Lauf-Abfolge ist beendet.',
    );
    expect(
      planChangeReasonText(AppLocalizationsEn(), e, v, previous: null),
      'You confirmed that you can run for 30 minutes without a break. The '
      'walk-run program has ended.',
    );
  });

  test('Regelversion mit Wochenbewertung: Satz nennt die Gründe der '
      'Bewertung, nicht „Sonstiges“', () async {
    final (session, clock) = await _withPlan();
    final plans = (session as PlanStorage).plans;
    final v = (await plans.history()).last;
    const e = Explanation(
      kind: ExplanationKind.planChange,
      code: 'ruleVersion,repeatWeek',
      evidence: [],
    );
    final withWeek = planChangeReasonText(
      AppLocalizationsDe(),
      e,
      v,
      previous: null,
    );
    const plain = Explanation(
      kind: ExplanationKind.planChange,
      code: 'repeatWeek',
      evidence: [],
    );
    expect(
      withWeek,
      planChangeReasonText(AppLocalizationsDe(), plain, v, previous: null),
    );
    expect(
      withWeek,
      isNot(
        planChangeReasonText(
          AppLocalizationsDe(),
          const Explanation(
            kind: ExplanationKind.planChange,
            code: 'ruleVersion,unbekannt',
            evidence: [],
          ),
          v,
          previous: null,
        ),
      ),
    );
  });

  group('Geh-Lauf: Woche wiederholen (PAR-140)', () {
    Future<(StorageSession, FakeClock)> walkRun(WidgetTester tester) async {
      final r = await tester.runAsync(
        () => _withPlan(canRun30: ContinuousRun30.no),
      ) as (StorageSession, FakeClock);
      // Programmwoche 1 (3 Einheiten Do, Sa, Di) liegt hinter uns.
      r.$2.advance(const Duration(days: 7));
      return r;
    }

    testWidgets('Woche vorbei, zu wenig absolviert: Vorschlag, Annahme '
        'beginnt die Woche neu', (tester) async {
      final (session, clock) = await walkRun(tester);
      final plans = (session as PlanStorage).plans;
      await _pump(tester, session, clock);
      expect(key('plan_walk_repeat_card'), findsOneWidget);
      expect(
        find.textContaining('Woche 1 der Geh-Lauf-Abfolge'),
        findsOneWidget,
      );
      expect(find.textContaining('0 von 3'), findsOneWidget);
      final before = (await tester.runAsync(plans.history))!;

      await tester.ensureVisible(key('plan_walk_repeat_yes'));
      expect(
        tester.getSize(key('plan_walk_repeat_yes')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(key('plan_walk_repeat_yes'));
      await _settle(tester);
      final h = (await tester.runAsync(plans.history))!;
      expect(h, hasLength(before.length + 1));
      expect(h.last.reason, 'walkRunRepeat');
      expect(h.last.inputs.walkRunStart, const WalkRunPosition(0));
      final today = DateTime.utc(2026, 11, 18);
      final units = (await tester.runAsync(
        () => plans.unitsBetween(today, planFarFuture),
      ))!;
      final walk = [
        for (final u in units)
          if (u.kind == PlanUnitKind.walkRun) u,
      ];
      expect(walk, isNotEmpty);
      // Die erste neue Einheit ist wieder Einheit 1 von Woche 1.
      final first = (await tester.runAsync(
        () => plans.unitsBetween(
          DateTime.utc(2026, 11, 12),
          DateTime.utc(2026, 11, 12),
        ),
      ))!;
      expect(first.single.kind, PlanUnitKind.walkRun);
      expect(walk.first.segments.length, first.single.segments.length);
      expect(walk.first.minutes, first.single.minutes);
      // Danach kein weiterer Vorschlag für dieselbe Woche.
      expect(key('plan_walk_repeat_card'), findsNothing);
    });

    testWidgets('Ablehnen ändert den Plan nicht und bleibt gemerkt', (
      tester,
    ) async {
      final (session, clock) = await walkRun(tester);
      final plans = (session as PlanStorage).plans;
      await _pump(tester, session, clock);
      final before = (await tester.runAsync(plans.history))!.length;
      await tester.ensureVisible(key('plan_walk_repeat_no'));
      await tester.tap(key('plan_walk_repeat_no'));
      await _settle(tester);
      expect(key('plan_walk_repeat_card'), findsNothing);
      expect((await tester.runAsync(plans.history))!.length, before);
      await _pump(tester, session, clock);
      expect(key('plan_walk_repeat_card'), findsNothing);
    });

    testWidgets('mitten in der Woche und ohne Geh-Lauf: kein Vorschlag', (
      tester,
    ) async {
      final (session, clock) = await tester.runAsync(
        () => _withPlan(canRun30: ContinuousRun30.no),
      ) as (StorageSession, FakeClock);
      await _pump(tester, session, clock);
      expect(key('plan_walk_repeat_card'), findsNothing);
      final (s2, c2) =
          await tester.runAsync(_withPlan) as (StorageSession, FakeClock);
      c2.advance(const Duration(days: 7));
      await _pump(tester, s2, c2);
      expect(key('plan_walk_repeat_card'), findsNothing);
    });

    for (final (lang, dark, scale) in [('de', false, 1.0), ('en', true, 2.0)]) {
      testWidgets('vor Woche 5, Lauf 3: Karte nennt Lauf 2 ($lang)', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final proposal = WalkRunWeekProposal(
          suggestion: const WalkRunRepeatSuggestion(
            WalkRunRepeatScope.session,
            WalkRunPosition(4, 1),
          ),
          lastDay: DateTime.utc(2026, 11, 14),
          doneCount: 2,
          sessionCount: 3,
        );
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: localizedApp(
              locale: Locale(lang),
              brightness: dark ? Brightness.dark : Brightness.light,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: PlanWalkRepeatCard(
                    proposal: proposal,
                    onAccept: () {},
                    onDecline: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(lang == 'de' ? 'Lauf 2 wiederholen?' : 'Repeat run 2?'),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            lang == 'de'
                ? 'Woche 5 der Geh-Lauf-Abfolge: Dein zweiter Lauf'
                : 'Week 5 of the walk-run programme: Your second run',
          ),
          findsOneWidget,
        );
        expect(
          find.text(lang == 'de' ? 'Lauf 2 wiederholen' : 'Repeat run 2'),
          findsOneWidget,
        );
        expect(
          tester.getSize(key('plan_walk_repeat_yes')).height,
          greaterThanOrEqualTo(48),
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Begründung neuer Lockerungen in Karte und Verlauf (FR-0224, '
      'PAR-241 Text 3, PAR-173)', () {
    // Synthetische Fassungen: Beintraining „hart“ am Sonntag, Prüfung am
    // Montag. Nur Stufe und Tage, keine Messwerte.
    final sunday = DateTime.utc(2026, 11, 15);
    final monday = DateTime.utc(2026, 11, 16);
    final tuesday = DateTime.utc(2026, 11, 17);
    WarningHeld held(DateTime day) => WarningHeld(
      day: day,
      kind: PlanUnitKind.intervals,
      fixed: PlanUnitFixed.none,
      pinned: false,
    );
    Map<String, Object?> leg(DateTime day) => RecoveryEased.legTraining(
      unit: held(day),
      leg: LegRestCause(trainingDay: sunday, level: LegTrainingLevel.hard),
    ).toJson();
    Map<String, Object?> low(DateTime day) => RecoveryEased(
      unit: held(day),
      band: ReadinessBand.recoveryAdvised,
      drivers: const [ReadinessFactorId.sleep],
    ).toJson();
    PlanVersionRecord rec(
      int id,
      PlanTrigger trigger,
      String reason,
      DateTime validFrom,
      List<Map<String, Object?>> eased,
    ) => PlanVersionRecord(
      id: id,
      goalId: 1,
      createdAt: validFrom.add(Duration(hours: id)),
      validFrom: validFrom,
      trigger: trigger,
      reason: reason,
      version: const PlanVersion(),
      inputsJson: '{}',
      summaryJson: jsonEncode({'larger': true, planRecoveryKey: eased}),
    );
    final created = rec(
      1,
      PlanTrigger.create,
      'create',
      DateTime.utc(2026, 11, 9),
      const [],
    );

    Future<String> cardText(
      WidgetTester tester,
      List<PlanVersionRecord> history,
      String locale,
    ) async {
      await tester.pumpWidget(
        localizedApp(
          locale: Locale(locale),
          home: Scaffold(
            body: PlanChangeCard(
              notice: planChangeNotice(history)!,
              onSeen: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<Text>(key('plan_change_reason')).data!;
    }

    Future<void> openHistory(
      WidgetTester tester,
      List<PlanVersionRecord> history,
    ) async {
      tester.view.physicalSize = const Size(411, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        localizedApp(home: PlanHistoryScreen(load: () async => history)),
      );
      await tester.pumpAndSettle();
    }

    Finder inRow(int id, String text) =>
        find.descendant(of: key('plan_history_$id'), matching: find.text(text));

    const weeklyDe =
        'Die wöchentliche Prüfung hat den Plan angepasst. '
        'Nach deinem harten Beintraining am So., 15. Nov. ist die harte '
        'Einheit am Mo., 16. Nov. ein lockerer Lauf. '
        'Nach deinem harten Beintraining am So., 15. Nov. ist die harte '
        'Einheit am Di., 17. Nov. ein lockerer Lauf.';
    const weeklyEn =
        'The weekly check adjusted the plan. '
        'After your hard leg workout on Sun, Nov 15, the hard session on '
        'Mon, Nov 16 is an easy run. '
        'After your hard leg workout on Sun, Nov 15, the hard session on '
        'Tue, Nov 17 is an easy run.';

    testWidgets('Wochenprüfung mit Lockerung nach PAR-241: Satz der '
        'Wochenprüfung, danach Text 3 je Einheit (de, en)', (tester) async {
      final weekly = rec(2, PlanTrigger.weekly, 'weekly', monday, [
        leg(monday),
        leg(tuesday),
      ]);
      expect(await cardText(tester, [created, weekly], 'de'), weeklyDe);
      expect(await cardText(tester, [created, weekly], 'en'), weeklyEn);
    });

    testWidgets('Wochenprüfung mit Lockerung nach PAR-173: Satz der '
        'Wochenprüfung, danach einmal die Begründung', (tester) async {
      final weekly = rec(2, PlanTrigger.weekly, 'weekly', monday, [
        low(monday),
        low(tuesday),
      ]);
      expect(
        await cardText(tester, [created, weekly], 'de'),
        '${AppLocalizationsDe().planChangeReasonWeekly} '
        '${AppLocalizationsDe().planAdaptReasonReadiness}',
      );
      expect(
        await cardText(tester, [created, weekly], 'en'),
        '${AppLocalizationsEn().planChangeReasonWeekly} '
        '${AppLocalizationsEn().planAdaptReasonReadiness}',
      );
    });

    testWidgets('Fassung „run“ nach „legTraining“ mit derselben Lockerung: '
        'nur der Satz zum Lauf, Text 3 nicht noch einmal', (tester) async {
      final legVersion = rec(
        2,
        PlanTrigger.feedback,
        planReasonLegTraining,
        monday,
        [leg(monday)],
      );
      final run = rec(3, PlanTrigger.run, 'run', monday, [leg(monday)]);
      expect(
        await cardText(tester, [created, legVersion, run], 'de'),
        AppLocalizationsDe().planChangeReasonRun,
      );
      // Eine neue Lockerung in derselben Fassung nennt sie dagegen.
      final runNew = rec(3, PlanTrigger.run, 'run', monday, [
        leg(monday),
        leg(tuesday),
      ]);
      expect(
        await cardText(tester, [created, legVersion, runNew], 'de'),
        '${AppLocalizationsDe().planChangeReasonRun} '
        'Nach deinem harten Beintraining am So., 15. Nov. ist die harte '
        'Einheit am Di., 17. Nov. ein lockerer Lauf.',
      );
    });

    testWidgets('Fassung „legTraining“ und „readiness“: Text wie bisher, '
        'ohne Dopplung', (tester) async {
      final legVersion = rec(
        2,
        PlanTrigger.feedback,
        planReasonLegTraining,
        monday,
        [leg(monday)],
      );
      expect(
        await cardText(tester, [created, legVersion], 'de'),
        'Nach deinem harten Beintraining am So., 15. Nov. ist die harte '
        'Einheit am Mo., 16. Nov. ein lockerer Lauf.',
      );
      final readiness = rec(
        2,
        PlanTrigger.feedback,
        planReasonReadiness,
        monday,
        [low(monday)],
      );
      expect(
        await cardText(tester, [created, readiness], 'de'),
        AppLocalizationsDe().planAdaptReasonReadiness,
      );
    });

    testWidgets('Verlauf: die Fassung „weekly“ zeigt dieselben Sätze wie die '
        'Karte; die weitertragende Fassung keinen Text 3', (tester) async {
      final weekly = rec(2, PlanTrigger.weekly, 'weekly', monday, [
        leg(monday),
        leg(tuesday),
      ]);
      final run = rec(3, PlanTrigger.run, 'run', monday, [
        leg(monday),
        leg(tuesday),
      ]);
      await openHistory(tester, [created, weekly, run]);
      expect(inRow(2, weeklyDe), findsOneWidget);
      expect(
        inRow(3, AppLocalizationsDe().planChangeReasonRun),
        findsOneWidget,
      );
      expect(
        find.textContaining('Beintraining'),
        findsOneWidget,
        reason: 'nur die Fassung „weekly“ nennt die Lockerung',
      );
    });

    testWidgets('die Sätze nennen nur Stufe und Tage, keine Messwerte', (
      tester,
    ) async {
      // Datumsdaten der Sprachen wie in der App laden.
      await tester.pumpWidget(localizedApp(home: const SizedBox()));
      await tester.pumpWidget(
        localizedApp(locale: const Locale('en'), home: const SizedBox()),
      );
      await tester.pumpAndSettle();
      final weekly = rec(2, PlanTrigger.weekly, 'weekly', monday, [
        leg(monday),
        low(tuesday),
      ]);
      for (final l in [AppLocalizationsDe(), AppLocalizationsEn()]) {
        final text = planChangeReasonText(
          l,
          explainPlanChange(weekly),
          weekly,
          previous: created,
        );
        final format = DateFormat.MMMEd(l.localeName);
        final rest = [
          sunday,
          monday,
        ].fold(text, (t, d) => t.replaceAll(format.format(d), ''));
        expect(rest, isNot(matches(RegExp(r'\d'))), reason: text);
        expect(text, contains(l.planAdaptReasonReadiness));
      }
    });
  });
}
