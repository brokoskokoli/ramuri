import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/home/home_screen.dart';
import 'package:running_app/features/home/home_recovery.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_goal_form.dart';
import 'package:running_app/features/plan/plan_change_card.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/l10n/app_localizations_de.dart';
import 'package:running_app/l10n/app_localizations_en.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';

import 'app_harness.dart';
import 'history_summary_test.dart' show seedRun, text;

// WP23 Teil D2, „Heute“: wöchentliche Prüfung beim Öffnen, Karte „Erholung“
// (nur Texthinweis, ohne Auslöser ausgeblendet), „Locker laufen“, Pausenfrage
// (PAR-202), Erinnerung unter Warnsignal und Karte „Plan angepasst“. Alle
// Werte sind erfunden.

final Uint8List _appKey = Uint8List.fromList(List.filled(32, 7));

/// Mittwoch, 11.11.2026, mittags Ortszeit (Zone des Testprozesses).
final _now = DateTime(2026, 11, 11, 12);
final _created = DateTime(2026, 11, 2, 12); // Montag der Vorwoche

TrainingGoal _goal([
  ContinuousRun30 canRun30 = ContinuousRun30.yes,
  DateTime? target,
]) => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: target ?? DateTime.utc(2027, 3, 14),
  runDays: const {1, 3, 5},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: false,
  canRun30: canRun30,
);

PlanController _controller(Device d, StorageSession s) => PlanController(
  session: s,
  clock: d.clock,
  reader: PlanDataReader(
    session: s,
    clock: d.clock,
    loadRuns: () async => const [],
  ),
);

/// Speicher vor dem Start: Einrichtung erledigt, Ziel und erste Fassung an
/// [created]; danach gilt [_now]. Mit [checked] gilt die wöchentliche Prüfung
/// als erledigt (sonst ist sie fällig).
Future<StorageSession> _preopen(
  Device d, {
  bool plan = true,
  bool checked = true,
  ContinuousRun30 canRun30 = ContinuousRun30.yes,
  DateTime? target,
  DateTime? createdAt,
}) async {
  d.clock.set(createdAt ?? _created);
  final s = await d.storage.open(_appKey);
  await s.settings.set(SettingKeys.setupDone, '1', at: DateTime.utc(2026));
  if (plan) {
    final c = _controller(d, s);
    expect(await c.saveGoal(_goal(canRun30, target)), PlanActionResult.done);
    c.dispose();
  }
  d.clock.set(_now);
  if (checked && plan) {
    await s.settings.set(planLastCheckDayKey, '2026-11-11', at: _now);
  }
  return s;
}

/// Ein beendeter Lauf [daysAgo] Tage vor heute (mittags), optional mit
/// Befinden und Anstrengung.
Future<int> _run(
  StorageSession s,
  int daysAgo, {
  int minutes = 20,
  int? wellbeing,
  int? rpe,
}) async {
  final id = await seedRun(
    s,
    _now.subtract(Duration(days: daysAgo, hours: 1)),
    minutes: minutes,
  );
  if (wellbeing != null || rpe != null) {
    await s.subjective.save(id, RunSubjective(wellbeing: wellbeing, rpe: rpe));
  }
  return id;
}

/// Heute ist eine intensive Einheit geplant (statt der gespeicherten).
Future<void> _hardToday(StorageSession s) async {
  final plans = (s as PlanStorage).plans;
  final last = (await plans.history()).last;
  final all = await plans.unitsBetween(
    planDay(last.inputs.anchor),
    DateTime.utc(2028),
  );
  final today = DateTime.utc(2026, 11, 11);
  await plans.writeVersion(
    PlanVersionDraft(
      createdAt: _now,
      validFrom: today,
      trigger: last.trigger,
      reason: last.reason,
      version: last.version,
      inputs: last.inputs,
      summary: last.summary,
      units: [
        for (final u in all)
          if (!u.day.isBefore(today))
            PlanUnit(
              day: u.day,
              kind: isoDay(u.day) == isoDay(today)
                  ? PlanUnitKind.intervals
                  : u.kind,
              phase: u.phase,
              weekIndex: u.weekIndex,
              minutes: u.minutes,
              segments: u.segments,
            ),
      ],
      readState: planUnitsFingerprint(all),
    ),
  );
}

/// Heute ist eine Einheit [kind] geplant (statt der gespeicherten).
Future<void> _kindToday(StorageSession s, PlanUnitKind kind) async {
  final plans = (s as PlanStorage).plans;
  final last = (await plans.history()).last;
  final all = await plans.unitsBetween(
    planDay(last.inputs.anchor),
    DateTime.utc(2028),
  );
  final today = DateTime.utc(2026, 11, 11);
  await plans.writeVersion(
    PlanVersionDraft(
      createdAt: _now,
      validFrom: today,
      trigger: last.trigger,
      reason: last.reason,
      version: last.version,
      inputs: last.inputs,
      summary: last.summary,
      units: [
        for (final u in all)
          if (!u.day.isBefore(today))
            PlanUnit(
              day: u.day,
              kind: isoDay(u.day) == isoDay(today) ? kind : u.kind,
              phase: u.phase,
              weekIndex: u.weekIndex,
              minutes: u.minutes,
              segments: u.segments,
            ),
      ],
      readState: planUnitsFingerprint(all),
    ),
  );
}

/// Nachtrag „Kraft Beine/Hüfte“ [daysAgo] Tage vor heute (synthetisch).
Future<int> _legs(
  StorageSession s,
  int daysAgo,
  LegTrainingLevel level,
) async => (await s.manualTrainings.add(
  ManualTraining(
    day: DateTime.utc(2026, 11, 11).subtract(Duration(days: daysAgo)),
    kind: ManualTrainingKind.strengthLegs,
    duration: const Duration(minutes: 45),
    rpe: 8,
    legLevel: level,
  ),
)).id;

