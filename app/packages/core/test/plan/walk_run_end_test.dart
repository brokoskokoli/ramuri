import 'package:core/core.dart';
import 'package:test/test.dart';

import 'workflow_env.dart';

/// Bestätigung „30 min am Stück möglich“ (PAR-065, FR-0139): Vorschau, Ende
/// der Geh-Lauf-Abfolge und Neuberechnung ab heute. Synthetische Daten: Ziel,
/// Läufe und Einheiten sind ausgedacht.

TrainingGoal _walkGoal() => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.fiveKilometers,
  targetDate: DateTime.utc(2027, 6, 1),
  runDays: const {2, 4, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.no,
);

PlanUnit _u(
  DateTime day, {
  PlanUnitKind kind = PlanUnitKind.walkRun,
  int? runId,
  bool pinned = false,
}) => PlanUnit(
  day: day,
  kind: kind,
  phase: PlanPhase.entry,
  weekIndex: 0,
  minutes: 30,
  segments: const [],
  runId: runId,
  pinned: pinned,
);

Matcher _storageFailure(StorageFailure f) =>
    throwsA(isA<StorageException>().having((x) => x.failure, 'failure', f));

/// Plan-Speicher, dessen Schreiben einer Fassung scheitert ([fail]).
class _FailingPlans implements PlanRepository {
  _FailingPlans(this.inner);
  final PlanRepository inner;
  bool fail = false;

  @override
  Future<PlanVersionRecord> writeVersion(PlanVersionDraft draft) async {
    if (fail) throw const StorageException(StorageFailure.failed);
    return inner.writeVersion(draft);
  }

  @override
  Future<PlanAssignResult> assignRun(
    int unitId,
    int? runId, {
    required int? expectedRunId,
  }) => inner.assignRun(unitId, runId, expectedRunId: expectedRunId);
  @override
  Future<TrainingGoal?> currentGoal() => inner.currentGoal();
  @override
  Future<List<PlanUnit>> unitsBetween(DateTime from, DateTime to) =>
      inner.unitsBetween(from, to);
  @override
  Future<PlanUnit?> unitOn(DateTime day) => inner.unitOn(day);
  @override
  Future<List<PlanVersionRecord>> history() => inner.history();
  @override
  Future<void> confirmMove(
    int unitId,
    DateTime newDay, {
    required DateTime today,
  }) => inner.confirmMove(unitId, newDay, today: today);
  @override
  Future<void> replaceUnit(
    int unitId,
    PlanUnit replacement, {
    required DateTime today,
  }) => inner.replaceUnit(unitId, replacement, today: today);
  @override
  Future<void> setRestDay(
    PlanUnit rest, {
    required DateTime today,
    required int? expectedUnitId,
    DateTime? moveUnitTo,
  }) => inner.setRestDay(
    rest,
    today: today,
    expectedUnitId: expectedUnitId,
    moveUnitTo: moveUnitTo,
  );
  @override
  Future<void> clearRestDay(DateTime day, {required DateTime today}) =>
      inner.clearRestDay(day, today: today);
}

/// Sitzung mit [_FailingPlans]; alles andere geht an die echte Sitzung.
class _FailingSession
    implements StorageSession, PlanStorage, GoalStorage, WarningStorage {
  _FailingSession(this.s) : plans = _FailingPlans((s as PlanStorage).plans);
  final StorageSession s;

  @override
  final _FailingPlans plans;
  @override
  GoalStore get goals => (s as GoalStorage).goals;
  @override
  WarningStore get warning => (s as WarningStorage).warning;
  @override
  RunStore get runs => s.runs;
  @override
  RunMarkerStore get markers => s.markers;
  @override
  RawDataStore get rawData => s.rawData;
  @override
  PreprocessingStore get preprocessing => s.preprocessing;
  @override
  RatedSectionStore get sections => s.sections;
  @override
  ComputedValueStore get values => s.values;
  @override
  ProfileStore get profile => s.profile;
  @override
  SettingsStore get settings => s.settings;
  @override
  KnownDeviceStore get devices => s.devices;
  @override
  ConsentStore get consents => s.consents;
  @override
  RunSubjectiveStore get subjective => s.subjective;
  @override
  ManualTrainingStore get manualTrainings => s.manualTrainings;
  @override
  Future<void> deleteRun(int runId) => s.deleteRun(runId);
  @override
  Future<void> deleteAll() => s.deleteAll();
  @override
  Future<void> close() => s.close();
}

