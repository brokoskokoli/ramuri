import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

import '../recalculation/recalc_support.dart';

/// Hinweisdienst: Eingaben aus dem Speicher, Sperre über mehrere Tage
/// (PAR-175), Karte „Erholung“, Warnsignal.
void main() {
  late FakeStorage fs;
  late RecalcWorld w;
  late HintService service;

  // recalcNow = 2030-03-01 12:00 UTC, Versatz 0.
  final today = DateTime.utc(2030, 3, 1);
  DateTime ago(int n) => today.subtract(Duration(days: n));

  setUp(() async {
    fs = FakeStorage();
    w = await RecalcWorld.create(storage: fs);
    service = HintService(session: w.session, clock: w.clock);
  });

  Future<int> addRun(
    int daysAgo, {
    int? rpe,
    int? wellbeing,
    OtherSport? sport,
  }) async {
    final end = ago(daysAgo).add(const Duration(hours: 9));
    final run = await w.session.runs.create(
      startedAt: end.subtract(const Duration(minutes: 30)),
      mode: sport == null ? RunMode.gps : RunMode.sport,
      sport: sport,
    );
    await w.session.runs.setState(
      run.id,
      RunState.finished,
      endedAt: end,
      endedUtcOffset: Duration.zero,
    );
    if (rpe != null || wellbeing != null) {
      await w.session.subjective.save(
        run.id,
        RunSubjective(rpe: rpe, wellbeing: wellbeing),
      );
    }
    return run.id;
  }

  void plan(int daysAgo, PlanUnitKind kind, {int? runId, int id = 1}) {
    fs.data.planVersions[1] = PlanVersionRecord(
      id: 1,
      goalId: 1,
      createdAt: recalcNow,
      validFrom: ago(90),
      trigger: PlanTrigger.create,
      reason: 'start',
      version: const PlanVersion(),
      inputsJson: '{}',
      summaryJson: '{}',
    );
    fs.data.planUnits[id] = PlanUnit(
      id: id,
      day: ago(daysAgo),
      kind: kind,
      phase: PlanPhase.build,
      weekIndex: 0,
      minutes: 40,
      runId: runId,
      segments: const [],
    );
    fs.data.planUnitPlan[id] = 1;
  }

  test('Pausenfrage: eine übernommene fremde Einheit zählt erst nach dem '
      'Übernehmen als letztes Training', () async {
    await addRun(30);
    final before = (await service.pauseQuestion())!;
    expect(before.lastTrainingDay, ago(30));

    // Nachtrag aus der Übernahme (hc_id) vor 10 Tagen: neuer Stand der Pause.
    await w.session.manualTrainings.add(
      ManualTraining(
        day: ago(10),
        kind: ManualTrainingKind.run,
        duration: const Duration(minutes: 40),
        rpe: 4,
        hcId: 'ex-1',
      ),
    );
    final after = (await service.pauseQuestion())!;
    expect(after.lastTrainingDay, ago(10));
    expect(after.daysSinceTraining, 10);

    // Vor 2 Tagen: keine Pause mehr, keine Frage.
    await w.session.manualTrainings.add(
      ManualTraining(
        day: ago(2),
        kind: ManualTrainingKind.run,
        duration: const Duration(minutes: 40),
        rpe: 4,
        hcId: 'ex-2',
      ),
    );
    expect(await service.pauseQuestion(), isNull);
  });

  test('Pausenfrage: eine Sporteinheit (FR-0221) zählt als Training', () async {
    await addRun(30);
    await addRun(10, sport: OtherSport.cycling);
    final q = (await service.pauseQuestion())!;
    expect(q.lastTrainingDay, ago(10));
    await addRun(2, sport: OtherSport.rope);
    expect(await service.pauseQuestion(), isNull);
  });

  test('keine Daten: kein Hinweis, keine Karte, nichts gespeichert', () async {
    expect((await service.today()).hint, isNull);
    expect(await service.recoveryCard(), isNull);
    expect(await w.session.settings.get(hintShownKey), anyOf(isNull, ''));
  });

  test('Befinden niedrig beim letzten Lauf: Karte mit Belegen', () async {
    await addRun(1, rpe: 4, wellbeing: 2);
    final card = (await service.recoveryCard())!;
    expect(card.code, HintCode.lowWellbeing);
    expect(card.basis.map((e) => e.key), [
      EvidenceKey.wellbeing,
      EvidenceKey.wellbeingDaysAgo,
    ]);
  });

  test(
    'PAR-179 aus Lauf-RPE und Plan: gestern RPE 8, heute Intervalle',
    () async {
      await addRun(1, rpe: 8);
      plan(0, PlanUnitKind.intervals);
      final h = (await service.today()).hint!;
      expect(h.code, HintCode.shortInterval);
      expect(h.action, HintAction.easyRun);
    },
  );

  test(
    'PAR-182 aus den letzten locker geplanten Einheiten mit Lauf-RPE',
    () async {
      for (var i = 0; i < 3; i++) {
        final id = await addRun(2 + i * 2, rpe: i == 2 ? 3 : 6);
        plan(2 + i * 2, PlanUnitKind.easy, runId: id, id: 10 + i);
      }
      plan(0, PlanUnitKind.tempo);
      final h = (await service.today()).hint!;
      expect(h.code, HintCode.effortAbovePlan);
      expect(h.evidenceOf(EvidenceKey.easyRunsAboveRpe), 2);
    },
  );

  test(
    'Wiederholte Abfrage zählt nicht doppelt; Befinden verfällt nach 3 Tagen',
    () async {
      // Befinden 1 beim Lauf vor 5 Tagen ist nur 3 Tage lang gültig; daher
      // wandert die Uhr nicht, sondern das Befinden kommt mit einem frischen
      // Lauf je Tag.
      final shown = <HintCode?>[];
      for (var day = 0; day < 5; day++) {
        final clock = FakeClock(recalcNow.add(Duration(days: day)));
        final svc = HintService(session: w.session, clock: clock);
        // Wiederholte Abfrage am selben Tag zählt nicht doppelt.
        await svc.today();
        shown.add((await svc.today()).hint?.code);
        if (day == 0) await addRun(0, wellbeing: 1);
      }
      // Tag 0: Lauf noch nicht da. Tage 1 bis 3 gezeigt, Tag 4: Lauf vor 4
      // Tagen ist zu alt; die Sperre wird deshalb durch Alter gedeckt.
      expect(shown, [
        null,
        HintCode.lowWellbeing,
        HintCode.lowWellbeing,
        HintCode.lowWellbeing,
        null,
      ]);
    },
  );

  test(
    'PAR-175: 3 Tage in Folge gezeigt, am 4. Tag gesperrt, am 5. wieder',
    () async {
      final out = <HintCode?>[];
      for (var day = 0; day < 5; day++) {
        final clock = FakeClock(recalcNow.add(Duration(days: day)));
        final svc = HintService(session: w.session, clock: clock);
        final end = ago(-day).add(const Duration(hours: 8));
        final run = await w.session.runs.create(
          startedAt: end.subtract(const Duration(minutes: 30)),
        );
        await w.session.runs.setState(
          run.id,
          RunState.finished,
          endedAt: end,
          endedUtcOffset: Duration.zero,
        );
        await w.session.subjective.save(run.id, RunSubjective(wellbeing: 1));
        out.add((await svc.today()).hint?.code);
      }
      expect(out, [
        HintCode.lowWellbeing,
        HintCode.lowWellbeing,
        HintCode.lowWellbeing,
        null,
        HintCode.lowWellbeing,
      ]);
    },
  );

  test(
    'Warnsignal: fester Hinweis vor allem, nicht im Verlauf der Sperre',
    () async {
      await addRun(1, rpe: 8, wellbeing: 1);
      plan(0, PlanUnitKind.intervals);
      fs.data.warning = WarningSignal(
        reportedOn: ago(2),
        source: WarningSource.manual,
      );
      final h = (await service.today()).hint!;
      expect(h.code, HintCode.warning);
      expect(await w.session.settings.get(hintShownKey), anyOf(isNull, ''));
      expect((await service.recoveryCard())!.code, HintCode.warning);
      fs.data.warning = null;
      expect((await service.today()).hint!.code, HintCode.shortInterval);
    },
  );

  test('PAR-180: ohne Zusage und Pause nichts, mit Zusage Hinweis', () async {
    await addRun(10);
    expect((await service.today()).hint, isNull);
    await LoadSettings.saveAllRecorded(w.session.settings, true, at: recalcNow);
    expect((await service.today()).hint!.code, HintCode.pause);
  });

  test('Nachtrag zählt als Training für den Abstand', () async {
    await addRun(30);
    await LoadSettings.saveAllRecorded(w.session.settings, true, at: recalcNow);
    await w.session.manualTrainings.add(
      ManualTraining(
        day: ago(2),
        kind: ManualTrainingKind.other,
        duration: const Duration(minutes: 30),
        rpe: 4,
      ),
    );
    expect((await service.today()).hint, isNull);
  });

  test('Kraft-Nachtrag zählt nicht als Training für den Abstand, der Beleg '
      'nennt ihn (DEC-0077)', () async {
    await addRun(30);
    await LoadSettings.saveAllRecorded(w.session.settings, true, at: recalcNow);
    for (final kind in [
      ManualTrainingKind.strengthUpper,
      ManualTrainingKind.strengthLegs,
    ]) {
      await w.session.manualTrainings.add(
        ManualTraining(
          day: ago(2),
          kind: kind,
          duration: const Duration(minutes: 50),
          rpe: 7,
          legLevel: kind == ManualTrainingKind.strengthLegs
              ? LegTrainingLevel.hard
              : null,
        ),
      );
    }
    final h = (await service.today()).hint!;
    expect(h.code, HintCode.pause);
    expect(h.evidenceOf(EvidenceKey.daysSinceTraining), 30);
    expect(h.evidenceOf(EvidenceKey.strengthSinceTraining), true);
  });

  group('Kraft-Nachtrag über Mitternacht: Kalendertag der Ortszeit, nicht UTC '
      '(OQ-0058, DEC-0077)', () {
    // Lauf am 2030-02-23 (Versatz 0). Ab 7 Tagen fragt PAR-202.
    Future<void> setUpDays(DateTime strengthDay) async {
      await addRun(6);
      await LoadSettings.saveAllRecorded(
        w.session.settings,
        true,
        at: recalcNow,
      );
      await w.session.manualTrainings.add(
        ManualTraining(
          day: strengthDay,
          kind: ManualTrainingKind.strengthLegs,
          duration: const Duration(minutes: 50),
          rpe: 7,
          legLevel: LegTrainingLevel.moderate,
        ),
      );
    }

    HintService at(DateTime utc, Duration offset) => HintService(
      session: w.session,
      clock: FakeClock(utc, utcOffset: offset),
    );

    test('UTC+2: 23:59 am 1. März noch 6 Tage, 00:01 am 2. März 7 Tage mit '
        'Kraft am selben Kalendertag', () async {
      await setUpDays(DateTime.utc(2030, 3, 2));
      const plus2 = Duration(hours: 2);
      // 23:59 Ortszeit = 21:59 UTC am 1. März.
      final late = at(DateTime.utc(2030, 3, 1, 21, 59), plus2);
      expect(await late.pauseRestartDue(), isNull);
      // 00:01 Ortszeit am 2. März = 22:01 UTC, nach UTC noch der 1. März.
      final early = at(DateTime.utc(2030, 3, 1, 22, 1), plus2);
      final q = (await early.pauseRestartDue())!;
      expect(q.daysSinceTraining, 7);
      expect(q.lastTrainingDay, ago(6));
      final h = (await early.today()).hint!;
      expect(h.code, HintCode.pause);
      expect(h.evidenceOf(EvidenceKey.strengthSinceTraining), true);
    });

    test('UTC−5: 23:59 am 1. März zählt der 1. März, obwohl UTC schon der '
        '2. ist', () async {
      await setUpDays(DateTime.utc(2030, 3, 1));
      // 23:59 Ortszeit = 04:59 UTC am 2. März.
      final late = at(
        DateTime.utc(2030, 3, 2, 4, 59),
        const Duration(hours: -5),
      );
      expect(await late.pauseRestartDue(), isNull);
      // 00:01 Ortszeit am 2. März: 7 Tage, Kraft vom Vortag zählt nicht.
      final early = at(
        DateTime.utc(2030, 3, 2, 5, 1),
        const Duration(hours: -5),
      );
      final q = (await early.pauseRestartDue())!;
      expect(q.daysSinceTraining, 7);
      expect(q.lastTrainingDay, ago(6));
    });
  });

  group('Beintraining über Mitternacht und Zeitumstellung (PAR-239, '
      'PAR-241, „fix“)', () {
    /// Offene Einheit [kind] am Kalendertag [day] (synthetisch).
    void unitOn(DateTime day, PlanUnitKind kind, int id) {
      fs.data.planVersions[1] = PlanVersionRecord(
        id: 1,
        goalId: 1,
        createdAt: recalcNow,
        validFrom: DateTime.utc(2020),
        trigger: PlanTrigger.create,
        reason: 'start',
        version: const PlanVersion(),
        inputsJson: '{}',
        summaryJson: '{}',
      );
      fs.data.planUnits[id] = PlanUnit(
        id: id,
        day: day,
        kind: kind,
        phase: PlanPhase.build,
        weekIndex: 0,
        minutes: 40,
        segments: const [],
      );
      fs.data.planUnitPlan[id] = 1;
    }

    Future<void> legs(DateTime day, LegTrainingLevel level) =>
        w.session.manualTrainings.add(
          ManualTraining(
            day: day,
            kind: ManualTrainingKind.strengthLegs,
            duration: const Duration(minutes: 45),
            rpe: 8,
            legLevel: level,
          ),
        );

    HintService at(DateTime utc, Duration offset) => HintService(
      session: w.session,
      clock: FakeClock(utc, utcOffset: offset),
    );

    /// Ortszeit [local] (als UTC-Felder) bei Versatz [offset] in UTC.
    DateTime utcOf(DateTime local, Duration offset) => local.subtract(offset);

    for (final offset in const [Duration(hours: -8), Duration(hours: 14)]) {
      test(
        'Versatz ${offset.inHours} h: 23:59 am Tag T bleibt die harte '
        'Einheit ohne Hinweis, 00:01 an T+1 Hinweis mit „Locker laufen“',
        () async {
          final t = DateTime.utc(2030, 3, 1);
          final next = t.add(const Duration(days: 1));
          await legs(t, LegTrainingLevel.moderate);
          unitOn(t, PlanUnitKind.intervals, 1);
          unitOn(next, PlanUnitKind.intervals, 2);
          final late = await at(
            utcOf(DateTime.utc(2030, 3, 1, 23, 59), offset),
            offset,
          ).today();
          expect(late.hint?.code, isNot(HintCode.legTraining));
          final early = (await at(
            utcOf(DateTime.utc(2030, 3, 2, 0, 1), offset),
            offset,
          ).today()).hint;
          expect(early?.code, HintCode.legTraining);
          if (early == null) return;
          expect(early.code, HintCode.legTraining);
          expect(early.action, HintAction.easyRun);
          expect(early.evidenceOf(EvidenceKey.legTrainingDaysAgo), 1);
        },
      );
    }

    test(
      '„hart“ am Samstag 27.03.2027: Sonntag (Zeitumstellung, +1 h bis '
      '02:00, danach +2 h) und Montag (Wochenwechsel), Dienstag nicht',
      () async {
        final sat = DateTime.utc(2027, 3, 27);
        DateTime d(int n) => sat.add(Duration(days: n));
        await legs(sat, LegTrainingLevel.hard);
        for (var n = 0; n <= 3; n++) {
          unitOn(d(n), PlanUnitKind.tempo, n + 1);
        }
        const winter = Duration(hours: 1);
        const summer = Duration(hours: 2);
        // Samstag 23:59 (+1 h): Tag des Trainings, kein Hinweis.
        expect(
          (await at(
            utcOf(DateTime.utc(2027, 3, 27, 23, 59), winter),
            winter,
          ).today()).hint?.code,
          isNot(HintCode.legTraining),
        );
        // Sonntag 01:30 (+1 h) und 03:30 (+2 h): gestern.
        for (final (local, offset) in [
          (DateTime.utc(2027, 3, 28, 1, 30), winter),
          (DateTime.utc(2027, 3, 28, 3, 30), summer),
        ]) {
          final h = (await at(utcOf(local, offset), offset).today()).hint!;
          expect(h.code, HintCode.legTraining);
          expect(h.evidenceOf(EvidenceKey.legTrainingDaysAgo), 1);
          expect(h.evidenceOf(EvidenceKey.legTrainingDay), sat);
        }
        // Montag 00:01 (+2 h): vorgestern.
        final mon = (await at(
          utcOf(DateTime.utc(2027, 3, 29, 0, 1), summer),
          summer,
        ).today()).hint!;
        expect(mon.code, HintCode.legTraining);
        expect(mon.evidenceOf(EvidenceKey.legTrainingDaysAgo), 2);
        // Dienstag: kein Abstandstag mehr.
        final tue = await at(
          utcOf(DateTime.utc(2027, 3, 30, 0, 1), summer),
          summer,
        ).today();
        expect(tue.hint?.code, isNot(HintCode.legTraining));
      },
    );
  });

  group('Morgenfrage „Beine“ über Mitternacht (PAR-244, „fix“)', () {
    void unitOn(DateTime day, PlanUnitKind kind, int id) {
      fs.data.planVersions[1] = PlanVersionRecord(
        id: 1,
        goalId: 1,
        createdAt: recalcNow,
        validFrom: DateTime.utc(2020),
        trigger: PlanTrigger.create,
        reason: 'start',
        version: const PlanVersion(),
        inputsJson: '{}',
        summaryJson: '{}',
      );
      fs.data.planUnits[id] = PlanUnit(
        id: id,
        day: day,
        kind: kind,
        phase: PlanPhase.build,
        weekIndex: 0,
        minutes: 40,
        segments: const [],
      );
      fs.data.planUnitPlan[id] = 1;
    }

    HintService at(DateTime utc, Duration offset) => HintService(
      session: w.session,
      clock: FakeClock(utc, utcOffset: offset),
    );

    DateTime utcOf(DateTime local, Duration offset) => local.subtract(offset);

    for (final offset in const [Duration(hours: -8), Duration(hours: 14)]) {
      test('Versatz ${offset.inHours} h: Angabe 5 für T, 23:59 an T Hinweis '
          '„Stufe 5, fix“ mit „Locker laufen“; 00:01 an T+1 harte Einheit '
          'ohne Hinweis', () async {
        final t = DateTime.utc(2030, 3, 1);
        final next = t.add(const Duration(days: 1));
        await (w.session as LegFeelingStorage).legFeelings.setLegFeeling(
          t,
          LegFeeling.muchWorse,
        );
        unitOn(t, PlanUnitKind.intervals, 1);
        unitOn(next, PlanUnitKind.intervals, 2);
        final late = (await at(
          utcOf(DateTime.utc(2030, 3, 1, 23, 59), offset),
          offset,
        ).today()).hint;
        expect(late?.code, HintCode.legFeeling);
        expect(late?.action, HintAction.easyRun);
        expect(late?.evidenceOf(EvidenceKey.legFeelingLevel), 5);
        final early = await at(
          utcOf(DateTime.utc(2030, 3, 2, 0, 1), offset),
          offset,
        ).today();
        expect(early.hint?.code, isNot(HintCode.legFeeling));
      });
    }

    test('liest die Angabe von heute, nicht die von gestern', () async {
      await (w.session as LegFeelingStorage).legFeelings.setLegFeeling(
        ago(1),
        LegFeeling.muchWorse,
      );
      unitOn(today, PlanUnitKind.tempo, 1);
      expect((await service.today()).hint?.code, isNot(HintCode.legFeeling));
      await (w.session as LegFeelingStorage).legFeelings.setLegFeeling(
        today,
        LegFeeling.worse,
      );
      final h = (await service.today()).hint!;
      expect(h.code, HintCode.legFeeling);
      expect(h.evidenceOf(EvidenceKey.legFeelingLevel), 4);
    });
  });

  group('PAR-242: Einheit an einem Abstandstag zählt für PAR-182 nicht als '
      'RPE ≥ 6 (Tag der Einheit)', () {
    Future<void> legs(int daysAgo, LegTrainingLevel level) =>
        w.session.manualTrainings.add(
          ManualTraining(
            day: ago(daysAgo),
            kind: ManualTrainingKind.strengthLegs,
            duration: const Duration(minutes: 45),
            rpe: 8,
            legLevel: level,
          ),
        );

    /// Lauf von Ortszeit [from] bis [to] (als UTC-Felder) bei Versatz
    /// [offset], mit [rpe], einer locker geplanten Einheit am Tag
    /// [unitDaysAgo] zugeordnet.
    Future<void> easyRun(
      int unitDaysAgo,
      DateTime from,
      DateTime to,
      Duration offset,
      int rpe,
      int id,
    ) async {
      final run = await w.session.runs.create(
        startedAt: from.subtract(offset),
        mode: RunMode.gps,
      );
      await w.session.runs.setState(
        run.id,
        RunState.finished,
        endedAt: to.subtract(offset),
        endedUtcOffset: offset,
      );
      await w.session.subjective.save(run.id, RunSubjective(rpe: rpe));
      plan(unitDaysAgo, PlanUnitKind.easy, runId: run.id, id: id);
    }

    /// Drei locker geplante Einheiten: vor 2 Tagen RPE 7 über Mitternacht
    /// (23:30 bis 00:20 des Folgetags), vor 4 Tagen RPE 6, vor 6 Tagen
    /// RPE 3; heute eine lockere Einheit.
    Future<HintService> seed(Duration offset) async {
      DateTime local(int daysAgo, int h, int m) =>
          ago(daysAgo).add(Duration(hours: h, minutes: m));
      await easyRun(2, local(2, 23, 30), local(1, 0, 20), offset, 7, 10);
      await easyRun(4, local(4, 9, 0), local(4, 9, 40), offset, 6, 11);
      await easyRun(6, local(6, 9, 0), local(6, 9, 40), offset, 3, 12);
      plan(0, PlanUnitKind.easy, id: 13);
      return HintService(
        session: w.session,
        clock: FakeClock(
          today.add(const Duration(hours: 12)).subtract(offset),
          utcOffset: offset,
        ),
      );
    }

    for (final offset in const [Duration(hours: -8), Duration(hours: 14)]) {
      test('Versatz ${offset.inHours} h: ohne Beintraining Hinweis wie '
          'heute', () async {
        final h = (await (await seed(offset)).today()).hint!;
        expect(h.code, HintCode.effortAbovePlan);
        expect(h.evidenceOf(EvidenceKey.easyRunsAboveRpe), 2);
      });

      test('Versatz ${offset.inHours} h: „mittel“ vor 3 Tagen, Lauf über '
          'Mitternacht vom Abstandstag in den Folgetag zählt nach dem Tag '
          'der Einheit nicht, kein Hinweis', () async {
        await legs(3, LegTrainingLevel.moderate);
        final h = (await (await seed(offset)).today()).hint;
        expect(h?.code, isNot(HintCode.effortAbovePlan));
      });

      test(
        'Versatz ${offset.inHours} h: „mittel“ vor 2 Tagen: Abstandstag '
        'ist erst der Folgetag (Ende des Laufs), die Einheit zählt',
        () async {
          await legs(2, LegTrainingLevel.moderate);
          final h = (await (await seed(offset)).today()).hint!;
          expect(h.code, HintCode.effortAbovePlan);
          expect(h.evidenceOf(EvidenceKey.easyRunsAboveRpe), 2);
        },
      );
    }
  });

  group('PAR-178 mit anderer Sportart (PAR-233)', () {
    Future<int> setUpWeeks() async {
      await LoadSettings.saveAllRecorded(
        w.session.settings,
        true,
        at: recalcNow,
      );
      // 30 Tage Daten; 21 Tage davor je Woche 30 min, letzte 7 Tage 30 min.
      for (final d in [30, 22, 15, 8, 3]) {
        await addRun(d);
      }
      return addRun(2, sport: OtherSport.rope);
    }

    test(
      'ohne Zuordnung zählt die Sporteinheit nicht für den Anstieg',
      () async {
        await setUpWeeks();
        plan(2, PlanUnitKind.easy);
        expect(
          (await service.today()).hint?.code,
          isNot(HintCode.steepIncrease),
        );
      },
    );

    test('als ersetzte Einheit zählt sie mit ihrer Zeit', () async {
      final id = await setUpWeeks();
      plan(2, PlanUnitKind.easy, runId: id);
      expect((await service.today()).hint?.code, HintCode.steepIncrease);
    });

    test('als ersetzte Einheit zählt die Bewegungszeit, nicht die Dauer '
        '(PAR-232)', () async {
      final id = await setUpWeeks();
      plan(2, PlanUnitKind.easy, runId: id);
      // 30 min Dauer, 10 min Bewegungszeit: 30 + 10 min liegen unter dem
      // 1,5-Fachen des Wochenschnitts (45 min).
      await w.session.preprocessing.replace(
        id,
        StoredPreprocessing(
          summary: PreprocessingSummary(
            method: 'test',
            methodVersion: 1,
            parameterVersion: 1,
            computedAt: recalcNow,
            totalTime: const Duration(minutes: 30),
            movingTime: const Duration(minutes: 10),
          ),
        ),
      );
      expect((await service.today()).hint?.code, isNot(HintCode.steepIncrease));
    });
  });
}
