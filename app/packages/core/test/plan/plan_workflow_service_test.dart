import 'dart:async';

import 'package:core/core.dart';
import 'package:test/test.dart';

import 'workflow_env.dart';

/// Abläufe des Plans ohne Oberfläche ([PlanWorkflowService]): Prüfung beim
/// Öffnen, Wochenprüfung (PAR-201), Heilung bei Warnsignal (FR-0203) und
/// Erholungsprüfung (PAR-173, nur bei „adaptiv“, FR-0216). Synthetische
/// Daten: Ziel, Läufe und Readiness-Bänder sind ausgedacht.

void main() {
  group('Prüfung beim Öffnen: Wochenprüfung und Regelversion', () {
    Future<WorkflowEnv> withOld(
      PlanVersion v, {
      required String lastCheck,
    }) async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowGoal().createdAt);
      await writeWorkflowVersion(e, v, workflowDay(-7));
      await e.session.settings.set(
        planLastCheckDayKey,
        lastCheck,
        at: workflowNow,
      );
      return e;
    }

    test('fällig und alte Regelversion: Auslöser ruleVersion', () async {
      final e = await withOld(
        const PlanVersion(method: 'alte-methode'),
        lastCheck: workflowDayText(workflowDay(-7)),
      );
      expect((await e.runDue()).kind, PlanDueKind.weekly);
      final h = await e.plans.history();
      expect(h, hasLength(2));
      expect(h.last.trigger, PlanTrigger.ruleVersion);
      expect(h.last.version.isCurrent, isTrue);
      expect(h.last.validFrom, workflowToday);
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        workflowDayText(workflowToday),
      );
    });

    test('alte Regelversion, gleiche Einheiten: neue Fassung ohne Änderung, '
        'Prüftag gesetzt, erneute Prüfung schreibt nichts', () async {
      final e = await WorkflowEnv.open();
      await e.saveGoal(workflowGoal());
      final units = await e.plans.unitsBetween(workflowToday, planFarFuture);
      await downgradeLast(e);
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(workflowDay(-7)),
        at: workflowNow,
      );
      e.results.clear();
      await e.runDue();
      final h = await e.plans.history();
      expect(h.last.trigger, PlanTrigger.ruleVersion);
      expect(h.last.version.isCurrent, isTrue);
      expect(e.results.single.summary?.isEmpty ?? true, isTrue);
      expect(
        (await e.plans.unitsBetween(
          workflowToday,
          planFarFuture,
        )).map((u) => '${u.day}${u.kind.name}${u.minutes}').toList(),
        units.map((u) => '${u.day}${u.kind.name}${u.minutes}').toList(),
      );
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        workflowDayText(workflowToday),
      );
      final n = h.length;
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect((await e.plans.history()).length, n);
    });

    test('alte Regelversion unter Warnsignal: neue Fassung, gehaltene '
        'Einheiten bleiben gehalten', () async {
      final e = await WorkflowEnv.open();
      await e.saveGoal(workflowGoal());
      await e.reportWarning();
      await downgradeLast(e);
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(workflowDay(-7)),
        at: workflowNow,
      );
      await e.runDue();
      final last = (await e.plans.history()).last;
      expect(last.trigger, PlanTrigger.ruleVersion);
      expect(last.version.isCurrent, isTrue);
      expect(warningHeldFromSummary(last.summary), isNotNull);
      expect(
        (await e.plans.unitsBetween(
          workflowToday,
          planFarFuture,
        )).every((u) => u.kind == PlanUnitKind.rest),
        isTrue,
      );
    });

    test('fällig und aktuelle Regelversion: Auslöser weekly', () async {
      final e = await withOld(
        PlanVersion.current,
        lastCheck: workflowDayText(workflowDay(-7)),
      );
      await e.runDue();
      final h = await e.plans.history();
      expect(h, hasLength(2));
      expect(h.last.trigger, PlanTrigger.weekly);
    });

    test('nicht fällig (Prüfung diese Woche): keine stille '
        'Neuberechnung', () async {
      final e = await withOld(
        const PlanVersion(method: 'alte-methode'),
        lastCheck: workflowDayText(workflowDay(-2)), // Montag dieser Woche
      );
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect(await e.plans.history(), hasLength(1));
    });

    test('offene Pausenfrage: keine Wochenprüfung (PAR-202)', () async {
      final e = await withOld(
        PlanVersion.current,
        lastCheck: workflowDayText(workflowDay(-7)),
      );
      e.pauseOpen = true;
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect(await e.plans.history(), hasLength(1));
      e.pauseOpen = false;
      expect((await e.runDue()).kind, PlanDueKind.weekly);
      expect(await e.plans.history(), hasLength(2));
    });

    test('ohne Ziel: nichts fällig', () async {
      final e = await WorkflowEnv.open();
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect(await e.plans.history(), isEmpty);
    });

    test('Ziel weicht von der neuesten Fassung ab: goalChange', () async {
      final e = await WorkflowEnv.open();
      await e.saveGoal(workflowGoal());
      await e.goals.save(
        workflowGoal(target: DateTime.utc(2027, 5, 1)),
        today: workflowToday,
      );
      expect((await e.runDue()).kind, PlanDueKind.goalChange);
      expect((await e.plans.history()).last.trigger, PlanTrigger.goalChange);
    });

    test('weeklyCheckDue nach Kalenderwoche', () {
      expect(weeklyCheckDue(null, workflowToday), isTrue);
      expect(weeklyCheckDue('kaputt', workflowToday), isTrue);
      expect(weeklyCheckDue('2026-11-09', workflowToday), isFalse); // Montag
      expect(
        weeklyCheckDue('2026-11-08', workflowToday),
        isTrue,
      ); // Sonntag davor
    });
  });

  group('Wochenprüfung und Prüftag', () {
    test('wöchentliche Prüfung: Anker und Startwochenzeit bleiben aus der '
        'Vorfassung, auch wenn Läufe den Stand ändern', () async {
      final e = await WorkflowEnv.open();
      // 12 Läufe zu 50 min in den letzten 6 Wochen: Stand aus Läufen 100 min.
      e.reader.runs = [
        for (var i = 0; i < 12; i++)
          RunFigures(
            runId: i + 1,
            endedAt: workflowDay(-1 - 3 * i).add(const Duration(hours: 8)),
            day: workflowDayText(workflowDay(-1 - 3 * i)),
            distanceMeters: 8000,
            movingTime: const Duration(minutes: 50),
            totalTime: const Duration(minutes: 50),
          ),
      ];
      await e.goals.save(workflowGoal(), today: workflowGoal().createdAt);
      await writeWorkflowVersion(e, PlanVersion.current, workflowDay(-7));
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(workflowDay(-7)),
        at: workflowNow,
      );
      final before = (await e.plans.history()).last.inputs;
      final measured = await e.reader.read(
        goal: workflowGoal(),
        today: workflowToday,
      );
      expect(measured.inputs.anchor, isNot(before.anchor));
      expect(
        measured.inputs.startWeeklyMinutes,
        isNot(before.startWeeklyMinutes),
      );

      await e.runDue();
      final h = await e.plans.history();
      expect(h.last.trigger, PlanTrigger.weekly);
      expect(h.last.inputs.anchor, before.anchor);
      expect(h.last.inputs.startWeeklyMinutes, before.startWeeklyMinutes);
      expect(h.last.inputs.today, workflowToday);
    });

    test('manuelles Neuberechnen setzt den Prüftag nicht: die fällige '
        'Wochenbewertung läuft danach beim Öffnen', () async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowGoal().createdAt);
      await writeWorkflowVersion(e, PlanVersion.current, workflowDay(-7));
      final lastCheck = workflowDayText(workflowDay(-7));
      await e.session.settings.set(
        planLastCheckDayKey,
        lastCheck,
        at: workflowNow,
      );
      await e.manual();
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        lastCheck,
        reason: 'manuell bewertet die Woche nicht',
      );
      expect(
        weeklyCheckDue(
          await e.session.settings.get(planLastCheckDayKey),
          workflowToday,
        ),
        isTrue,
      );
      await e.runDue();
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        workflowDayText(workflowToday),
        reason: 'das Öffnen hat die Woche bewertet',
      );
    });
  });

  group('Wochenprüfung PAR-201', () {
    // Plan seit Mittwoch 21.10.; geprüft wird am Mittwoch 25.11. die Woche
    // 16.-22.11. (monday(0)), die Folgewoche ist monday(1).
    DateTime monday(int n) =>
        DateTime.utc(2026, 11, 16).add(Duration(days: 7 * n));

    Future<int> week(WorkflowEnv e, DateTime from) async => [
      for (final u in await e.plans.unitsBetween(
        from,
        from.add(const Duration(days: 6)),
      ))
        u.minutes,
    ].fold<int>(0, (a, b) => a + b);

    Future<(WorkflowEnv, int)> prepare({double share = 0}) async {
      final e = await WorkflowEnv.open();
      e.clock.set(workflowLocalAt(workflowDay(-21)));
      await e.saveGoal(workflowGoal());
      final planned = await week(e, monday(0));
      if (share > 0) {
        e.reader.runs = [
          RunFigures(
            runId: 1,
            endedAt: monday(0).add(const Duration(days: 2, hours: 9)),
            day: '2026-11-18',
            movingTime: Duration(minutes: (planned * share).round()),
          ),
        ];
      }
      e.clock.set(workflowLocalAt(workflowDay(14)));
      return (e, planned);
    }

    test('Woche ohne Läufe: neue Fassung, Wochenzeit nicht höher '
        '(wiederholen)', () async {
      final (e, planned) = await prepare();
      final before = await week(e, monday(1));
      expect(before, greaterThan(planned), reason: 'sonst belegt es nichts');
      await e.runDue();
      final h = await e.plans.history();
      expect(h, hasLength(2));
      expect(h.last.trigger, PlanTrigger.weekly);
      expect(h.last.reason, 'repeatWeek');
      expect(await week(e, monday(1)), lessThanOrEqualTo(planned));
      // idempotent: zweite Prüfung schreibt nichts
      await e.runDue();
      expect(await e.plans.history(), hasLength(2));
    });

    test(
      'alte Regelversion: die Prüfung bewertet die Woche wie weekly',
      () async {
        final (e, planned) = await prepare();
        await downgradeLast(e);
        await e.runDue();
        final h = await e.plans.history();
        expect(h.last.trigger, PlanTrigger.ruleVersion);
        expect(h.last.reason, 'ruleVersion,repeatWeek');
        expect(h.last.version.isCurrent, isTrue);
        expect(await week(e, monday(1)), lessThanOrEqualTo(planned));
      },
    );

    test('Warnsignal und fällige Wochenbewertung: nach dem Aufheben gilt die '
        'Anpassung', () async {
      final (e, planned) = await prepare();
      // Gemeldet am Dienstag, geprüft am Mittwoch derselben Woche: die
      // Wochenprüfung ist fällig, das Melden hat den Prüftag nicht gesetzt.
      e.clock.set(workflowLocalAt(workflowDay(13)));
      await e.reportWarning();
      e.clock.set(workflowLocalAt(workflowDay(14)));
      await e.runDue();
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        workflowDayText(workflowDay(14)),
      );
      expect(
        (await e.plans.unitsBetween(
          workflowDay(14),
          planFarFuture,
        )).every((u) => u.kind == PlanUnitKind.rest),
        isTrue,
      );
      await e.service.liftWarning();
      expect(await week(e, monday(1)), lessThanOrEqualTo(planned));
    });

    test('Warnsignal: wiederholtes Prüfen und Neuberechnen ohne Änderung der '
        'Eingaben schreibt keine weitere Fassung', () async {
      final (e, _) = await prepare();
      e.clock.set(workflowLocalAt(workflowDay(13)));
      await e.reportWarning();
      e.clock.set(workflowLocalAt(workflowDay(14)));
      await e.runDue(); // Wochenbewertung: genau eine neue Fassung
      final n = (await e.plans.history()).length;
      await e.runDue();
      await e.runDue();
      await e.manual();
      await e.manual();
      expect((await e.plans.history()).length, n);
      // Neuer Tag ohne neue Woche: gemessene Werte allein ergeben nichts.
      e.clock.set(workflowLocalAt(workflowDay(15)));
      await e.runDue();
      expect((await e.plans.history()).length, n);
    });

    test('Hälfte bis 80 %: keine Steigerung', () async {
      final (e, planned) = await prepare(share: 0.65);
      final before = await week(e, monday(1));
      expect(before, greaterThan(planned), reason: 'sonst belegt es nichts');
      await e.runDue();
      final h = await e.plans.history();
      expect(h, hasLength(2));
      expect(h.last.reason, 'noIncrease');
      expect(await week(e, monday(1)), lessThanOrEqualTo(planned));
    });

    test('mehr als 80 %: keine Änderung', () async {
      final (e, _) = await prepare(share: 0.9);
      await e.runDue();
      final h = await e.plans.history();
      expect(h.length, 1);
    });

    test('goalChange am Montag bewertet die Vorwoche mit '
        '(Grund goalChange mit Gründen)', () async {
      final e = await WorkflowEnv.open();
      e.clock.set(workflowLocalAt(workflowDay(-21)));
      await e.saveGoal(workflowGoal());
      final mon1 = DateTime.utc(2026, 11, 23);
      // Montag der Folgewoche: Ziel geändert, Vorwoche ohne Läufe.
      e.clock.set(workflowLocalAt(mon1, 12));
      await e.changeGoal(workflowGoal(target: DateTime.utc(2027, 5, 1)));
      final h = await e.plans.history();
      expect(h.last.trigger, PlanTrigger.goalChange);
      expect(h.last.reason, 'goalChange,repeatWeek');
      // Die Bewertung der Vorwoche (0 % geschafft) ist in die Fassung
      // eingegangen.
      expect(h.last.inputs.achievedShare, 0);
      expect(h.last.inputs.lastWeekMinutes, isNotNull);
    });

    test('goalChange am Montag bei offener Pausenfrage: keine Bewertung, '
        'Prüftag bleibt', () async {
      final e = await WorkflowEnv.open();
      e.clock.set(workflowLocalAt(workflowDay(-21)));
      await e.saveGoal(workflowGoal());
      final checked = await e.session.settings.get(planLastCheckDayKey);
      e.clock.set(workflowLocalAt(DateTime.utc(2026, 11, 23), 12));
      e.pauseOpen = true;
      await e.changeGoal(workflowGoal(target: DateTime.utc(2027, 5, 1)));
      final h = await e.plans.history();
      expect(h.last.trigger, PlanTrigger.goalChange);
      expect(h.last.reason, 'goalChange');
      expect(await e.session.settings.get(planLastCheckDayKey), checked);
    });
  });

  group('Heilung bei Warnsignal (FR-0203): Zeile und Plan stimmen überein', () {
    String sig(PlanUnit u) =>
        '${u.day}|${u.kind.name}|${u.minutes}|${u.pinned}|${u.fixed.name}';
    Future<List<String>> sigs(WorkflowEnv e) async => [
      for (final u in await e.plans.unitsBetween(workflowDay(0), planFarFuture))
        sig(u),
    ];

    /// Plan angelegt und geprüft (Prüftag heute: die Wochenprüfung ist nicht
    /// fällig, nur die Übereinstimmung kann hier neu rechnen).
    Future<WorkflowEnv> opened() async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowGoal().createdAt);
      await e.runDue();
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        workflowDayText(workflowToday),
      );
      return e;
    }

    test('Aufheben scheiterte nach dem Löschen der Zeile: die nächste '
        'Prüfung stellt den Plan her', () async {
      final e = await opened();
      final before = await sigs(e);
      await e.reportWarning();
      expect(await sigs(e), isNot(before));
      await e.warning.lift(); // Schreiben der Fassung scheiterte
      final due = await e.runDue();
      expect(due.kind, PlanDueKind.warningHeal);
      expect(due.warned, isFalse);
      expect(await sigs(e), before);
      final last = (await e.plans.history()).last;
      expect(last.reason, planReasonWarningLifted);
      expect(last.trigger, PlanTrigger.feedback);
    });

    test('Rücknahme der Zeile in report scheiterte: die nächste Prüfung '
        'überlagert den Plan', () async {
      final e = await opened();
      final before = await sigs(e);
      await e.warning.set(
        WarningSignal(reportedOn: workflowToday, source: WarningSource.manual),
      ); // Plan nicht geschrieben, Rücknahme scheiterte
      expect(await sigs(e), before);
      final due = await e.runDue();
      expect(due.kind, PlanDueKind.warningHeal);
      expect(due.warned, isTrue);
      final after = await e.plans.unitsBetween(workflowDay(0), planFarFuture);
      expect(after.every((u) => u.kind == PlanUnitKind.rest), isTrue);
      final last = (await e.plans.history()).last;
      expect(last.reason, planReasonWarning);
      expect(warningHeldFromSummary(last.summary), isNotNull);
    });

    test('Heilung vor der Rechnung erkennbar: dueCheck liest nur, die '
        'Fassung entsteht erst in runDue', () async {
      final e = await opened();
      await e.warning.set(
        WarningSignal(
          reportedOn: workflowDay(-7),
          source: WarningSource.manual,
        ),
      );
      final versions = (await e.plans.history()).length;
      final gate = e.reader.gate = Completer<void>();
      final due = await e.service.dueCheck();
      expect(due.kind, PlanDueKind.warningHeal);
      expect(await e.plans.history(), hasLength(versions));
      final running = e.service.runDue(due);
      await Future<void>.delayed(Duration.zero);
      expect(await e.plans.history(), hasLength(versions));
      gate.complete();
      await running;
      expect((await e.plans.history()).last.reason, planReasonWarning);
    });

    test('Heilung unter gespeichertem Signal scheitert: Fehler an den '
        'Aufrufer, Signal und Fassungen bleiben', () async {
      final e = await opened();
      await e.warning.set(
        WarningSignal(reportedOn: workflowToday, source: WarningSource.manual),
      );
      final versions = (await e.plans.history()).length;
      e.reader.fails = true;
      final due = await e.service.dueCheck();
      await expectLater(e.service.runDue(due), throwsStateError);
      expect(await e.warning.read(), isNotNull);
      expect(await e.plans.history(), hasLength(versions));
    });

    test('Heilung setzt den Prüftag nicht: eine fällige Wochenprüfung bleibt '
        'fällig', () async {
      final e = await opened();
      final lastCheck = workflowDayText(workflowDay(-7));
      await e.session.settings.set(
        planLastCheckDayKey,
        lastCheck,
        at: workflowNow,
      );
      await e.warning.set(
        WarningSignal(reportedOn: workflowToday, source: WarningSource.manual),
      );
      expect((await e.runDue()).kind, PlanDueKind.warningHeal);
      expect(
        (await e.plans.history()).last.reason,
        planReasonWarning,
        reason: 'die Heilung hat neu gerechnet',
      );
      expect(
        await e.session.settings.get(planLastCheckDayKey),
        lastCheck,
        reason: 'der Prüftag bleibt in der Vorwoche',
      );
      // Danach läuft die fällige Wochenprüfung.
      expect((await e.runDue()).kind, PlanDueKind.weekly);
    });

    test('ohne Warnspeicher: Melden und Aufheben scheitern, kein '
        'WarningService', () async {
      final e = await opened();
      final s = _NoWarningSession(e.session);
      final service = PlanWorkflowService(
        session: s,
        clock: e.clock,
        reader: e.reader,
        pauses: const NoPause(),
      );
      expect(service.warnings, isNull);
      await expectLater(service.markWarning(), throwsStateError);
      expect(service.liftWarning, throwsStateError);
      expect((await service.dueCheck()).kind, PlanDueKind.none);
    });
  });

  group('Erholungsprüfung PAR-173 (nur „adaptiv“, FR-0216)', () {
    /// Plan mit harter Einheit; die Uhr steht am Mittag des ersten Tags mit
    /// harter Einheit ab morgen.
    Future<(WorkflowEnv, DateTime)> hardDay() async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowToday);
      // Mit Laufstand angelegt, damit harte Einheiten früh im Plan liegen.
      await e.service.write(
        trigger: PlanTrigger.create,
        today: workflowToday,
        inputs: PlanInputs.forNewGoal(
          workflowGoal(),
          workflowToday,
        ).copyWith(startWeeklyMinutes: 180),
      );
      for (var n = 1; n < 28; n++) {
        final u = await e.plans.unitOn(workflowDay(n));
        if (u != null && u.isHard) {
          e.clock.set(workflowLocalAt(workflowDay(n)));
          return (e, workflowDay(n));
        }
      }
      fail('kein Tag mit harter Einheit');
    }

    PlanReadinessDay band(DateTime day, ReadinessBand b) =>
        PlanReadinessDay(day: day, band: b);

    Future<void> adaptive(WorkflowEnv e) =>
        SettingsPlanAdaptationStore(e.session.settings)
            .set(PlanAdaptationMode.adaptive, at: e.clock.now());

    test('„adaptiv“ und niedriger Wert heute: die harte Einheit wird locker '
        '(feedback, Grund readiness)', () async {
      final (e, day) = await hardDay();
      await adaptive(e);
      e.readiness = (d) => band(d, ReadinessBand.recoveryAdvised);
      final r = await e.service.recheckRecoveryToday();
      expect(r?.wasWritten, isTrue);
      final last = (await e.plans.history()).last;
      expect(last.trigger, PlanTrigger.feedback);
      expect(last.reason, planReasonReadiness);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      expect(
        recoveryEasedFromSummary(last.summary)
            .map((x) => planDay(x.day))
            .toList(),
        [day],
      );
    });

    test('„fix“: niedriger Wert ändert nichts, die Quelle wird nicht '
        'gelesen', () async {
      final (e, day) = await hardDay();
      final asked = <DateTime>[];
      e.readiness = (d) {
        asked.add(d);
        return band(d, ReadinessBand.recoveryAdvised);
      };
      final versions = (await e.plans.history()).length;
      expect(await e.service.recheckRecoveryToday(), isNull);
      expect(await e.plans.history(), hasLength(versions));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
      expect(asked, isEmpty);
    });

    test('„adaptiv“, Wert gut, ohne Wert, Wert eines anderen Tags oder '
        'Fehler der Quelle: keine Fassung', () async {
      final (e, day) = await hardDay();
      await adaptive(e);
      final versions = (await e.plans.history()).length;
      for (final source in <PlanReadinessDay? Function(DateTime)>[
        (d) => band(d, ReadinessBand.wellRecovered),
        (d) => null,
        (d) => band(
          d.subtract(const Duration(days: 1)),
          ReadinessBand.recoveryAdvised,
        ),
        (d) => throw StateError('Quelle'),
      ]) {
        e.readiness = source;
        expect(await e.service.recheckRecoveryToday(), isNull);
      }
      expect(await e.plans.history(), hasLength(versions));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('„adaptiv“ ohne harte Einheit heute: keine Fassung', () async {
      final (e, day) = await hardDay();
      await adaptive(e);
      e.readiness = (d) => band(d, ReadinessBand.recoveryAdvised);
      // Am Vortag der harten Einheit liegt keine.
      e.clock.set(workflowLocalAt(day.subtract(const Duration(days: 1))));
      final before = await e.plans.unitOn(
        day.subtract(const Duration(days: 1)),
      );
      expect(before == null || !recoveryEasable(before), isTrue);
      expect(await e.service.recheckRecoveryToday(), isNull);
    });

    test('Wochenprüfung nimmt die Erholung über PAR-173 auf: eigene Fassung '
        'nach der Wochenfassung', () async {
      final (e, day) = await hardDay();
      await adaptive(e);
      e.readiness = (d) => band(d, ReadinessBand.elevatedLoad);
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(day.subtract(const Duration(days: 7))),
        at: e.clock.now(),
      );
      e.results.clear();
      expect((await e.runDue()).kind, PlanDueKind.weekly);
      expect(e.results, hasLength(2));
      final h = await e.plans.history();
      expect(h.last.reason, planReasonReadiness);
      // Erst die Wochenfassung, dann die Lockerung als eigene Fassung.
      expect(e.results.last.version?.id, h.last.id);
      expect(e.results.first.version?.id, isNot(h.last.id));
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
    });

    test('Wochenprüfung bei „fix“: keine Erholungsfassung', () async {
      final (e, day) = await hardDay();
      e.readiness = (d) => band(d, ReadinessBand.elevatedLoad);
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(day.subtract(const Duration(days: 7))),
        at: e.clock.now(),
      );
      e.results.clear();
      await e.runDue();
      expect(e.results, hasLength(1));
      expect((await e.plans.history()).last.reason, isNot(planReasonReadiness));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test(
      'Wechsel auf „adaptiv“ lockert, zurück auf „fix“ kehrt die Einheit '
      'zurück (Grund adaptationFixed); gleicher Modus ändert nichts',
      () async {
        final (e, day) = await hardDay();
        e.readiness = (d) => band(d, ReadinessBand.recoveryAdvised);
        expect(
          (await e.service.setAdaptation(PlanAdaptationMode.adaptive))
              ?.wasWritten,
          isTrue,
        );
        expect((await e.plans.unitOn(day))!.isHard, isFalse);
        final n = (await e.plans.history()).length;
        expect(
          await e.service.setAdaptation(PlanAdaptationMode.adaptive),
          isNull,
        );
        expect(await e.plans.history(), hasLength(n));
        final back = await e.service.setAdaptation(PlanAdaptationMode.fixed);
        expect(back?.wasWritten, isTrue);
        expect(
          (await e.plans.history()).last.reason,
          planReasonAdaptationFixed,
        );
        expect((await e.plans.unitOn(day))!.isHard, isTrue);
      },
    );
  });

  group('Lockerung nach Beintraining (PAR-241, nur „adaptiv“)', () {
    /// Plan mit harter Einheit, „adaptiv“; die Uhr steht am Mittag des
    /// ersten Tags mit harter Einheit ab übermorgen.
    Future<(WorkflowEnv, DateTime)> hardDay({
      PlanAdaptationMode mode = PlanAdaptationMode.adaptive,
    }) async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowToday);
      await e.service.write(
        trigger: PlanTrigger.create,
        today: workflowToday,
        inputs: PlanInputs.forNewGoal(
          workflowGoal(),
          workflowToday,
        ).copyWith(startWeeklyMinutes: 180),
      );
      await SettingsPlanAdaptationStore(e.session.settings)
          .set(mode, at: e.clock.now());
      for (var n = 2; n < 28; n++) {
        final u = await e.plans.unitOn(workflowDay(n));
        if (u != null && u.isHard) {
          e.clock.set(workflowLocalAt(workflowDay(n)));
          return (e, workflowDay(n));
        }
      }
      fail('kein Tag mit harter Einheit');
    }

    Future<int> legs(
      WorkflowEnv e,
      DateTime day,
      LegTrainingLevel level,
    ) async => (await e.session.manualTrainings.add(
      ManualTraining(
        day: day,
        kind: ManualTrainingKind.strengthLegs,
        duration: const Duration(minutes: 45),
        rpe: 8,
        legLevel: level,
      ),
    )).id;

    DateTime before(DateTime d, [int n = 1]) => d.subtract(Duration(days: n));

    test(
      'rückwirkend gestern „hart“ eingetragen: heutige harte Einheit wird '
      'locker (Grund legTraining); erneute Prüfung schreibt keine Fassung',
      () async {
        final (e, day) = await hardDay();
        await legs(e, before(day), LegTrainingLevel.hard);
        final r = await e.service.recheckRecoveryToday();
        expect(r?.wasWritten, isTrue);
        final h = await e.plans.history();
        expect(h.last.trigger, PlanTrigger.feedback);
        expect(h.last.reason, planReasonLegTraining);
        final unit = (await e.plans.unitOn(day))!;
        expect(unit.isHard, isFalse);
        final eased = recoveryEasedFromSummary(h.last.summary)
            .where((x) => planDay(x.day) == day)
            .single;
        expect(eased.cause, RecoveryEaseCause.legTraining);
        expect(eased.leg?.trainingDay, before(day));
        expect(eased.leg?.level, LegTrainingLevel.hard);
        // Unveränderter Stand: keine neue Fassung.
        expect(await e.service.recheckRecoveryToday(), isNull);
        expect(await e.plans.history(), hasLength(h.length));
      },
    );

    test(
      'Nachtrag „hart“ → „mittel“, gleiche Tage gelockert: genau eine Fassung '
      'legTraining (größere Änderung) mit Stufe und Tag des Nachtrags; '
      'erneute Prüfung schreibt keine',
      () async {
        final (e, day) = await hardDay();
        // Morgen keine harte Einheit: „hart“ und „mittel“ lockern dieselben
        // Tage, nur die Begründung ändert sich.
        expect(
          (await e.plans.unitOn(day.add(const Duration(days: 1))))?.isHard,
          isNot(isTrue),
        );
        final id = await legs(e, before(day), LegTrainingLevel.hard);
        expect((await e.service.recheckLegTrainingToday())?.wasWritten, isTrue);
        final n = (await e.plans.history()).length;
        Future<List<(DateTime, PlanUnitKind, int)>> plan() async => [
          for (final u in await e.plans.unitsBetween(day, planFarFuture))
            (u.day, u.kind, u.minutes),
        ];
        final unitsBefore = await plan();
        await e.session.manualTrainings.update(
          id,
          ManualTraining(
            day: before(day),
            kind: ManualTrainingKind.strengthLegs,
            duration: const Duration(minutes: 45),
            rpe: 8,
            legLevel: LegTrainingLevel.moderate,
          ),
        );
        final r = await e.service.recheckLegTrainingToday();
        expect(r?.wasWritten, isTrue);
        final h = await e.plans.history();
        expect(h, hasLength(n + 1));
        expect(h.last.trigger, PlanTrigger.feedback);
        expect(h.last.reason, planReasonLegTraining);
        expect(h.last.summary['larger'], isTrue);
        expect(isLargerPlanChange(h.last), isTrue);
        expect(await plan(), unitsBefore);
        final eased = recoveryEasedFromSummary(h.last.summary)
            .where((x) => planDay(x.day) == day)
            .single;
        expect(eased.cause, RecoveryEaseCause.legTraining);
        expect(eased.leg?.level, LegTrainingLevel.moderate);
        expect(eased.leg?.trainingDay, before(day));
        // Unveränderter Stand: keine weitere Fassung.
        expect(await e.service.recheckLegTrainingToday(), isNull);
        expect(await e.service.recheckRecoveryToday(), isNull);
        expect(await e.plans.history(), hasLength(n + 1));
      },
    );

    test('„hart“ vor 3 Tagen: keine Fassung', () async {
      final (e, day) = await hardDay();
      final n = (await e.plans.history()).length;
      await legs(e, before(day, 3), LegTrainingLevel.hard);
      expect(await e.service.recheckRecoveryToday(), isNull);
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('Nachtrag gelöscht: die harte Einheit kommt zurück', () async {
      final (e, day) = await hardDay();
      final id = await legs(e, before(day), LegTrainingLevel.moderate);
      expect((await e.service.recheckRecoveryToday())?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      await e.session.manualTrainings.delete(id);
      expect((await e.service.recheckRecoveryToday())?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('Tageswechsel: Öffnen ohne fällige Prüfung bestimmt die Lockerung '
        'neu; 23:59 am Tag des Trainings bleibt dessen Einheit, ab 00:01 '
        'des Folgetags ist sie locker', () async {
      final (e, day) = await hardDay();
      final t = before(day);
      // Nachtrag ohne Prüfung (z. B. aus dem Archiv übernommen).
      await legs(e, t, LegTrainingLevel.moderate);
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(day),
        at: e.clock.now(),
      );
      e.clock.set(DateTime(t.year, t.month, t.day, 23, 59));
      final unitT = await e.plans.unitOn(t);
      e.results.clear();
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect(await e.plans.unitOn(t), unitT);
      // Schon am Vortag ab heute gelockert (jeder Abstandstag ab heute).
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      expect(e.results.single.version?.reason, planReasonLegTraining);
      e.clock.set(DateTime(day.year, day.month, day.day, 0, 1));
      final n = (await e.plans.history()).length;
      e.results.clear();
      await e.runDue();
      expect(e.results, isEmpty);
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
    });

    test('„fix“: keine Fassung, keine Änderung', () async {
      final (e, day) = await hardDay(mode: PlanAdaptationMode.fixed);
      final n = (await e.plans.history()).length;
      await legs(e, before(day), LegTrainingLevel.hard);
      expect(await e.service.recheckRecoveryToday(), isNull);
      e.results.clear();
      await e.runDue();
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('Wechsel auf „fix“ nimmt eine Lockerung von morgen zurück, Wechsel '
        'auf „adaptiv“ lockert wieder', () async {
      final (e, day) = await hardDay();
      // Heute ist der Tag des Trainings, die Einheit morgen ist gelockert.
      e.clock.set(workflowLocalAt(before(day)));
      await legs(e, before(day), LegTrainingLevel.moderate);
      expect((await e.service.recheckRecoveryToday())?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      final fixed = await e.service.setAdaptation(PlanAdaptationMode.fixed);
      expect(fixed?.wasWritten, isTrue);
      expect((await e.plans.history()).last.reason, planReasonAdaptationFixed);
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
      final back = await e.service.setAdaptation(PlanAdaptationMode.adaptive);
      expect(back?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
    });

    test(
      'Wochenprüfung (PAR-182, PAR-201) bei „fix“ sieht den Hinweis '
      'nach PAR-240 nicht: gleiche Einheiten mit und ohne Beintraining',
      () async {
        Future<List<(DateTime, PlanUnitKind, int)>> weekly({
          required bool withLegs,
        }) async {
          final (e, day) = await hardDay(mode: PlanAdaptationMode.fixed);
          if (withLegs) {
            await legs(e, before(day), LegTrainingLevel.hard);
            // Der Hinweis des Tages wird gewählt und gemerkt.
            await HintService(session: e.session, clock: e.clock).today();
          }
          await e.session.settings.set(
            planLastCheckDayKey,
            workflowDayText(before(day, 7)),
            at: e.clock.now(),
          );
          expect((await e.runDue()).kind, PlanDueKind.weekly);
          return [
            for (final u in await e.plans.unitsBetween(day, planFarFuture))
              (u.day, u.kind, u.minutes),
          ];
        }

        expect(await weekly(withLegs: true), await weekly(withLegs: false));
      },
    );

    test('unter Warnsignal: keine Lockerungsfassung', () async {
      final (e, day) = await hardDay();
      await e.reportWarning();
      final n = (await e.plans.history()).length;
      await legs(e, before(day), LegTrainingLevel.hard);
      expect(await e.service.recheckLegTrainingToday(), isNull);
      expect(await e.plans.history(), hasLength(n));
    });
  });
  group('Lockerung nach Morgenfrage Beine (PAR-244, nur „adaptiv“)', () {
    /// Plan mit harter Einheit, Modus [mode]; die Uhr steht am Mittag des
    /// ersten Tags mit harter Einheit ab übermorgen.
    Future<(WorkflowEnv, DateTime)> hardDay({
      PlanAdaptationMode mode = PlanAdaptationMode.adaptive,
    }) async {
      final e = await WorkflowEnv.open();
      await e.goals.save(workflowGoal(), today: workflowToday);
      await e.service.write(
        trigger: PlanTrigger.create,
        today: workflowToday,
        inputs: PlanInputs.forNewGoal(
          workflowGoal(),
          workflowToday,
        ).copyWith(startWeeklyMinutes: 180),
      );
      await SettingsPlanAdaptationStore(e.session.settings)
          .set(mode, at: e.clock.now());
      for (var n = 2; n < 28; n++) {
        final u = await e.plans.unitOn(workflowDay(n));
        if (u != null && u.isHard) {
          e.clock.set(workflowLocalAt(workflowDay(n)));
          return (e, workflowDay(n));
        }
      }
      fail('kein Tag mit harter Einheit');
    }

    Future<void> legs(WorkflowEnv e, DateTime day, LegFeeling? f) =>
        (e.session as LegFeelingStorage).legFeelings.setLegFeeling(day, f);

    DateTime before(DateTime d, [int n = 1]) => d.subtract(Duration(days: n));

    test('Angabe 5 gesetzt: harte Einheit heute wird locker (Grund '
        'legFeeling); erneute Prüfung schreibt keine Fassung; 5 → 3 und '
        '5 → gelöscht: zurück', () async {
      for (final corrected in <LegFeeling?>[LegFeeling.usual, null]) {
        final (e, day) = await hardDay();
        await legs(e, day, LegFeeling.muchWorse);
        final r = await e.service.recheckRecoveryToday();
        expect(r?.wasWritten, isTrue);
        final h = await e.plans.history();
        expect(h.last.trigger, PlanTrigger.feedback);
        expect(h.last.reason, planReasonLegFeeling);
        expect((await e.plans.unitOn(day))!.isHard, isFalse);
        final eased = recoveryEasedFromSummary(h.last.summary)
            .where((x) => planDay(x.day) == day)
            .single;
        expect(eased.cause, RecoveryEaseCause.legFeeling);
        expect(eased.feeling, LegFeeling.muchWorse);
        expect(await e.service.recheckRecoveryToday(), isNull);
        expect(await e.plans.history(), hasLength(h.length));
        await legs(e, day, corrected);
        final back = await e.service.recheckRecoveryToday();
        expect(back?.wasWritten, isTrue, reason: '${corrected?.level}');
        expect((await e.plans.history()).last.reason, planReasonLegFeeling);
        expect((await e.plans.unitOn(day))!.isHard, isTrue);
      }
    });

    test('Angabe 4: keine Fassung, harte Einheit bleibt', () async {
      final (e, day) = await hardDay();
      final n = (await e.plans.history()).length;
      await legs(e, day, LegFeeling.worse);
      expect(await e.service.recheckRecoveryToday(), isNull);
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('„fix“: keine Fassung; Wechsel auf „adaptiv“ lockert, zurück auf '
        '„fix“ nimmt die Lockerung zurück', () async {
      final (e, day) = await hardDay(mode: PlanAdaptationMode.fixed);
      final n = (await e.plans.history()).length;
      await legs(e, day, LegFeeling.muchWorse);
      expect(await e.service.recheckRecoveryToday(), isNull);
      e.results.clear();
      await e.runDue();
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
      final adaptive = await e.service.setAdaptation(
        PlanAdaptationMode.adaptive,
      );
      expect(adaptive?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      final fixed = await e.service.setAdaptation(PlanAdaptationMode.fixed);
      expect(fixed?.wasWritten, isTrue);
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('Mitternacht: Angabe 5 um 07:00, Uhr 23:59 desselben Tags → '
        'gelockert', () async {
      final (e, day) = await hardDay();
      e.clock.set(DateTime(day.year, day.month, day.day, 7));
      await legs(e, day, LegFeeling.muchWorse);
      e.clock.set(DateTime(day.year, day.month, day.day, 23, 59));
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(day),
        at: e.clock.now(),
      );
      e.results.clear();
      expect((await e.runDue()).kind, PlanDueKind.none);
      expect(e.results.single.version?.reason, planReasonLegFeeling);
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
    });

    test('Mitternacht: Angabe 5 am Vortag, Uhr 00:01 am Tag der harten '
        'Einheit → sie bleibt hart, keine Fassung', () async {
      final (e, day) = await hardDay();
      final t = before(day);
      e.clock.set(DateTime(t.year, t.month, t.day, 7));
      await legs(e, t, LegFeeling.muchWorse);
      e.clock.set(DateTime(t.year, t.month, t.day, 23, 59));
      await e.session.settings.set(
        planLastCheckDayKey,
        workflowDayText(day),
        at: e.clock.now(),
      );
      await e.runDue();
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
      e.clock.set(DateTime(day.year, day.month, day.day, 0, 1));
      final n = (await e.plans.history()).length;
      e.results.clear();
      await e.runDue();
      expect(e.results, isEmpty);
      expect(await e.plans.history(), hasLength(n));
      expect((await e.plans.unitOn(day))!.isHard, isTrue);
    });

    test('Abstandstag nach Beintraining und Angabe 5 am selben Tag: eine '
        'Lockerung, Ursache legTraining', () async {
      final (e, day) = await hardDay();
      await legs(e, day, LegFeeling.muchWorse);
      await e.session.manualTrainings.add(
        ManualTraining(
          day: before(day),
          kind: ManualTrainingKind.strengthLegs,
          duration: const Duration(minutes: 45),
          rpe: 8,
          legLevel: LegTrainingLevel.hard,
        ),
      );
      expect((await e.service.recheckRecoveryToday())?.wasWritten, isTrue);
      final h = await e.plans.history();
      expect(h.last.reason, planReasonLegTraining);
      final eased = recoveryEasedFromSummary(h.last.summary)
          .where((x) => planDay(x.day) == day);
      expect(eased, hasLength(1));
      expect(eased.single.cause, RecoveryEaseCause.legTraining);
    });

    test('Angabe 5 an drei Tagen hintereinander: kein Warnsignal', () async {
      final (e, day) = await hardDay();
      for (var i = 0; i < 3; i++) {
        final d = day.add(Duration(days: i));
        e.clock.set(workflowLocalAt(d));
        await legs(e, d, LegFeeling.muchWorse);
        await e.runDue();
        await e.service.recheckRecoveryToday();
      }
      expect(await e.warning.read(), isNull);
    });

    test('Wochenprüfung (PAR-201, evaluateWeekAdjustment) gleich mit und '
        'ohne Angabe 5 in der Vorwoche', () async {
      Future<(String?, List<(DateTime, PlanUnitKind, int)>)> weekly({
        required bool withLegs,
      }) async {
        final (e, day) = await hardDay(mode: PlanAdaptationMode.fixed);
        if (withLegs) {
          for (var i = 1; i <= 3; i++) {
            await legs(e, before(day, i), LegFeeling.muchWorse);
          }
        }
        await e.session.settings.set(
          planLastCheckDayKey,
          workflowDayText(before(day, 7)),
          at: e.clock.now(),
        );
        expect((await e.runDue()).kind, PlanDueKind.weekly);
        return (
          (await e.plans.history()).last.reason,
          [
            for (final u in await e.plans.unitsBetween(day, planFarFuture))
              (u.day, u.kind, u.minutes),
          ],
        );
      }

      final (reasonWith, unitsWith) = await weekly(withLegs: true);
      final (reasonWithout, unitsWithout) = await weekly(withLegs: false);
      expect(reasonWith, reasonWithout);
      expect(unitsWith, unitsWithout);
    });

    test('unter Warnsignal: keine Lockerungsfassung', () async {
      final (e, day) = await hardDay();
      await e.reportWarning();
      final n = (await e.plans.history()).length;
      await legs(e, day, LegFeeling.muchWorse);
      expect(await e.service.recheckLegTrainingToday(), isNull);
      expect(await e.plans.history(), hasLength(n));
    });

    test('Warnsignal aufheben mit Angabe 5: neue Fassung lockert die harte '
        'Einheit heute (Grund legFeeling)', () async {
      final (e, day) = await hardDay();
      await e.reportWarning();
      await legs(e, day, LegFeeling.muchWorse);
      await e.service.liftWarning();
      expect((await e.plans.unitOn(day))!.isHard, isFalse);
      final eased = recoveryEasedFromSummary(
        (await e.plans.history()).last.summary,
      ).where((x) => planDay(x.day) == day).single;
      expect(eased.cause, RecoveryEaseCause.legFeeling);
      expect(eased.feeling, LegFeeling.muchWorse);
    });

    group('Lesefehler der Angabe ist keine Änderung (FR-0225)', () {
      void failReads(WorkflowEnv e, bool fail) =>
          e.storage!.data.legFeelingReadsFail = fail;

      /// Plan wie [hardDay] mit Angabe 5 und gelockerter harter Einheit heute.
      Future<(WorkflowEnv, DateTime)> easedDay() async {
        final (e, day) = await hardDay();
        await legs(e, day, LegFeeling.muchWorse);
        expect((await e.service.recheckRecoveryToday())?.wasWritten, isTrue);
        expect((await e.plans.history()).last.reason, planReasonLegFeeling);
        expect((await e.plans.unitOn(day))!.isHard, isFalse);
        return (e, day);
      }

      RecoveryEased? easedOn(PlanVersionRecord v, DateTime day) {
        for (final x in recoveryEasedFromSummary(v.summary)) {
          if (planDay(x.day) == day) return x;
        }
        return null;
      }

      test('gelockert: Prüfung liefert null, keine Fassung, Einheit bleibt '
          'locker', () async {
        final (e, day) = await easedDay();
        final n = (await e.plans.history()).length;
        failReads(e, true);
        final goal = (await e.goals.goal())!;
        expect(
          await e.service.recheckLegTraining(
            goal,
            (await e.plans.history()).last,
          ),
          isNull,
        );
        expect(await e.service.recheckLegTrainingToday(), isNull);
        expect(await e.service.recheckRecoveryToday(), isNull);
        expect(await e.plans.history(), hasLength(n));
        expect((await e.plans.unitOn(day))!.isHard, isFalse);
      });

      test(
        'ohne Lockerung: keine Fassung, harte Einheit bleibt hart',
        () async {
          final (e, day) = await hardDay();
          final n = (await e.plans.history()).length;
          failReads(e, true);
          expect(await e.service.recheckLegTrainingToday(), isNull);
          expect(await e.plans.history(), hasLength(n));
          expect((await e.plans.unitOn(day))!.isHard, isTrue);
          await e.service.write(trigger: PlanTrigger.manual, today: day);
          expect((await e.plans.unitOn(day))!.isHard, isTrue);
          expect(easedOn((await e.plans.history()).last, day), isNull);
        },
      );

      test('nach dem Lesefehler liest der Speicher 3: die harte Einheit kommt '
          'zurück', () async {
        final (e, day) = await easedDay();
        failReads(e, true);
        expect(await e.service.recheckLegTrainingToday(), isNull);
        failReads(e, false);
        await legs(e, day, LegFeeling.usual);
        final back = await e.service.recheckLegTrainingToday();
        expect(back?.wasWritten, isTrue);
        expect((await e.plans.history()).last.reason, planReasonLegFeeling);
        expect((await e.plans.unitOn(day))!.isHard, isTrue);
      });

      test('Neuberechnung über write: Einheit bleibt locker, neue Fassung '
          'trägt die Lockerung legFeeling mit derselben Stufe', () async {
        final (e, day) = await easedDay();
        final n = (await e.plans.history()).length;
        failReads(e, true);
        // Andere Eingaben ändern Einheiten späterer Tage; so entsteht eine
        // Fassung.
        final last = (await e.plans.history()).last;
        final r = await e.service.write(
          trigger: PlanTrigger.manual,
          today: day,
          inputs: last.inputs.copyWith(
            startWeeklyMinutes: last.inputs.startWeeklyMinutes + 30,
          ),
        );
        expect(r.wasWritten, isTrue);
        final h = await e.plans.history();
        expect(h, hasLength(n + 1));
        expect(h.last.trigger, PlanTrigger.manual);
        expect((await e.plans.unitOn(day))!.isHard, isFalse);
        final eased = easedOn(h.last, day)!;
        expect(eased.cause, RecoveryEaseCause.legFeeling);
        expect(eased.feeling, LegFeeling.muchWorse);
      });

      test('Warnsignal melden und aufheben bei Lesefehler: die harte Einheit '
          'heute ist danach locker wie ohne Lesefehler', () async {
        for (final fail in [false, true]) {
          final (e, day) = await easedDay();
          failReads(e, fail);
          await e.reportWarning();
          await e.service.liftWarning();
          expect(
            (await e.plans.unitOn(day))!.isHard,
            isFalse,
            reason: 'Lesefehler: $fail',
          );
          final eased = easedOn((await e.plans.history()).last, day)!;
          expect(eased.cause, RecoveryEaseCause.legFeeling);
          expect(eased.feeling, LegFeeling.muchWorse);
        }
      });
    });
  });
}

/// Sitzung ohne Warnspeicher (andere Sitzungsarten): leitet alles an
/// [inner] weiter.
class _NoWarningSession implements StorageSession, GoalStorage, PlanStorage {
  _NoWarningSession(this.inner);
  final StorageSession inner;

  @override
  GoalStore get goals => (inner as GoalStorage).goals;

  @override
  PlanRepository get plans => (inner as PlanStorage).plans;

  @override
  SettingsStore get settings => inner.settings;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