void main() {
  final today = workflowToday; // Mittwoch, 11.11.2026
  DateTime day(int n) => workflowDay(n);
  final monday = day(-2);

  group('Vorschau', () {
    final inputs = PlanInputs.forNewGoal(_walkGoal(), day(-9));

    test('aktive Abfolge mit offenen Einheiten ab heute: Zahl, Termine, '
        'Wochenzeit 30 min je Lauftag', () {
      final p = walkRunEndPreview(
        inputs: inputs,
        units: [
          _u(day(-1), runId: 7), // erledigt
          _u(day(-3)), // vergangen, offen
          _u(today), // heute offen: zählt
          _u(day(2), pinned: true),
          _u(day(4)),
          _u(day(6), kind: PlanUnitKind.rest, pinned: true),
        ],
        goal: _walkGoal(),
        today: today,
      );
      expect(inputs.walkRunStart, isNotNull);
      expect(p, isNotNull);
      expect(p!.from, today);
      expect(p.openUnits, 3);
      expect(p.pinnedUnits, 1);
      expect(p.startWeeklyMinutes, 90);
    });

    test('ohne Abfolge in den Eingaben: keine Aktion', () {
      final plain = PlanInputs.forNewGoal(workflowGoal(), day(-9));
      expect(plain.walkRunStart, isNull);
      expect(
        walkRunEndPreview(
          inputs: plain,
          units: [_u(day(1))],
          goal: _walkGoal(),
          today: today,
        ),
        isNull,
      );
    });

    test('nur vergangene oder erledigte Geh-Lauf-Einheiten: keine Aktion', () {
      expect(
        walkRunEndPreview(
          inputs: inputs,
          units: [
            _u(day(-1)),
            _u(today, runId: 3),
            _u(day(1), kind: PlanUnitKind.easy),
          ],
          goal: _walkGoal(),
          today: today,
        ),
        isNull,
      );
    });
  });

  group('applyWalkRunEnd', () {
    test('Abfolge endet, Anker Montag, Zählung und Schutzfrist bleiben', () {
      final base = PlanInputs.forNewGoal(_walkGoal(), day(-9)).copyWith(
        weekCountOffset: 3,
        noHardUntil: day(5),
        lastWeekMinutes: 80,
        achievedShare: 0.9,
        easyPaceSecondsPerKm: 420,
        easyRunCount: 4,
      );
      final out = applyWalkRunEnd(base, from: today, startWeeklyMinutes: 90);
      expect(out.walkRunStart, isNull);
      expect(out.walkRunFrom, isNull);
      expect(out.walkRunWeeks, 0);
      expect(out.anchor, monday);
      expect(out.startWeeklyMinutes, 90);
      expect(out.weekCountOffset, 3);
      expect(out.noHardUntil, day(5));
      expect(out.easyPaceSecondsPerKm, 420);
      expect(out.easyRunCount, 4);
      expect(out.lastWeekMinutes, isNull);
      expect(out.achievedShare, isNull);
    });
  });

  group('Bestätigung im Ablauf', () {
    /// Plan mit Geh-Lauf-Abfolge seit Montag der Vorwoche; der Lauf am
    /// Dienstag der Vorwoche ist erledigt, die Einheit am Donnerstag dieser
    /// Woche hat einen festen Termin am Freitag. Uhr: heute mittags.
    Future<WorkflowEnv> walkPlan({WorkflowEnv? env}) async {
      final e = env ?? await WorkflowEnv.open();
      e.clock.set(workflowLocalAt(day(-9)));
      await e.saveGoal(_walkGoal());
      final runId = (await e.session.runs.create(
        startedAt: workflowLocalAt(day(-8), 8),
      )).id;
      final tue = (await e.plans.unitsBetween(day(-8), day(-8))).single;
      expect(tue.kind, PlanUnitKind.walkRun);
      await e.plans.assignRun(tue.id!, runId, expectedRunId: null);
      e.clock.set(workflowNow);
      final thu = (await e.plans.unitsBetween(day(1), day(1))).single;
      expect(thu.kind, PlanUnitKind.walkRun);
      await e.plans.confirmMove(thu.id!, day(2), today: today);
      return e;
    }

    test(
      'neue Fassung ab heute: durchgehende Läufe, erledigte und '
      'vergangene Einheiten und fester Termin bleiben, Prüftag bleibt',
      () async {
        final e = await walkPlan();
        final before = await e.plans.unitsBetween(day(-9), day(-1));
        final history = await e.plans.history();
        final preview = await e.service.walkRunEnd(
          history.last,
          await e.plans.unitsBetween(history.last.inputs.anchor, planFarFuture),
          null,
          today,
        );
        expect(preview, isNotNull);
        final check = workflowDayText(day(-30));
        await e.session.settings.set(
          planLastCheckDayKey,
          check,
          at: workflowNow,
        );

        await e.service.endWalkRun();

        final h = await e.plans.history();
        expect(h, hasLength(history.length + 1));
        expect(h.last.trigger, PlanTrigger.manual);
        expect(h.last.reason, walkRunEndedReason);
        expect(h.last.inputs.walkRunStart, isNull);
        expect(h.last.inputs.walkRunWeeks, 0);
        expect(h.last.inputs.anchor, monday);
        expect(h.last.inputs.startWeeklyMinutes, 90);
        expect(await e.session.settings.get(planLastCheckDayKey), check);
        // Vergangenes unverändert, auch der erledigte Lauf.
        final after = await e.plans.unitsBetween(day(-9), day(-1));
        expect(
          [for (final u in after) (u.day, u.kind, u.runId, u.minutes)],
          [for (final u in before) (u.day, u.kind, u.runId, u.minutes)],
        );
        expect(after.where((u) => u.runId != null), hasLength(1));
        // Ab heute keine Geh-Lauf-Einheit mehr, aber Läufe.
        final future = await e.plans.unitsBetween(today, planFarFuture);
        expect(future.where((u) => u.kind == PlanUnitKind.walkRun), isEmpty);
        expect(
          future.where(
            (u) => u.kind != PlanUnitKind.rest && u.segments.isNotEmpty,
          ),
          isNotEmpty,
        );
        // Der feste Termin am Freitag bleibt als Lauf.
        final fri = future.where((u) => u.day == day(2)).single;
        expect(fri.pinned, isTrue);
        expect(fri.kind, isNot(PlanUnitKind.rest));
        expect(
          await e.service.walkRunEnd(
            h.last,
            await e.plans.unitsBetween(h.last.inputs.anchor, planFarFuture),
            null,
            today,
          ),
          isNull,
          reason: 'nach der Bestätigung keine Aktion mehr',
        );
      },
    );

    test('spätere Zieländerung mit weiter „nein“ im Ziel: Abfolge bleibt '
        'beendet, kein Hinweis auf Geh-Lauf (PAR-115)', () async {
      final e = await walkPlan();
      await e.service.endWalkRun();
      final changed = TrainingGoal(
        type: GoalType.distance,
        distance: GoalDistance.fiveKilometers,
        targetDate: DateTime.utc(2027, 6, 1),
        runDays: const {1, 3, 5, 6},
        maxSessionSeconds: 7200,
        weeklyCapSeconds: 240 * 60.0,
        createdAt: DateTime.utc(2026, 11, 1),
        hardSessionEnabled: true,
        canRun30: ContinuousRun30.no,
      );
      final check = await e.service.checkGoal(changed);
      expect(check.walkRun, isFalse);
      final n = (await e.plans.history()).length;

      await e.service.saveGoal(changed);

      final h = await e.plans.history();
      expect(h, hasLength(n + 1));
      expect(h.last.trigger, PlanTrigger.goalChange);
      expect(h.last.inputs.walkRunStart, isNull);
      expect(h.last.inputs.walkRunWeeks, 0);
      final future = await e.plans.unitsBetween(today, planFarFuture);
      expect(future.where((u) => u.kind == PlanUnitKind.walkRun), isEmpty);
      expect(future.where((u) => u.kind != PlanUnitKind.rest), isNotEmpty);
    });

    test('heute erledigte Geh-Lauf-Einheit bleibt, zählt nicht in der '
        'Vorschau; die übrigen ab heute werden Läufe', () async {
      final e = await WorkflowEnv.open();
      e.clock.set(workflowLocalAt(day(-9)));
      await e.saveGoal(_walkGoal());
      // Heute ist Dienstag (day(-1)), der Lauf des Tages ist schon erledigt.
      final tuesday = day(-1);
      e.clock.set(workflowLocalAt(tuesday, 18));
      final runId = (await e.session.runs.create(
        startedAt: workflowLocalAt(tuesday, 8),
      )).id;
      final unit = (await e.plans.unitsBetween(tuesday, tuesday)).single;
      expect(unit.kind, PlanUnitKind.walkRun);
      await e.plans.assignRun(unit.id!, runId, expectedRunId: null);
      final last = (await e.plans.history()).last;
      final units = await e.plans.unitsBetween(
        last.inputs.anchor,
        planFarFuture,
      );
      final preview = await e.service.walkRunEnd(last, units, null, tuesday);
      final open = units.where(
        (u) =>
            u.kind == PlanUnitKind.walkRun &&
            u.runId == null &&
            !u.day.isBefore(tuesday),
      );
      expect(preview!.openUnits, open.length);

      await e.service.endWalkRun();

      final future = await e.plans.unitsBetween(tuesday, planFarFuture);
      final done = future.where((u) => u.day == tuesday).single;
      expect(done.kind, PlanUnitKind.walkRun, reason: 'erledigt, bleibt');
      expect(done.runId, runId);
      expect(
        future.where((u) => u.kind == PlanUnitKind.walkRun && u.runId == null),
        isEmpty,
      );
      expect(future.where((u) => u.kind == PlanUnitKind.easy), isNotEmpty);
    });

    test('erneutes Bestätigen und neues Öffnen: nichts geschrieben, '
        'Abfolge bleibt beendet', () async {
      final e = await walkPlan();
      await e.service.endWalkRun();
      final n = (await e.plans.history()).length;
      await expectLater(
        e.service.endWalkRun(),
        _storageFailure(StorageFailure.notFound),
      );
      await e.openPlan();
      await e.manual();
      final h = await e.plans.history();
      expect(h.length, greaterThanOrEqualTo(n));
      expect(h.last.inputs.walkRunStart, isNull);
      final future = await e.plans.unitsBetween(today, planFarFuture);
      expect(future.where((u) => u.kind == PlanUnitKind.walkRun), isEmpty);
    });

    test('unter Warnsignal keine Aktion und nichts geschrieben; nach dem '
        'Aufheben wieder', () async {
      final e = await walkPlan();
      final before = (await e.plans.history()).last;
      final walkUnits = await e.plans.unitsBetween(
        before.inputs.anchor,
        planFarFuture,
      );
      await e.reportWarning();
      final n = (await e.plans.history()).length;
      final warning = await e.warning.read();
      expect(warning, isNotNull);
      Future<WalkRunEndPreview?> preview(WarningSignal? w) async {
        final last = (await e.plans.history()).last;
        return e.service.walkRunEnd(
          last,
          await e.plans.unitsBetween(last.inputs.anchor, planFarFuture),
          w,
          today,
        );
      }

      expect(await preview(warning), isNull);
      // Auch mit noch offenen Geh-Lauf-Einheiten: das Warnsignal allein
      // verhindert die Aktion.
      expect(
        await e.service.walkRunEnd(before, walkUnits, null, today),
        isNotNull,
      );
      expect(
        await e.service.walkRunEnd(before, walkUnits, warning, today),
        isNull,
      );
      await expectLater(
        e.service.endWalkRun(),
        _storageFailure(StorageFailure.rejected),
      );
      expect(await e.plans.history(), hasLength(n));
      expect(await e.warning.read(), isNotNull);
      final rest = await e.plans.unitsBetween(today, planFarFuture);
      expect(rest.every((u) => u.kind == PlanUnitKind.rest), isTrue);
      await e.service.liftWarning();
      expect(await preview(null), isNotNull);
    });

    test('ohne Ziel oder Plan: notFound', () async {
      final e = await WorkflowEnv.open();
      await expectLater(
        e.service.endWalkRun(),
        _storageFailure(StorageFailure.notFound),
      );
      expect(await e.plans.history(), isEmpty);
    });

    test('Plan ohne Abfolge: notFound, nichts geschrieben', () async {
      final e = await WorkflowEnv.open();
      await e.saveGoal(workflowGoal());
      final n = (await e.plans.history()).length;
      await expectLater(
        e.service.endWalkRun(),
        _storageFailure(StorageFailure.notFound),
      );
      expect(await e.plans.history(), hasLength(n));
    });

    test('Lesefehler: Ausnahme, Plan und Abfolge bleiben', () async {
      final e = await walkPlan();
      final n = (await e.plans.history()).length;
      e.reader.fails = true;
      await expectLater(e.service.endWalkRun(), throwsA(isA<StateError>()));
      final h = await e.plans.history();
      expect(h, hasLength(n));
      expect(h.last.inputs.walkRunStart, isNotNull);
    });

    test('Schreibfehler: Ausnahme, Plan und Abfolge bleiben, danach '
        'gelingt die Bestätigung', () async {
      final base = await WorkflowEnv.open();
      final failing = _FailingSession(base.session);
      final e = await walkPlan(env: WorkflowEnv(failing));
      final n = (await e.plans.history()).length;
      failing.plans.fail = true;
      await expectLater(
        e.service.endWalkRun(),
        _storageFailure(StorageFailure.failed),
      );
      var h = await e.plans.history();
      expect(h, hasLength(n));
      expect(h.last.inputs.walkRunStart, isNotNull);
      failing.plans.fail = false;
      await e.service.endWalkRun();
      h = await e.plans.history();
      expect(h, hasLength(n + 1));
      expect(h.last.inputs.walkRunStart, isNull);
    });
  });
}