PlanRepository plansOf(StorageSession s) => (s as PlanStorage).plans;

Future<void> _pumpSettle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 6));
  await tester.pumpAndSettle();
}

Future<List<PlanVersionRecord>> _history(StorageSession s) =>
    (s as PlanStorage).plans.history();

void main() {
  group('wöchentliche Prüfung beim Öffnen von „Heute“ (FR-0158)', () {
    testWidgets('fällig: Heute prüft wie die Plan-Seite', (tester) async {
      final d = Device();
      final s = await _preopen(d, checked: false);
      expect(await s.settings.get(planLastCheckDayKey), '2026-11-02');
      await d.start(tester, const Locale('de'));
      expect(await s.settings.get(planLastCheckDayKey), '2026-11-11');
    });

    testWidgets('nicht fällig: Öffnen ändert nichts', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      final before = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      expect((await _history(s)).length, before);
    });
  });

  group('Karte „Erholung“', () {
    testWidgets('ohne Auslöser ausgeblendet, nie eine positive Meldung', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 2, rpe: 3, wellbeing: 4);
      await d.start(tester, const Locale('de'));
      expect(key('home_today_plan'), findsOneWidget);
      expect(key('home_recovery_card'), findsNothing);
      expect(find.text('Erholung'), findsNothing);
      expect(find.textContaining('erholt'), findsNothing);
    });

    for (final (name, dark, locale, width, scale) in [
      ('hell, de', false, 'de', 411.0, 1.0),
      ('dunkel, en, 320 dp, Schrift 2.0', true, 'en', 320.0, 2.0),
    ]) {
      testWidgets('niedriges Befinden: Text, Belege, ohne Zahl ($name)', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 2600);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        if (dark) {
          tester.platformDispatcher.platformBrightnessTestValue =
              Brightness.dark;
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
        }
        final d = Device();
        final s = await _preopen(d);
        await _run(s, 1, wellbeing: 1);
        await d.start(tester, Locale(locale));
        final de = locale == 'de';
        expect(key('home_recovery_card'), findsOneWidget);
        expect(
          text('home_recovery_text'),
          de
              ? 'Du hast dein Befinden beim letzten Lauf als niedrig '
                    'angegeben. Für heute wird ein lockerer Lauf oder ein '
                    'Ruhetag empfohlen.'
              : 'You rated how you felt on your last run as low. An easy run '
                    'or a rest day is recommended for today.',
        );
        expect(find.text(de ? 'Erholung' : 'Recovery'), findsNothing);
        // Die Stufe steht in der Überschrift (FR-0105, WP34 D1).
        expect(
          find.text(de ? 'ERHOLUNG · BASIS' : 'RECOVERY · BASIC'),
          findsOneWidget,
        );
        // Keine Zahl auf der Karte.
        final card = find.descendant(
          of: key('home_recovery_card'),
          matching: find.byType(Text),
        );
        for (final t in tester.widgetList<Text>(card)) {
          expect(RegExp(r'\d').hasMatch(t.data ?? ''), isFalse);
        }
        await tester.ensureVisible(key('home_recovery_basis'));
        expect(
          tester.getSize(key('home_recovery_basis')).height,
          greaterThanOrEqualTo(48),
        );
        await tester.tap(key('home_recovery_basis'));
        await tester.pumpAndSettle();
        expect(key('home_recovery_basis_dialog'), findsOneWidget);
        expect(
          text('home_recovery_basis_0'),
          de
              ? 'Befinden beim letzten Lauf: sehr schlecht, gestern.'
              : 'How you felt on the last run: very bad, yesterday.',
        );
        expect(tester.takeException(), isNull);
        await tester.tap(key('home_recovery_basis_close'));
        await tester.pumpAndSettle();
        expect(key('home_recovery_basis_dialog'), findsNothing);
      });
    }

    testWidgets('Pause nach Zusage „alles erfasst“: Text mit Tagen und Beleg', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 9);
      await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
      await d.start(tester, const Locale('de'));
      expect(
        text('home_recovery_text'),
        startsWith('Dein letztes erfasstes Training liegt 9 Tage zurück.'),
      );
      // Mit der Zusage keine Pausenfrage (PAR-202).
      expect(key('home_pause_card'), findsNothing);
      await tester.tap(key('home_recovery_basis'));
      await tester.pumpAndSettle();
      expect(find.text('Du hast zugesagt, alles zu erfassen.'), findsOneWidget);
    });

    testWidgets('Pause mit Kraft-Nachtrag danach: Text endet mit dem Satz '
        'zum Krafttraining (DEC-0077)', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 9);
      await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
      final day = DateTime(_now.year, _now.month, _now.day - 2);
      await s.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(day.year, day.month, day.day),
          kind: ManualTrainingKind.strengthLegs,
          duration: const Duration(minutes: 50),
          rpe: 7,
          legLevel: LegTrainingLevel.hard,
        ),
      );
      await d.start(tester, const Locale('de'));
      expect(
        text('home_recovery_text'),
        allOf(
          startsWith('Dein letztes erfasstes Training liegt 9 Tage zurück.'),
          endsWith(' Krafttraining zählt dafür nicht mit.'),
        ),
      );
    });

    group('Satz zum Krafttraining an allen drei Pausentexten (PAR-180, '
        'PAR-181, DEC-0077)', () {
      Hint hint(HintCode code, {bool? strength, bool restarted = true}) => Hint(
        code: code,
        action: code == HintCode.longPause && restarted
            ? HintAction.newStart
            : null,
        evidence: [
          Evidence(EvidenceKey.daysSinceTraining, 60),
          Evidence(EvidenceKey.planRestarted, restarted),
          if (strength != null)
            Evidence(EvidenceKey.strengthSinceTraining, strength),
        ],
      );
      for (final (lang, l, sentence) in [
        ('de', AppLocalizationsDe(), 'Krafttraining zählt dafür nicht mit.'),
        ('en', AppLocalizationsEn(), 'Strength training does not count here.'),
      ]) {
        final variants = {
          'Neustart (PAR-180)': hint(HintCode.pause, strength: true),
          'Plan blieb (PAR-180)': hint(
            HintCode.pause,
            strength: true,
            restarted: false,
          ),
          'neuer Einstieg (PAR-181)': hint(HintCode.longPause, strength: true),
          'Plan blieb (PAR-181)': hint(
            HintCode.longPause,
            strength: true,
            restarted: false,
          ),
        };
        for (final MapEntry(key: name, value: h) in variants.entries) {
          test('$lang, $name: mit Kraft angehängt, ohne nicht', () {
            final withS = recoveryHintText(l, h);
            expect(withS, endsWith(' $sentence'));
            final plain = Hint(
              code: h.code,
              action: h.action,
              evidence: [
                for (final e in h.evidence)
                  if (e.key != EvidenceKey.strengthSinceTraining) e,
              ],
            );
            final without = recoveryHintText(l, plain);
            expect(without, isNot(contains(sentence)));
            expect(withS, '$without $sentence');
            final no = Hint(
              code: h.code,
              action: h.action,
              evidence: [
                ...plain.evidence,
                Evidence(EvidenceKey.strengthSinceTraining, false),
              ],
            );
            expect(recoveryHintText(l, no), without);
          });
        }
      }
    });

    testWidgets(
      'Zusage „alles erfasst“: Neustart beim Öffnen, einmal je Pause, '
      'Text nennt ihn',
      (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _run(s, 12, minutes: 30);
        await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
        final before = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        final h = await _history(s);
        expect(h.length, before + 1);
        expect(h.last.trigger, PlanTrigger.pause);
        expect(
          text('home_recovery_text'),
          contains('Der Plan beginnt deshalb ruhiger'),
        );
        // Erneutes Öffnen (Heute und Plan): keine weitere Fassung.
        final c = _controller(d, s);
        await c.open();
        c.dispose();
        expect((await _history(s)).length, before + 1);
      },
    );

    testWidgets(
      'Zusage „alles erfasst“ in der Geh-Lauf-Abfolge: kein Neustart, '
      'Text ohne Aussage über den Plan',
      (tester) async {
        final d = Device();
        final s = await _preopen(d, canRun30: ContinuousRun30.no);
        await _run(s, 12, minutes: 30);
        await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
        final before = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        expect((await _history(s)).length, before);
        expect(
          text('home_recovery_text'),
          'Dein letztes erfasstes Training liegt 12 Tage zurück. '
          'Starte ruhig und hole Ausgefallenes nicht nach.',
        );
      },
    );

    testWidgets(
      'lange Pause (PAR-181): vorläufig Stufe 2 statt altem Plan, Wortlaut der '
      'Spezifikation, Knopf zur Wahl; die Wahl ersetzt die Vorgabe',
      (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _run(s, 70, minutes: 30);
        await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
        final before = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        // Sichere Vorgabe bis zur Wahl: Stufe 2 (2 Wochen ohne harte Einheit).
        var h = await _history(s);
        expect(h.length, before + 1);
        expect(h.last.trigger, PlanTrigger.pause);
        final noHard = h.last.inputs.noHardUntil!;
        expect(noHard.difference(h.last.inputs.anchor).inDays, 13);
        expect(
          text('home_recovery_text'),
          'Dein letztes erfasstes Training liegt 70 Tage zurück. '
          'Wir schlagen dir einen neuen Einstieg vor. '
          'Du kannst dabei wählen, wie du startest.',
        );
        expect(
          tester.getSize(key('home_recovery_new_start')).height,
          greaterThanOrEqualTo(48),
        );
        // Doppeltipp öffnet das Formular nur einmal.
        final open = tester
            .widget<RecoveryCardView>(find.byType(RecoveryCardView))
            .onNewStart!;
        open();
        open();
        await tester.pumpAndSettle();
        expect(
          find.byType(PlanGoalFormScreen, skipOffstage: false),
          findsOneWidget,
        );
        expect(text('plan_form_title'), 'Neuer Einstieg');
        expect(
          text('plan_form_stand_new_start'),
          'Nach der langen Pause: Wie ist dein heutiger Stand? '
          'Der Plan beginnt damit neu.',
        );
        // Der Stand wird neu gefragt, nicht übernommen.
        expect(key('plan_form_weekly'), findsOneWidget);
        expect(
          tester.widget<TextField>(key('plan_form_weekly')).controller!.text,
          isEmpty,
        );
        await tester.enterText(key('plan_form_weekly'), '75');
        await tester.pumpAndSettle();
        await tester.ensureVisible(key('plan_form_check'));
        await tester.tap(key('plan_form_check'));
        await _pumpSettle(tester);
        await tester.ensureVisible(key('plan_form_save'));
        await tester.tap(key('plan_form_save'));
        await _pumpSettle(tester);
        h = await _history(s);
        expect(h.length, before + 2);
        expect(h.last.trigger, PlanTrigger.goalChange);
        expect(h.last.inputs.startWeeklyMinutes, 75);
        // Die Wahl ersetzt die Vorgabe: keine Sperre für harte Einheiten mehr.
        expect(h.last.inputs.noHardUntil, isNull);
        final goal = (await (s as GoalStorage).goals.goal())!;
        expect(goal.currentWeeklySeconds, 75 * 60);
        // Gewählt: kein Knopf mehr, keine Aussage über den Plan.
        expect(key('home_recovery_new_start'), findsNothing);
        expect(
          text('home_recovery_text'),
          'Dein letztes erfasstes Training liegt 70 Tage zurück. '
          'Starte ruhig und hole Ausgefallenes nicht nach.',
        );
      },
    );

    testWidgets(
      'neuer Einstieg ohne möglichen Neustart (Plan beginnt in dieser Woche): '
      'der Text zum Stand sagt nichts über den Plan',
      (tester) async {
        final d = Device();
        final s = await _preopen(d, createdAt: _now);
        await _run(s, 70, minutes: 30);
        await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
        await d.start(tester, const Locale('de'));
        await tester.tap(key('home_recovery_new_start'));
        await tester.pumpAndSettle();
        expect(
          text('plan_form_stand_new_start'),
          'Nach der langen Pause: Wie ist dein heutiger Stand?',
        );
      },
    );

    testWidgets('lange Pause: „Ja“ der Pausenfrage setzt die vorläufige '
        'Vorgabe, der Einstieg bleibt wählbar', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 70, minutes: 30);
      final before = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      await tester.tap(key('home_pause_yes'));
      await _pumpSettle(tester);
      final h = await _history(s);
      expect(h.length, before + 1);
      expect(h.last.trigger, PlanTrigger.pause);
      expect(key('home_recovery_new_start'), findsOneWidget);
    });

    testWidgets(
      '„Locker laufen“ ersetzt die heutige Einheit nach Bestätigung',
      (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _hardToday(s);
        await _run(s, 1, wellbeing: 1);
        await d.start(tester, const Locale('de'));
        expect(key('home_recovery_easy'), findsOneWidget);
        expect(
          tester.getSize(key('home_recovery_easy')).height,
          greaterThanOrEqualTo(48),
        );
        // Abbrechen ändert nichts.
        await tester.tap(key('home_recovery_easy'));
        await tester.pumpAndSettle();
        expect(key('home_easy_dialog'), findsOneWidget);
        await tester.tap(key('home_easy_cancel'));
        await tester.pumpAndSettle();
        var unit = (await (s as PlanStorage).plans.unitOn(
          DateTime.utc(2026, 11, 11),
        ))!;
        expect(unit.kind, PlanUnitKind.intervals);
        // Bestätigen ersetzt.
        await tester.tap(key('home_recovery_easy'));
        await tester.pumpAndSettle();
        await tester.tap(key('home_easy_confirm'));
        await tester.pumpAndSettle();
        unit = (await plansOf(s).unitOn(DateTime.utc(2026, 11, 11)))!;
        expect(unit.kind, PlanUnitKind.easy);
        expect(key('home_recovery_easy'), findsNothing);
      },
    );

    testWidgets('ohne offene Einheit heute kein Knopf „Locker laufen“', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d);
      final unit = (await (s as PlanStorage).plans.unitOn(
        DateTime.utc(2026, 11, 11),
      ))!;
      await plansOf(s).assignRun(
        unit.id!,
        await _run(s, 0, minutes: 10, wellbeing: 1),
        expectedRunId: null,
      );
      await _run(s, 1, wellbeing: 1);
      await d.start(tester, const Locale('de'));
      expect(key('home_recovery_card'), findsOneWidget);
      expect(key('home_recovery_easy'), findsNothing);
    });
  });

  group('Beintraining auf „Heute“ (PAR-240, PAR-241)', () {
    const text1 =
        'Du hast gestern ein hartes Beintraining eingetragen. Für heute '
        'wird ein lockerer Lauf empfohlen. Die geplante Einheit kannst du auf '
        'einen anderen Tag legen.';
    const text2 =
        'Du hast gestern ein hartes Beintraining eingetragen. Den langen '
        'Lauf heute kannst du kürzen oder auf einen anderen Tag legen.';
    const text240 =
        'Du hast gestern ein hartes Beintraining eingetragen. Den lockeren '
        'Lauf heute kannst du ruhig langsamer laufen.';

    Future<void> adaptive(StorageSession s) =>
        SettingsPlanAdaptationStore(s.settings)
            .set(PlanAdaptationMode.adaptive, at: _now);

    testWidgets('„fix“, harte Einheit nach „hart“ gestern: Text 1 mit „Locker '
        'laufen“; Bestätigen ersetzt die Einheit wie bei PAR-179', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d);
      await _hardToday(s);
      await _legs(s, 1, LegTrainingLevel.hard);
      final versions = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      expect(text('home_recovery_text'), text1);
      // „fix“: Öffnen ändert den Plan nicht.
      expect(await _history(s), hasLength(versions));
      await tester.tap(key('home_recovery_easy'));
      await tester.pumpAndSettle();
      await tester.tap(key('home_easy_confirm'));
      await tester.pumpAndSettle();
      final unit = (await plansOf(s).unitOn(DateTime.utc(2026, 11, 11)))!;
      expect(unit.kind, PlanUnitKind.easy);
    });

    for (final adapt in [false, true]) {
      final mode = adapt ? 'adaptiv' : 'fix';
      testWidgets('$mode, lockerer Lauf nach „hart“ gestern: PAR-240 ohne '
          'Knopf, der Plan bleibt', (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _kindToday(s, PlanUnitKind.easy);
        if (adapt) await adaptive(s);
        await _legs(s, 1, LegTrainingLevel.hard);
        final versions = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        expect(text('home_recovery_text'), text240);
        expect(key('home_recovery_easy'), findsNothing);
        expect(await _history(s), hasLength(versions));
      });

      testWidgets('$mode, langer Lauf nach „hart“ gestern: nur Text 2 ohne '
          'Knopf, der lange Lauf bleibt', (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _kindToday(s, PlanUnitKind.long);
        if (adapt) await adaptive(s);
        await _legs(s, 1, LegTrainingLevel.hard);
        await d.start(tester, const Locale('de'));
        expect(text('home_recovery_text'), text2);
        expect(key('home_recovery_easy'), findsNothing);
        final unit = (await plansOf(s).unitOn(DateTime.utc(2026, 11, 11)))!;
        expect(unit.kind, PlanUnitKind.long);
      });
    }

    testWidgets('„adaptiv“, harte Einheit nach „hart“ gestern: Öffnen lockert '
        'sie (Grund legTraining), auf „Heute“ steht PAR-240', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _hardToday(s);
      await adaptive(s);
      await _legs(s, 1, LegTrainingLevel.hard);
      await d.start(tester, const Locale('de'));
      await _pumpSettle(tester);
      final unit = (await plansOf(s).unitOn(DateTime.utc(2026, 11, 11)))!;
      expect(unit.kind, PlanUnitKind.easy);
      expect((await _history(s)).last.reason, planReasonLegTraining);
      expect(text('home_recovery_text'), text240);
      expect(key('home_recovery_easy'), findsNothing);
    });

    test('Begründung der Fassung (PAR-241 Text 3): Stufe, Tag der Angabe und '
        'Tag der Einheit, nur ab Beginn der Fassung', () {
      PlanVersionRecord version(List<(DateTime, LegTrainingLevel)> eased) =>
          PlanVersionRecord(
            id: 2,
            goalId: 1,
            createdAt: _now,
            validFrom: DateTime.utc(2026, 11, 11),
            trigger: PlanTrigger.feedback,
            reason: planReasonLegTraining,
            version: const PlanVersion(),
            inputsJson: '{}',
            summaryJson: jsonEncode({
              planRecoveryKey: [
                for (final (day, level) in eased)
                  RecoveryEased.legTraining(
                    unit: WarningHeld(
                      day: day,
                      kind: PlanUnitKind.intervals,
                      fixed: PlanUnitFixed.none,
                      pinned: false,
                    ),
                    leg: LegRestCause(
                      trainingDay: DateTime.utc(2026, 11, 10),
                      level: level,
                    ),
                  ).toJson(),
              ],
            }),
          );
      String reason(PlanVersionRecord v) => planChangeReasonText(
        AppLocalizationsDe(),
        explainPlanChange(v),
        v,
        previous: null,
      );
      expect(
        reason(
          version([
            (DateTime.utc(2026, 11, 10), LegTrainingLevel.hard),
            (DateTime.utc(2026, 11, 12), LegTrainingLevel.hard),
          ]),
        ),
        'Nach deinem harten Beintraining am Di., 10. Nov. ist die harte '
        'Einheit am Do., 12. Nov. ein lockerer Lauf.',
      );
      expect(
        reason(
          version([(DateTime.utc(2026, 11, 11), LegTrainingLevel.moderate)]),
        ),
        'Nach deinem mittleren Beintraining am Di., 10. Nov. ist die harte '
        'Einheit am Mi., 11. Nov. ein lockerer Lauf.',
      );
      // Lockerung entfallen (Nachtrag geändert oder gelöscht).
      expect(reason(version(const [])), 'Der Plan wurde neu berechnet.');
    });

    group('Texte (de, en) mit Tag und Stufe, ohne Wörter aus PAR-174', () {
      final forbidden = RegExp(
        r'erholt|ermüdet|erholungszustand|sicher|verletzungsrisiko|'
        r'überlastung|recovered|rested|fatigued|\bsafe|injury|overload|'
        r'\bfit\b|verletz|muskelschaden|muscle damage',
        caseSensitive: false,
      );
      Hint hint(HintCode code, int days, String level, PlanUnitKind kind) =>
          Hint(
            code: code,
            action: null,
            evidence: [
              Evidence(EvidenceKey.legTrainingDaysAgo, days),
              Evidence(EvidenceKey.legTrainingLevel, level),
              Evidence(EvidenceKey.plannedKind, kind.name),
            ],
          );

      test('de: gestern/vorgestern, mittel/hart', () {
        final l = AppLocalizationsDe();
        for (final (days, word) in [(1, 'gestern'), (2, 'vorgestern')]) {
          for (final (level, adj) in [
            ('moderate', 'mittleres'),
            ('hard', 'hartes'),
          ]) {
            expect(
              recoveryHintText(
                l,
                hint(HintCode.legTraining, days, level, PlanUnitKind.tempo),
              ),
              'Du hast $word ein $adj Beintraining eingetragen. Für heute '
              'wird ein lockerer Lauf empfohlen. Die geplante Einheit kannst '
              'du auf einen anderen Tag legen.',
            );
            expect(
              recoveryHintText(
                l,
                hint(HintCode.legTraining, days, level, PlanUnitKind.long),
              ),
              'Du hast $word ein $adj Beintraining eingetragen. Den langen '
              'Lauf heute kannst du kürzen oder auf einen anderen Tag legen.',
            );
          }
        }
        expect(
          l.planAdaptReasonLegTraining('moderate', 'A', 'B'),
          'Nach deinem mittleren Beintraining am A ist die harte Einheit am B '
          'ein lockerer Lauf.',
        );
      });

      test('en: yesterday/the day before yesterday, moderate/hard', () {
        final l = AppLocalizationsEn();
        for (final (days, word) in [
          (1, 'yesterday'),
          (2, 'the day before yesterday'),
        ]) {
          for (final level in ['moderate', 'hard']) {
            for (final kind in [PlanUnitKind.tempo, PlanUnitKind.long]) {
              final t = recoveryHintText(
                l,
                hint(HintCode.legTraining, days, level, kind),
              );
              expect(t, contains('a $level leg workout $word.'));
              expect(
                t,
                contains(kind == PlanUnitKind.long ? 'long run' : 'easy run'),
              );
            }
          }
        }
        expect(
          l.recoveryLegTrainingEasyRun,
          'You logged a hard leg workout yesterday. You can take today’s '
          'easy run more slowly.',
        );
      });

      for (final l in <AppLocalizations>[
        AppLocalizationsDe(),
        AppLocalizationsEn(),
      ]) {
        test('${l.localeName}: keine Wörter aus PAR-174', () {
          final texts = [
            for (final days in [1, 2])
              for (final level in ['moderate', 'hard'])
                for (final kind in [PlanUnitKind.intervals, PlanUnitKind.long])
                  recoveryHintText(
                    l,
                    hint(HintCode.legTraining, days, level, kind),
                  ),
            l.recoveryLegTrainingEasyRun,
            for (final level in ['moderate', 'hard']) ...[
              l.recoveryEvLegTraining('1.1.', level),
              l.planAdaptReasonLegTraining(level, '1.1.', '2.1.'),
            ],
          ];
          expect(texts, hasLength(13));
          for (final t in texts) {
            expect(forbidden.hasMatch(t), isFalse, reason: t);
          }
          expect(forbidden.hasMatch('Du bist erholt.'), isTrue);
        });
      }
    });
  });

  group('Morgenfrage „Beine“ auf „Heute“ (PAR-244)', () {
    const text1 =
        'Du hast deine Beine heute als schlechter als sonst angegeben. Du '
        'kannst die Einheit heute auch locker laufen oder kürzen.';
    const text2 =
        'Du hast deine Beine heute als viel schlechter als sonst angegeben. '
        'Für heute wird ein lockerer Lauf empfohlen. Die geplante Einheit '
        'kannst du auf einen anderen Tag legen.';
    const text3 =
        'Du hast deine Beine heute als viel schlechter als sonst angegeben. '
        'Den langen Lauf heute kannst du kürzen oder auf einen anderen Tag '
        'legen.';
    const text4 =
        'Du hast deine Beine heute als viel schlechter als sonst angegeben, '
        'deshalb ist die harte Einheit heute ein lockerer Lauf.';
    final today = DateTime.utc(2026, 11, 11);

    Future<void> adaptive(StorageSession s) =>
        SettingsPlanAdaptationStore(s.settings)
            .set(PlanAdaptationMode.adaptive, at: _now);
    Future<void> feel(StorageSession s, LegFeeling? f) =>
        (s as LegFeelingStorage).legFeelings.setLegFeeling(today, f);

    testWidgets('„fix“, harte Einheit, Angabe 5: Text 2 mit „Locker '
        'laufen“, Beleg nur die Stufe; Bestätigen ersetzt die Einheit wie '
        'bei PAR-179', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _hardToday(s);
      await feel(s, LegFeeling.muchWorse);
      final versions = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      expect(text('home_recovery_text'), text2);
      expect(await _history(s), hasLength(versions));
      await tester.ensureVisible(key('home_recovery_basis'));
      await tester.tap(key('home_recovery_basis'));
      await tester.pumpAndSettle();
      expect(
        text('home_recovery_basis_0'),
        'Beine heute angegeben: Stufe 5 von 5.',
      );
      expect(key('home_recovery_basis_1'), findsNothing);
      await tester.tap(key('home_recovery_basis_close'));
      await tester.pumpAndSettle();
      await tester.tap(key('home_recovery_easy'));
      await tester.pumpAndSettle();
      await tester.tap(key('home_easy_confirm'));
      await tester.pumpAndSettle();
      expect((await plansOf(s).unitOn(today))!.kind, PlanUnitKind.easy);
    });

    Future<void> tapLevel(WidgetTester tester, int n) async {
      await tester.ensureVisible(key('home_legs_level_$n'));
      await tester.tap(key('home_legs_level_$n'));
      await _pumpSettle(tester);
    }

    testWidgets('„fix“, harte Einheit: Tippen auf Stufe 5 zeigt Text 2 mit '
        '„Locker laufen“ ohne Neustart, Stufe 4 Text 1, Löschen nimmt ihn '
        'weg; der Plan bleibt', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _hardToday(s);
      final versions = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      await _pumpSettle(tester);
      expect(key('home_recovery_easy'), findsNothing);
      await tapLevel(tester, 5);
      expect(key('home_recovery_text'), findsOne);
      expect(text('home_recovery_text'), text2);
      expect(key('home_recovery_easy'), findsOne);
      await tapLevel(tester, 4);
      expect(text('home_recovery_text'), text1);
      await tapLevel(tester, 4);
      expect(key('home_recovery_easy'), findsNothing);
      expect(find.text(text1), findsNothing);
      expect(await _history(s), hasLength(versions));
      expect((await plansOf(s).unitOn(today))!.kind, PlanUnitKind.intervals);
    });

    for (final adapt in [false, true]) {
      final mode = adapt ? 'adaptiv' : 'fix';
      testWidgets('$mode, harte Einheit, Angabe 4: Text 1 mit „Locker '
          'laufen“, der Plan bleibt', (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _hardToday(s);
        if (adapt) await adaptive(s);
        await feel(s, LegFeeling.worse);
        final versions = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        await _pumpSettle(tester);
        expect(text('home_recovery_text'), text1);
        expect(key('home_recovery_easy'), findsOne);
        expect(await _history(s), hasLength(versions));
        expect((await plansOf(s).unitOn(today))!.kind, PlanUnitKind.intervals);
      });

      for (final (f, t) in [
        (LegFeeling.worse, text1),
        (LegFeeling.muchWorse, text3),
      ]) {
        testWidgets('$mode, langer Lauf, Angabe ${f.level}: Text ohne Knopf, '
            'der lange Lauf bleibt', (tester) async {
          final d = Device();
          final s = await _preopen(d);
          await _kindToday(s, PlanUnitKind.long);
          if (adapt) await adaptive(s);
          await feel(s, f);
          await d.start(tester, const Locale('de'));
          await _pumpSettle(tester);
          expect(text('home_recovery_text'), t);
          expect(key('home_recovery_easy'), findsNothing);
          expect((await plansOf(s).unitOn(today))!.kind, PlanUnitKind.long);
        });
      }

      testWidgets('$mode, harte Einheit, Angabe 3: keine Karte, der Plan '
          'bleibt', (tester) async {
        final d = Device();
        final s = await _preopen(d);
        await _hardToday(s);
        if (adapt) await adaptive(s);
        await feel(s, LegFeeling.usual);
        final versions = (await _history(s)).length;
        await d.start(tester, const Locale('de'));
        await _pumpSettle(tester);
        expect(key('home_recovery_text'), findsNothing);
        expect(await _history(s), hasLength(versions));
      });
    }

    testWidgets('„adaptiv“, harte Einheit, Angabe 5: Öffnen lockert sie '
        '(Grund legFeeling), kein Hinweis', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _hardToday(s);
      await adaptive(s);
      await feel(s, LegFeeling.muchWorse);
      await d.start(tester, const Locale('de'));
      await _pumpSettle(tester);
      expect((await plansOf(s).unitOn(today))!.kind, PlanUnitKind.easy);
      expect((await _history(s)).last.reason, planReasonLegFeeling);
      expect(key('home_recovery_text'), findsNothing);
    });

    test('Begründung der Fassung (Text 4); kam die Einheit zurück, der '
        'allgemeine Satz; als zusätzliche Lockerung bei anderem Grund '
        'ebenfalls Text 4', () {
      PlanVersionRecord version(
        String reason,
        bool eased, {
        List<DateTime>? days,
      }) => PlanVersionRecord(
        id: 2,
        goalId: 1,
        createdAt: _now,
        validFrom: today,
        trigger: PlanTrigger.feedback,
        reason: reason,
        version: const PlanVersion(),
        inputsJson: '{}',
        summaryJson: jsonEncode({
          planRecoveryKey: [
            if (eased)
              for (final day in days ?? [today])
                RecoveryEased.legFeeling(
                  unit: WarningHeld(
                    day: day,
                    kind: PlanUnitKind.intervals,
                    fixed: PlanUnitFixed.none,
                    pinned: false,
                  ),
                  feeling: LegFeeling.muchWorse,
                ).toJson(),
          ],
        }),
      );
      String reason(PlanVersionRecord v) => planChangeReasonText(
        AppLocalizationsDe(),
        explainPlanChange(v),
        v,
        previous: null,
      );
      expect(reason(version(planReasonLegFeeling, true)), text4);
      expect(
        reason(version(planReasonLegFeeling, false)),
        'Der Plan wurde neu berechnet.',
      );
      expect(reason(version(planReasonReadiness, true)), contains(text4));
      final yesterday = today.subtract(const Duration(days: 1));
      // Lockerung nur vor dem Gültigkeitsbeginn: der allgemeine Satz.
      expect(
        reason(version(planReasonLegFeeling, true, days: [yesterday])),
        'Der Plan wurde neu berechnet.',
      );
      // Mehrere neue Lockerungen nach der Morgenfrage: Text 4 nur einmal.
      expect(
        text4.allMatches(
          reason(
            version(
              planReasonReadiness,
              true,
              days: [today, today.add(const Duration(days: 1))],
            ),
          ),
        ),
        hasLength(1),
      );
    });

    test('Texte de wörtlich, en übersetzt; keine Wörter aus PAR-174', () {
      final forbidden = RegExp(
        r'erholt|ermüdet|erholungszustand|sicher|verletzungsrisiko|'
        r'überlastung|recovered|rested|fatigued|\bsafe|injury|overload|'
        r'\bfit\b|verletz|muskelschaden|muscle damage|diagnos',
        caseSensitive: false,
      );
      Hint hint(int level, HintAction? action) => Hint(
        code: HintCode.legFeeling,
        action: action,
        evidence: [Evidence(EvidenceKey.legFeelingLevel, level)],
      );
      final de = AppLocalizationsDe();
      expect(recoveryHintText(de, hint(4, HintAction.easyRun)), text1);
      expect(recoveryHintText(de, hint(4, null)), text1);
      expect(recoveryHintText(de, hint(5, HintAction.easyRun)), text2);
      expect(recoveryHintText(de, hint(5, null)), text3);
      expect(de.planAdaptReasonLegFeeling, text4);
      final en = AppLocalizationsEn();
      expect(
        recoveryHintText(en, hint(5, HintAction.easyRun)),
        'You rated your legs as much worse than usual today. An easy run is '
        'recommended for today. You can move the planned session to another '
        'day.',
      );
      for (final l in <AppLocalizations>[de, en]) {
        final texts = [
          recoveryHintText(l, hint(4, HintAction.easyRun)),
          recoveryHintText(l, hint(5, HintAction.easyRun)),
          recoveryHintText(l, hint(5, null)),
          l.recoveryEvLegFeeling(5),
          l.planAdaptReasonLegFeeling,
        ];
        for (final t in texts) {
          expect(forbidden.hasMatch(t), isFalse, reason: t);
        }
      }
    });
  });

  group('Worauf beruht die heutige Einheit (FR-0179)', () {
    testWidgets('Heute zeigt die Belege zur geplanten Einheit', (tester) async {
      final d = Device();
      await _preopen(d);
      await d.start(tester, const Locale('de'));
      expect(key('home_today_unit'), findsOneWidget);
      await tester.ensureVisible(key('home_today_why'));
      expect(
        tester.getSize(key('home_today_why')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(key('home_today_why'));
      await tester.pumpAndSettle();
      expect(
        text('home_recovery_basis_0'),
        allOf(
          startsWith('Die Einheit „'),
          contains('steht für heute in deinem Plan'),
          // Keine Läufe in der Fassung: sie werden nicht genannt.
          isNot(contains('erfassten Läufen')),
        ),
      );
      await tester.tap(key('home_recovery_basis_close'));
      await tester.pumpAndSettle();
      expect(key('home_recovery_basis_dialog'), findsNothing);
    });

    test('mit Läufen in der Fassung nennt der Text sie', () {
      final unit = PlanUnit(
        day: DateTime.utc(2026, 11, 11),
        kind: PlanUnitKind.easy,
        phase: PlanPhase.build,
        weekIndex: 0,
        minutes: 30,
        segments: const [],
      );
      final l = AppLocalizationsDe();
      expect(
        trainingBasisLines(l, unit, withRuns: true)!.single,
        contains('erfassten Läufen'),
      );
      expect(
        trainingBasisLines(l, unit, withRuns: false)!.single,
        isNot(contains('Läufen')),
      );
    });

    testWidgets('ohne Plan kein Einstieg', (tester) async {
      final d = Device();
      await _preopen(d, plan: false);
      await d.start(tester, const Locale('de'));
      expect(key('home_today_why'), findsNothing);
    });
  });

  group('Pausenfrage (PAR-202)', () {
    testWidgets('unter 7 Tagen keine Frage', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 7);
      await _run(s, 6);
      await d.start(tester, const Locale('de'));
      // Der neueste Lauf gilt: 6 Tage, noch keine Frage.
      expect(key('home_pause_card'), findsNothing);
    });

    testWidgets('ab 7 Tagen ohne Training: Frage, „Nein“ ändert nichts und '
        'sie kommt nicht wieder', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 8);
      final before = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      expect(text('home_pause_text'), contains('8 Tage'));
      expect(
        tester.getSize(key('home_pause_no')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(key('home_pause_no'));
      await _pumpSettle(tester);
      expect(key('home_pause_card'), findsNothing);
      expect((await _history(s)).length, before);
      final a = await WarningState(s.settings).pauseAnswer();
      expect(a!.paused, isFalse);
      final q = await HintService(session: s, clock: d.clock).pauseQuestion();
      expect(q, isNull);
    });

    testWidgets('Neuaufbau der Seite (setState) blendet die Karte nicht aus', (
      tester,
    ) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 8);
      await d.start(tester, const Locale('de'));
      expect(key('home_pause_card'), findsOneWidget);
      // Jeder setState (z. B. `_busy` bei einer Aktion) baut `_cards` neu auf;
      // ein Future in `build` fiele dabei auf „wartet“ zurück und blendete die
      // Karte samt Knöpfen für ein Bild aus.
      final state = tester.state(find.byType(HomeScreen));
      // ignore: invalid_use_of_protected_member
      state.setState(() {});
      await tester.pump();
      expect(key('home_pause_card'), findsOneWidget);
      expect(key('home_pause_no'), findsOneWidget);
    });

    testWidgets('„Ja“ startet den Plan neu (Auslöser pause) und merkt die '
        'Antwort', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 12, minutes: 30);
      final before = (await _history(s)).length;
      await d.start(tester, const Locale('de'));
      expect(key('home_pause_card'), findsOneWidget);
      await tester.tap(key('home_pause_yes'));
      await _pumpSettle(tester);
      final h = await _history(s);
      expect(h.length, before + 1);
      expect(h.last.trigger, PlanTrigger.pause);
      expect(key('home_pause_card'), findsNothing);
      final a = await WarningState(s.settings).pauseAnswer();
      expect(a!.paused, isTrue);
      // Die Pause ist bestätigt: der Hinweis PAR-180 steht auf der Karte.
      expect(
        text('home_recovery_text'),
        startsWith('Dein letztes erfasstes Training liegt 12 Tage zurück.'),
      );
    });

    testWidgets('nach „alles erfasst“ keine Frage', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 10);
      await LoadSettings.saveAllRecorded(s.settings, true, at: _now);
      await d.start(tester, const Locale('de'));
      expect(key('home_pause_card'), findsNothing);
    });

    testWidgets('unter Warnsignal keine Frage', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await _run(s, 10);
      await (s as WarningStorage).warning.set(
        WarningSignal(
          reportedOn: DateTime.utc(2026, 11, 10),
          source: WarningSource.manual,
        ),
      );
      await d.start(tester, const Locale('de'));
      expect(key('home_pause_card'), findsNothing);
    });
  });

  group('Warnsignal und „Plan angepasst“ auf „Heute“', () {
    testWidgets('Erinnerung nach 7 Tagen, Warntext, keine zweite Karte; '
        'Aufheben zeigt „Plan angepasst“ bis „Verstanden“', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      d.clock.set(DateTime(2026, 11, 4, 12));
      final c = _controller(d, s);
      expect(await c.reportWarning(), PlanActionResult.done);
      c.dispose();
      d.clock.set(_now);
      await s.settings.set(planLastCheckDayKey, '2026-11-11', at: _now);

      await d.start(tester, const Locale('de'));
      // Fester Text aus FR-0203, Erinnerung, aber nicht die Karte mit dem
      // Grund „warning“.
      expect(
        text('home_recovery_text'),
        endsWith('Diese App stellt keine Diagnose.'),
      );
      expect(key('home_warning_reminder'), findsOneWidget);
      expect(key('plan_change_card'), findsNothing);
      expect(key('home_pause_card'), findsNothing);

      await tester.ensureVisible(key('home_warning_lift'));
      expect(
        tester.getSize(key('home_warning_lift')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(key('home_warning_lift'));
      await _pumpSettle(tester);
      expect(key('home_warning_reminder'), findsNothing);
      expect(key('home_recovery_card'), findsNothing);
      expect(key('plan_change_card'), findsOneWidget);
      expect(
        text('plan_change_reason'),
        'Du hast die Meldung aufgehoben, deshalb gilt dein Plan wieder.',
      );
      await tester.tap(key('plan_change_seen'));
      await _pumpSettle(tester);
      expect(key('plan_change_card'), findsNothing);
      final seen = await WarningState(s.settings).planChangeSeen();
      expect(seen, (await _history(s)).last.id);
    });

    testWidgets('vor 7 Tagen keine Erinnerung', (tester) async {
      final d = Device();
      final s = await _preopen(d);
      await (s as WarningStorage).warning.set(
        WarningSignal(
          reportedOn: DateTime.utc(2026, 11, 5),
          source: WarningSource.manual,
        ),
      );
      await d.start(tester, const Locale('de'));
      expect(key('home_recovery_card'), findsOneWidget);
      expect(key('home_warning_reminder'), findsNothing);
    });
  });
}
