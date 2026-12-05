import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

// Synthetische Daten: Ziel, Plan und Readiness-Reihen sind ausgedacht.
final _d0 = DateTime.utc(2026, 11, 11); // Mittwoch
DateTime _day(int n) => _d0.add(Duration(days: n));
DateTime _now(int n) => DateTime.utc(2026, 11, 11, 8).add(Duration(days: n));

TrainingGoal _goal() => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: DateTime(2027, 6, 1),
  runDays: const {2, 4, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1),
  hardSessionEnabled: true,
  canRun30: ContinuousRun30.yes,
);

String _sig(PlanUnit u) =>
    '${u.day.toIso8601String()}|${u.kind.name}|${u.minutes}|'
    '${[for (final s in u.segments) '${s.kind.name}:${s.minutes}'].join(',')}|'
    '${u.pinned}|${u.fixed.name}|${u.runId}';

class _Env {
  _Env(this.session) : plans = (session as PlanStorage).plans;
  final StorageSession session;
  final PlanRepository plans;
  SettingsStore get settings => session.settings;
  WarningStore get warning => (session as WarningStorage).warning;

  static Future<_Env> open({
    PlanAdaptationMode mode = PlanAdaptationMode.fixed,
  }) async {
    final e = _Env(
      await FakeStorage().open(Uint8List.fromList(List.generate(32, (i) => i))),
    );
    await (e.session as GoalStorage).goals.save(_goal(), today: _day(0));
    // Hohe Start-Wochenzeit: jede Woche mit harter Einheit.
    await e.recalc(
      PlanTrigger.create,
      0,
      inputs: PlanInputs.forNewGoal(
        _goal(),
        _day(0),
      ).copyWith(startWeeklyMinutes: 180),
    );
    await e.setMode(mode, 0);
    return e;
  }

  Future<void> setMode(PlanAdaptationMode m, int n) =>
      SettingsPlanAdaptationStore(settings).set(m, at: _now(n));

  Future<PlanRecalculation> recalc(
    PlanTrigger t,
    int n, {
    Iterable<PlanReadinessDay> readiness = const [],
    PlanInputs? inputs,
    String? reason,
    Iterable<ManualTraining> manual = const [],
    LegFeeling? legs,
  }) => recalculatePlan(
    plans: plans,
    settings: settings,
    trigger: t,
    today: _day(n),
    now: _now(n),
    readiness: readiness,
    inputs: inputs,
    reason: reason,
    warning: warning,
    manualTrainings: manual,
    legFeeling: legs,
  );

  Future<List<PlanUnit>> all() => plans.unitsBetween(_day(-30), _day(400));

  Future<PlanUnit> on(int n) async => (await plans.unitOn(_day(n)))!;
}

/// Erster Tag ab [from] mit einer harten Einheit im gespeicherten Plan.
Future<int> _firstHard(_Env e, {int from = 1}) async {
  for (var n = from; n < from + 28; n++) {
    final u = await e.plans.unitOn(_day(n));
    if (u != null && u.isHard) return n;
  }
  fail('kein harter Tag ab $from');
}

PlanReadinessDay _value(int n, int value) => PlanReadinessDay.number(
  day: _day(n),
  value: value,
  drivers: const [ReadinessFactorId.hrv, ReadinessFactorId.sleep],
);

/// Härte einer Einheit für „steigt nie“: Ruhe < locker/lang < hart.
int _rank(PlanUnit u) => switch (u.kind) {
  PlanUnitKind.rest => 0,
  PlanUnitKind.intervals || PlanUnitKind.tempo || PlanUnitKind.progressive => 2,
  _ => 1,
};

/// Nachtrag „Kraft Beine/Hüfte“ am Tag [n] (synthetisch).
ManualTraining _legs(int n, LegTrainingLevel level) => ManualTraining(
  day: _day(n),
  kind: ManualTrainingKind.strengthLegs,
  duration: const Duration(minutes: 40),
  rpe: 7,
  legLevel: level,
);

WarningHeld _held(int n) => WarningHeld(
  day: _day(n),
  kind: PlanUnitKind.intervals,
  fixed: PlanUnitFixed.none,
  pinned: false,
);

RecoveryEased _legEase(int n) => RecoveryEased.legTraining(
  unit: _held(n),
  leg: LegRestCause(trainingDay: _day(-1), level: LegTrainingLevel.hard),
);

RecoveryEased _readinessEase(int n) =>
    RecoveryEased(unit: _held(n), band: ReadinessBand.recoveryAdvised);

/// Fassung ab Tag [from] mit den Lockerungen [eased] im `summary`.
PlanVersionRecord _withEased(
  int id,
  int from,
  List<Map<String, Object?>> eased,
) => PlanVersionRecord(
  id: id,
  goalId: 1,
  createdAt: _now(from),
  validFrom: _day(from),
  trigger: PlanTrigger.weekly,
  reason: 'weekly',
  version: const PlanVersion(),
  inputsJson: '{}',
  summaryJson: jsonEncode({planRecoveryKey: eased}),
);

void main() {
  group('newRecoveryEased (neue Lockerungen einer Fassung)', () {
    List<(DateTime, RecoveryEaseCause)> fresh(
      PlanVersionRecord v,
      PlanVersionRecord? previous,
    ) => [for (final e in newRecoveryEased(v, previous)) (e.day, e.cause)];

    test('neu gegenüber der vorigen Fassung: enthalten', () {
      final prev = _withEased(1, 0, [_legEase(0).toJson()]);
      final v = _withEased(2, 0, [_legEase(0).toJson(), _legEase(1).toJson()]);
      expect(fresh(v, prev), [(_day(1), RecoveryEaseCause.legTraining)]);
    });

    test('schon in der vorigen Fassung mit derselben Ursache: nicht '
        'enthalten', () {
      final prev = _withEased(1, 0, [
        _legEase(1).toJson(),
        _readinessEase(2).toJson(),
      ]);
      final v = _withEased(2, 0, [
        _legEase(1).toJson(),
        _readinessEase(2).toJson(),
      ]);
      expect(fresh(v, prev), isEmpty);
    });

    test('gleicher Tag und Ursache, andere Stufe oder anderer Tag des '
        'Beintrainings: enthalten (neue Begründung)', () {
      RecoveryEased leg(int trainingDay, LegTrainingLevel level) =>
          RecoveryEased.legTraining(
            unit: _held(1),
            leg: LegRestCause(trainingDay: _day(trainingDay), level: level),
          );
      final prev = _withEased(1, 0, [leg(0, LegTrainingLevel.hard).toJson()]);
      expect(
        fresh(
          _withEased(2, 0, [leg(0, LegTrainingLevel.moderate).toJson()]),
          prev,
        ),
        [(_day(1), RecoveryEaseCause.legTraining)],
      );
      expect(
        fresh(
          _withEased(2, 0, [leg(-1, LegTrainingLevel.hard).toJson()]),
          prev,
        ),
        [(_day(1), RecoveryEaseCause.legTraining)],
      );
    });

    test('gleicher Tag, andere Ursache: enthalten', () {
      final prev = _withEased(1, 0, [_readinessEase(1).toJson()]);
      final v = _withEased(2, 0, [_legEase(1).toJson()]);
      expect(fresh(v, prev), [(_day(1), RecoveryEaseCause.legTraining)]);
      final prev2 = _withEased(1, 0, [_legEase(1).toJson()]);
      final v2 = _withEased(2, 0, [_readinessEase(1).toJson()]);
      expect(fresh(v2, prev2), [(_day(1), RecoveryEaseCause.readiness)]);
    });

    test('Tag vor validFrom: nicht enthalten, Tag gleich validFrom: '
        'enthalten', () {
      final v = _withEased(2, 1, [
        _legEase(0).toJson(),
        _legEase(1).toJson(),
        _readinessEase(0).toJson(),
      ]);
      expect(fresh(v, null), [(_day(1), RecoveryEaseCause.legTraining)]);
      expect(fresh(v, _withEased(1, 0, const [])), [
        (_day(1), RecoveryEaseCause.legTraining),
      ]);
    });

    test('ohne vorige Fassung: alle ab validFrom, in der Reihenfolge des '
        'summary', () {
      final v = _withEased(1, 0, [
        _readinessEase(0).toJson(),
        _legEase(1).toJson(),
        _legEase(2).toJson(),
      ]);
      expect(fresh(v, null), [
        (_day(0), RecoveryEaseCause.readiness),
        (_day(1), RecoveryEaseCause.legTraining),
        (_day(2), RecoveryEaseCause.legTraining),
      ]);
    });

    test('alte Fassung ohne cause gilt als readiness', () {
      final old = _readinessEase(1).toJson()..remove('cause');
      final prev = _withEased(1, 0, [old]);
      expect(
        fresh(_withEased(2, 0, [_readinessEase(1).toJson()]), prev),
        isEmpty,
      );
      expect(fresh(_withEased(2, 0, [_legEase(1).toJson()]), prev), [
        (_day(1), RecoveryEaseCause.legTraining),
      ]);
      // Auch in der neuen Fassung selbst.
      expect(fresh(_withEased(2, 0, [old]), null), [
        (_day(1), RecoveryEaseCause.readiness),
      ]);
    });
  });

  group('legEaseChanged (Prüfung nach einem Nachtrag, PAR-241)', () {
    PlanUnit unit(int n, PlanUnitKind kind) => PlanUnit(
      day: _day(n),
      kind: kind,
      phase: PlanPhase.values.first,
      weekIndex: 0,
      minutes: 45,
      segments: const [],
    );
    RecoveryEased legEased(int n, int trainingDay) => RecoveryEased.legTraining(
      unit: WarningHeld(
        day: _day(n),
        kind: PlanUnitKind.intervals,
        fixed: PlanUnitFixed.none,
        pinned: false,
        minutes: 45,
      ),
      leg: LegRestCause(
        trainingDay: _day(trainingDay),
        level: LegTrainingLevel.moderate,
      ),
    );

    // Synthetisch: harte Einheiten heute (Tag 1) und morgen (Tag 2); die
    // von heute ist nach „mittel“ gestern (Tag 0) gelockert.
    final units = [unit(1, PlanUnitKind.easy), unit(2, PlanUnitKind.intervals)];
    final eased = [legEased(1, 0)];

    test('unveränderter Nachtrag: keine Änderung', () {
      expect(
        legEaseChanged(
          units: units,
          eased: eased,
          legRest: legRestDays([_legs(0, LegTrainingLevel.moderate)]),
          today: _day(1),
        ),
        isFalse,
      );
    });

    test('Tag des Nachtrags von gestern auf heute verschoben: gleich viele '
        'gelockerte Tage, aber andere (morgen statt heute) – Änderung', () {
      expect(
        legEaseChanged(
          units: units,
          eased: eased,
          legRest: legRestDays([_legs(1, LegTrainingLevel.moderate)]),
          today: _day(1),
        ),
        isTrue,
      );
    });

    test('Nachtrag gelöscht: Änderung', () {
      expect(
        legEaseChanged(
          units: units,
          eased: eased,
          legRest: legRestDays(const []),
          today: _day(1),
        ),
        isTrue,
      );
    });
  });

  group('legEaseChanged: Begründung ändert sich, Tage bleiben (PAR-241)', () {
    PlanUnit unit(int n, PlanUnitKind kind) => PlanUnit(
      day: _day(n),
      kind: kind,
      phase: PlanPhase.values.first,
      weekIndex: 0,
      minutes: 45,
      segments: const [],
    );
    WarningHeld before(int n) => WarningHeld(
      day: _day(n),
      kind: PlanUnitKind.intervals,
      fixed: PlanUnitFixed.none,
      pinned: false,
      minutes: 45,
    );
    RecoveryEased legEased(int n, int trainingDay, LegTrainingLevel level) =>
        RecoveryEased.legTraining(
          unit: before(n),
          leg: LegRestCause(trainingDay: _day(trainingDay), level: level),
        );

    // Synthetisch: heute ist Tag 1. Die einzige harte Einheit liegt heute,
    // am Folgetag des Nachtrags (gespeichert gelockert); morgen ist locker.
    // So lockern „mittel“ gestern, „hart“ gestern und „hart“ vorgestern
    // dieselben Tage.
    final units = [unit(1, PlanUnitKind.easy), unit(2, PlanUnitKind.easy)];

    bool changed(List<RecoveryEased> eased, ManualTraining legs) =>
        legEaseChanged(
          units: units,
          eased: eased,
          legRest: legRestDays([legs]),
          today: _day(1),
        );

    test('Nachtrag gestern „hart“ → „mittel“: Änderung', () {
      expect(
        changed([
          legEased(1, 0, LegTrainingLevel.hard),
        ], _legs(0, LegTrainingLevel.moderate)),
        isTrue,
      );
    });

    test('Nachtrag gestern „mittel“ auf vorgestern „hart“ verschoben, '
        'Lockerung heute bleibt: Änderung', () {
      expect(
        changed([
          legEased(1, 0, LegTrainingLevel.moderate),
        ], _legs(-1, LegTrainingLevel.hard)),
        isTrue,
      );
    });

    test('gleiche Stufe und gleicher Tag: keine Änderung', () {
      expect(
        changed([
          legEased(1, 0, LegTrainingLevel.hard),
        ], _legs(0, LegTrainingLevel.hard)),
        isFalse,
      );
    });

    test('Lockerung nach PAR-173 am Tag bleibt unberührt: keine Änderung', () {
      expect(
        changed([
          RecoveryEased(unit: before(1), band: ReadinessBand.recoveryAdvised),
        ], _legs(0, LegTrainingLevel.moderate)),
        isFalse,
      );
    });
  });

  group('easeReasonChanged (Fassung bei gleichen Einheiten)', () {
    RecoveryEased legEased(int n, int trainingDay, LegTrainingLevel level) =>
        RecoveryEased.legTraining(
          unit: _held(n),
          leg: LegRestCause(trainingDay: _day(trainingDay), level: level),
        );

    test('gleicher Tag, gleiche Ursache, andere Stufe: wahr', () {
      expect(
        easeReasonChanged(
          before: [legEased(1, 0, LegTrainingLevel.hard)],
          after: [legEased(1, 0, LegTrainingLevel.moderate)],
          today: _day(1),
        ),
        isTrue,
      );
    });

    test('gleiche Begründung: falsch', () {
      expect(
        easeReasonChanged(
          before: [legEased(1, 0, LegTrainingLevel.hard)],
          after: [legEased(1, 0, LegTrainingLevel.hard)],
          today: _day(1),
        ),
        isFalse,
      );
    });

    test('andere Begründung nur an einem Tag vor heute: falsch', () {
      expect(
        easeReasonChanged(
          before: [legEased(0, -1, LegTrainingLevel.hard)],
          after: [legEased(0, -1, LegTrainingLevel.moderate)],
          today: _day(1),
        ),
        isFalse,
      );
    });

    test('Tag nur in einer Liste (Einheiten ändern sich selbst): falsch', () {
      expect(
        easeReasonChanged(
          before: [legEased(1, 0, LegTrainingLevel.hard)],
          after: const [],
          today: _day(1),
        ),
        isFalse,
      );
    });
  });

  group('Lockerung nach Beintraining (PAR-241)', () {
    test('adaptiv, gestern „hart“, heute harte Einheit: heute lockerer Lauf '
        'gleicher Dauer, Fassung mit Grund und Ursache (Tag, Stufe)', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final before = await e.on(h);
      final others = [
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ];
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonLegTraining,
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
      );
      expect(r.wasWritten, isTrue);
      final after = await e.on(h);
      expect(after.kind, PlanUnitKind.easy);
      expect(after.minutes, before.minutes);
      expect([
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ], others);
      final v = (await e.plans.history()).last;
      expect(v.reason, planReasonLegTraining);
      final eased = recoveryEasedFromSummary(v.summary);
      expect(eased, hasLength(1));
      expect(eased.single.cause, RecoveryEaseCause.legTraining);
      expect(eased.single.day, _day(h));
      expect(eased.single.unit.kind, before.kind);
      expect(eased.single.leg!.trainingDay, _day(h - 1));
      expect(eased.single.leg!.level, LegTrainingLevel.hard);
      expect(eased.single.band, isNull);
      // Nur Tag und Stufe, keine RPE und keine Dauer des Nachtrags.
      final entry = (v.summary[planRecoveryKey]! as List).single as Map;
      expect(
        entry.keys.toSet().difference(
          WarningHeld.fromJson(entry)!.toJson().keys.toSet(),
        ),
        {'cause', 'legDay', 'legLevel'},
      );
    });

    for (final kind in [
      PlanUnitKind.intervals,
      PlanUnitKind.tempo,
      PlanUnitKind.progressive,
    ]) {
      test('${kind.name} an einem Abstandstag wird locker', () {
        final unit = PlanUnit(
          day: _day(1),
          kind: kind,
          phase: PlanPhase.values.first,
          weekIndex: 0,
          minutes: 45,
          segments: const [],
        );
        expect(recoveryEasable(unit), isTrue);
        final out = applyRecoveryEase(
          units: [unit],
          today: _day(1),
          mode: PlanAdaptationMode.adaptive,
          ease: (x) => PlanUnit(
            day: x.day,
            kind: PlanUnitKind.easy,
            phase: x.phase,
            weekIndex: x.weekIndex,
            minutes: x.minutes,
            segments: const [],
          ),
          legRest: legRestDays([_legs(0, LegTrainingLevel.moderate)]),
        );
        expect(out.units.single.kind, PlanUnitKind.easy);
        expect(out.eased.single.cause, RecoveryEaseCause.legTraining);
        expect(out.eased.single.leg!.level, LegTrainingLevel.moderate);
        // „fix“: unverändert.
        final fixed = applyRecoveryEase(
          units: [unit],
          today: _day(1),
          mode: PlanAdaptationMode.fixed,
          ease: (x) => PlanUnit(
            day: x.day,
            kind: PlanUnitKind.easy,
            phase: x.phase,
            weekIndex: x.weekIndex,
            minutes: x.minutes,
            segments: const [],
          ),
          legRest: legRestDays([_legs(0, LegTrainingLevel.moderate)]),
        );
        expect(fixed.units.single.kind, kind);
        expect(fixed.eased, isEmpty);
      });
    }

    test('„hart“ am Samstag 27.03.2027: harte Einheiten am Sonntag '
        '(Zeitumstellung) und Montag (Wochenwechsel) werden locker, am '
        'Dienstag nicht', () {
      PlanUnit hard(int day) => PlanUnit(
        day: DateTime.utc(2027, 3, day),
        kind: PlanUnitKind.intervals,
        phase: PlanPhase.values.first,
        weekIndex: day < 29 ? 0 : 1,
        minutes: 45,
        segments: const [],
      );
      final legRest = legRestDays([
        ManualTraining(
          day: DateTime.utc(2027, 3, 27),
          kind: ManualTrainingKind.strengthLegs,
          duration: const Duration(minutes: 45),
          rpe: 8,
          legLevel: LegTrainingLevel.hard,
        ),
      ]);
      // Heute ist jeweils der Ortstag nach Sonntag 00:01 (+1 h) bzw.
      // Montag 00:01 (+2 h); der Plan rechnet mit Kalendertagen.
      for (final today in [
        DateTime.utc(2027, 3, 28),
        DateTime.utc(2027, 3, 29),
      ]) {
        final out = applyRecoveryEase(
          units: [
            for (final d in [28, 29, 30]) hard(d),
          ],
          today: today,
          mode: PlanAdaptationMode.adaptive,
          ease: (x) => PlanUnit(
            day: x.day,
            kind: PlanUnitKind.easy,
            phase: x.phase,
            weekIndex: x.weekIndex,
            minutes: x.minutes,
            segments: const [],
          ),
          legRest: legRest,
        );
        final byDay = {for (final u in out.units) u.day.day: u.kind};
        if (today.day == 28) {
          expect(byDay[28], PlanUnitKind.easy, reason: 'Sonntag');
        }
        expect(byDay[29], PlanUnitKind.easy, reason: 'Montag');
        expect(byDay[30], PlanUnitKind.intervals, reason: 'Dienstag');
        expect(out.eased.map((e) => e.leg!.trainingDay).toSet(), {
          DateTime.utc(2027, 3, 27),
        });
      }
    });

    test('„hart“: die harte Einheit am übernächsten Tag ist schon heute '
        'gelockert; nach „mittel“ nicht', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e, from: 2);
      await e.recalc(
        PlanTrigger.feedback,
        h - 2,
        manual: [_legs(h - 2, LegTrainingLevel.moderate)],
      );
      expect((await e.on(h)).isHard, isTrue);
      await e.recalc(
        PlanTrigger.feedback,
        h - 2,
        manual: [_legs(h - 2, LegTrainingLevel.hard)],
      );
      expect((await e.on(h)).kind, PlanUnitKind.easy);
    });

    test('Tag des Beintrainings selbst: harte Einheit bleibt; 3 Tage zurück: '
        'nichts', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e, from: 3);
      final hard = _sig(await e.on(h));
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        manual: [
          _legs(h, LegTrainingLevel.hard),
          _legs(h - 3, LegTrainingLevel.hard),
        ],
      );
      expect(r.wasWritten, isFalse);
      expect(_sig(await e.on(h)), hard);
    });

    test('Korrektur: auf „leicht“ geändert, Art Oberkörper oder gelöscht: '
        'die harte Einheit kommt zurück', () async {
      final corrections = <String, List<ManualTraining>>{
        'leicht': [_legs(-1, LegTrainingLevel.light)],
        'Oberkörper': [
          ManualTraining(
            day: _day(-1),
            kind: ManualTrainingKind.strengthUpper,
            duration: const Duration(minutes: 40),
            rpe: 7,
          ),
        ],
        'gelöscht': const [],
      };
      for (final c in corrections.entries) {
        final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
        final h = await _firstHard(e);
        final hard = _sig(await e.on(h));
        await e.recalc(
          PlanTrigger.feedback,
          h,
          manual: [_legs(h - 1, LegTrainingLevel.moderate)],
        );
        expect((await e.on(h)).kind, PlanUnitKind.easy, reason: c.key);
        // Derselbe Nachtrag, nun am Tag vor der Einheit korrigiert.
        final corrected = [
          for (final m in c.value)
            ManualTraining(
              day: _day(h - 1),
              kind: m.kind,
              duration: m.duration,
              rpe: m.rpe,
              legLevel: m.legLevel,
            ),
        ];
        final r = await e.recalc(
          PlanTrigger.feedback,
          h,
          reason: planReasonLegTraining,
          manual: corrected,
        );
        expect(r.wasWritten, isTrue, reason: c.key);
        expect(_sig(await e.on(h)), hard, reason: c.key);
        expect(
          recoveryEasedFromSummary((await e.plans.history()).last.summary),
          isEmpty,
          reason: c.key,
        );
      }
    });

    test('Korrektur: gelaufene Einheit bleibt, wie sie ist', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.recalc(
        PlanTrigger.feedback,
        h,
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
      );
      final eased = await e.on(h);
      expect(eased.kind, PlanUnitKind.easy);
      final run = (await e.session.runs.create(startedAt: _now(h))).id;
      await e.plans.assignRun(eased.id!, run, expectedRunId: null);
      await e.recalc(PlanTrigger.feedback, h);
      final after = await e.on(h);
      expect(after.kind, PlanUnitKind.easy);
      expect(after.runId, run);
    });

    test('Korrektur: vom Nutzer festgelegte Art bleibt (ADR-0010)', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final u = await e.on(h);
      final other = u.kind == PlanUnitKind.tempo
          ? PlanUnitKind.intervals
          : PlanUnitKind.tempo;
      final check = checkPlanReplace(
        units: await e.all(),
        unit: u,
        kind: other,
        goal: (await e.plans.currentGoal())!,
        inputs: (await e.plans.history()).last.inputs,
        today: _day(h),
      );
      await e.plans.replaceUnit(u.id!, check.unit!, today: _day(h));
      await e.recalc(
        PlanTrigger.feedback,
        h,
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
      );
      final after = await e.on(h);
      expect(after.kind, other);
      expect(after.fixed, PlanUnitFixed.kind);
    });

    test('Lockerung nach PAR-173 am selben Tag bleibt, wenn das Beintraining '
        'entfällt; Ursache Readiness', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [_value(h, 30)],
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
      );
      var eased = recoveryEasedFromSummary(
        (await e.plans.history()).last.summary,
      );
      expect(eased.single.cause, RecoveryEaseCause.readiness);
      await e.recalc(PlanTrigger.feedback, h);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      eased = recoveryEasedFromSummary((await e.plans.history()).last.summary);
      expect(eased.single.cause, RecoveryEaseCause.readiness);
    });

    test('„fix“: keine Einheit ändert sich; Wechsel auf „fix“ nimmt die '
        'Lockerung ab heute zurück, Wechsel auf „adaptiv“ lockert', () async {
      final e = await _Env.open();
      final h = await _firstHard(e);
      final hard = _sig(await e.on(h));
      final all = [for (final u in await e.all()) _sig(u)];
      final manual = [_legs(h - 1, LegTrainingLevel.hard)];
      final r = await e.recalc(PlanTrigger.feedback, h, manual: manual);
      expect(r.wasWritten, isFalse);
      expect([for (final u in await e.all()) _sig(u)], all);
      await e.setMode(PlanAdaptationMode.adaptive, h);
      await e.recalc(PlanTrigger.feedback, h, manual: manual);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      await e.setMode(PlanAdaptationMode.fixed, h);
      await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonAdaptationFixed,
        manual: manual,
      );
      expect(_sig(await e.on(h)), hard);
    });

    test('langer Lauf an einem Abstandstag bleibt in beiden Modi', () async {
      for (final mode in PlanAdaptationMode.values) {
        final e = await _Env.open(mode: mode);
        int? l;
        for (var n = 1; n < 28 && l == null; n++) {
          final u = await e.plans.unitOn(_day(n));
          if (u?.kind == PlanUnitKind.long) l = n;
        }
        expect(l, isNotNull);
        final long = _sig(await e.on(l!));
        await e.recalc(
          PlanTrigger.feedback,
          l,
          manual: [_legs(l - 1, LegTrainingLevel.hard)],
        );
        expect(_sig(await e.on(l)), long);
      }
    });

    test('Warnsignal hat Vorrang: Ruhetag statt Lockerung', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.warning.set(
        WarningSignal(reportedOn: _day(h), source: WarningSource.manual),
      );
      await e.recalc(
        PlanTrigger.feedback,
        h,
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
      );
      expect((await e.on(h)).kind, PlanUnitKind.rest);
    });

    test('alte Fassung ohne Feld `cause` liest sich als Readiness', () {
      final e = RecoveryEased.fromJson({
        ...WarningHeld(
          day: _day(0),
          kind: PlanUnitKind.intervals,
          fixed: PlanUnitFixed.none,
          pinned: false,
          minutes: 40,
          segments: const [],
        ).toJson(),
        'band': ReadinessBand.elevatedLoad.name,
        'drivers': ['hrv'],
      });
      expect(e!.cause, RecoveryEaseCause.readiness);
      expect(e.band, ReadinessBand.elevatedLoad);
      final leg = RecoveryEased.legTraining(
        unit: e.unit,
        leg: LegRestCause(trainingDay: _day(-1), level: LegTrainingLevel.hard),
      );
      final back = RecoveryEased.fromJson(leg.toJson())!;
      expect(back.cause, RecoveryEaseCause.legTraining);
      expect(back.leg, leg.leg);
      expect(back.band, isNull);
      // Unbekannte Ursache oder fehlende Stufe: unlesbar.
      expect(RecoveryEased.fromJson({...leg.toJson(), 'cause': 'x'}), isNull);
      expect(
        RecoveryEased.fromJson({...leg.toJson()}..remove('legLevel')),
        isNull,
      );
    });
  });

  group('Lockerung nach Morgenfrage Beine (PAR-244)', () {
    PlanUnit unit(int n, PlanUnitKind kind) => PlanUnit(
      day: _day(n),
      kind: kind,
      phase: PlanPhase.values.first,
      weekIndex: 0,
      minutes: 45,
      segments: const [],
    );
    PlanUnit easeUnit(PlanUnit x) => PlanUnit(
      day: x.day,
      kind: PlanUnitKind.easy,
      phase: x.phase,
      weekIndex: x.weekIndex,
      minutes: x.minutes,
      segments: const [],
    );
    List<String> sigs(Iterable<PlanUnit> us) => [for (final u in us) _sig(u)];

    test('adaptiv, ohne Uhr und ohne Morgenmessung: heute Intervalle o. ä., '
        'Angabe 5 → lockerer Lauf gleicher Dauer, Fassung mit Grund '
        '`legFeeling` und nur der Stufe als Ursache', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final before = await e.on(h);
      final others = [
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ];
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonLegFeeling,
        legs: LegFeeling.muchWorse,
      );
      expect(r.wasWritten, isTrue);
      final after = await e.on(h);
      expect(after.kind, PlanUnitKind.easy);
      expect(after.minutes, before.minutes);
      expect([
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ], others);
      final v = (await e.plans.history()).last;
      expect(v.reason, planReasonLegFeeling);
      final eased = recoveryEasedFromSummary(v.summary);
      expect(eased, hasLength(1));
      expect(eased.single.cause, RecoveryEaseCause.legFeeling);
      expect(eased.single.day, _day(h));
      expect(eased.single.unit.kind, before.kind);
      expect(eased.single.feeling, LegFeeling.muchWorse);
      expect(eased.single.band, isNull);
      expect(eased.single.leg, isNull);
      final entry = (v.summary[planRecoveryKey]! as List).single as Map;
      expect(
        entry.keys.toSet().difference(
          WarningHeld.fromJson(entry)!.toJson().keys.toSet(),
        ),
        {'cause', 'legFeeling'},
      );
      expect(entry['legFeeling'], 5);
      // Erneut mit derselben Angabe: unverändert, keine neue Fassung.
      final again = await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonLegFeeling,
        legs: LegFeeling.muchWorse,
      );
      expect(again.wasWritten, isFalse);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
    });

    for (final kind in [
      PlanUnitKind.intervals,
      PlanUnitKind.tempo,
      PlanUnitKind.progressive,
    ]) {
      test('${kind.name} heute mit Angabe 5 wird locker (adaptiv), bei „fix“ '
          'nicht; dieselbe Einheit morgen bleibt', () {
        final out = applyRecoveryEase(
          units: [unit(1, kind), unit(2, kind)],
          today: _day(1),
          mode: PlanAdaptationMode.adaptive,
          ease: easeUnit,
          legFeeling: LegFeeling.muchWorse,
        );
        expect(out.units.first.kind, PlanUnitKind.easy);
        expect(out.units.first.minutes, 45);
        expect(out.units.last.kind, kind, reason: 'morgen');
        expect(out.eased.single.cause, RecoveryEaseCause.legFeeling);
        expect(out.eased.single.day, _day(1));
        expect(out.eased.single.feeling, LegFeeling.muchWorse);
        final fixed = applyRecoveryEase(
          units: [unit(1, kind), unit(2, kind)],
          today: _day(1),
          mode: PlanAdaptationMode.fixed,
          ease: easeUnit,
          legFeeling: LegFeeling.muchWorse,
        );
        expect(fixed.units.map((u) => u.kind), [kind, kind]);
        expect(fixed.eased, isEmpty);
      });
    }

    test('Grenze der Stufen: 4, 3, 1 oder keine Angabe lockern nichts (beide '
        'Modi), 5 lockert nur bei „adaptiv“', () {
      for (final mode in PlanAdaptationMode.values) {
        for (final f in <LegFeeling?>[null, ...LegFeeling.values]) {
          final out = applyRecoveryEase(
            units: [unit(1, PlanUnitKind.intervals)],
            today: _day(1),
            mode: mode,
            ease: easeUnit,
            legFeeling: f,
          );
          final eases =
              f == LegFeeling.muchWorse && mode == PlanAdaptationMode.adaptive;
          expect(
            out.units.single.kind,
            eases ? PlanUnitKind.easy : PlanUnitKind.intervals,
            reason: '${mode.name}, ${f?.level}',
          );
          expect(out.eased, hasLength(eases ? 1 : 0));
        }
      }
      expect(legFeelingEases(LegFeeling.worse), isFalse);
      expect(legFeelingEases(LegFeeling.muchWorse), isTrue);
      expect(legFeelingEases(null), isFalse);
    });

    test('im Plan: harte Einheit morgen bleibt bei Angabe 5 heute', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e, from: 2);
      final hard = _sig(await e.on(h));
      await e.recalc(PlanTrigger.feedback, h - 1, legs: LegFeeling.muchWorse);
      expect(_sig(await e.on(h)), hard);
      // Am Folgetag gilt die Angabe von gestern nicht mehr: der Aufrufer
      // übergibt die Angabe des neuen Tags (hier keine).
      await e.recalc(PlanTrigger.feedback, h);
      expect(_sig(await e.on(h)), hard);
    });

    test('Angabe 4, 3 oder keine: keine Planänderung in beiden Modi', () async {
      for (final mode in PlanAdaptationMode.values) {
        for (final f in <LegFeeling?>[
          LegFeeling.worse,
          LegFeeling.usual,
          null,
        ]) {
          final e = await _Env.open(mode: mode);
          final h = await _firstHard(e);
          final all = sigs(await e.all());
          final r = await e.recalc(PlanTrigger.feedback, h, legs: f);
          expect(r.wasWritten, isFalse, reason: '${mode.name}, ${f?.level}');
          expect(sigs(await e.all()), all);
        }
      }
    });

    test('Korrektur 5 → 3 und 5 → gelöscht am selben Tag: die harte Einheit '
        'kommt zurück', () async {
      for (final corrected in <LegFeeling?>[LegFeeling.usual, null]) {
        final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
        final h = await _firstHard(e);
        final hard = _sig(await e.on(h));
        await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.muchWorse);
        expect((await e.on(h)).kind, PlanUnitKind.easy);
        final r = await e.recalc(
          PlanTrigger.feedback,
          h,
          reason: planReasonLegFeeling,
          legs: corrected,
        );
        expect(r.wasWritten, isTrue, reason: '${corrected?.level}');
        expect(_sig(await e.on(h)), hard, reason: '${corrected?.level}');
        expect(
          recoveryEasedFromSummary((await e.plans.history()).last.summary),
          isEmpty,
        );
      }
    });

    test('Korrektur: gelaufene Einheit bleibt, wie sie ist', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.muchWorse);
      final eased = await e.on(h);
      expect(eased.kind, PlanUnitKind.easy);
      final run = (await e.session.runs.create(startedAt: _now(h))).id;
      await e.plans.assignRun(eased.id!, run, expectedRunId: null);
      await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.usual);
      final after = await e.on(h);
      expect(after.kind, PlanUnitKind.easy);
      expect(after.runId, run);
    });

    test('vom Nutzer festgelegte harte Einheit bleibt (ADR-0010)', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final u = await e.on(h);
      final other = u.kind == PlanUnitKind.tempo
          ? PlanUnitKind.intervals
          : PlanUnitKind.tempo;
      final check = checkPlanReplace(
        units: await e.all(),
        unit: u,
        kind: other,
        goal: (await e.plans.currentGoal())!,
        inputs: (await e.plans.history()).last.inputs,
        today: _day(h),
      );
      await e.plans.replaceUnit(u.id!, check.unit!, today: _day(h));
      await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.muchWorse);
      final after = await e.on(h);
      expect(after.kind, other);
      expect(after.fixed, PlanUnitFixed.kind);
    });

    test('Lockerung nach PAR-173 am selben Tag bleibt bei jeder Korrektur; '
        'Ursache Readiness', () async {
      for (final corrected in <LegFeeling?>[
        LegFeeling.usual,
        LegFeeling.worse,
        null,
      ]) {
        final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
        final h = await _firstHard(e);
        await e.recalc(
          PlanTrigger.feedback,
          h,
          readiness: [_value(h, 30)],
          legs: LegFeeling.muchWorse,
        );
        var eased = recoveryEasedFromSummary(
          (await e.plans.history()).last.summary,
        );
        expect(eased.single.cause, RecoveryEaseCause.readiness);
        await e.recalc(PlanTrigger.feedback, h, legs: corrected);
        expect((await e.on(h)).kind, PlanUnitKind.easy);
        eased = recoveryEasedFromSummary(
          (await e.plans.history()).last.summary,
        );
        expect(eased.single.cause, RecoveryEaseCause.readiness);
      }
    });

    test('„fix“: keine Einheit ändert sich; Wechsel auf „adaptiv“ lockert, '
        'zurück auf „fix“ nimmt die Lockerung zurück', () async {
      final e = await _Env.open();
      final h = await _firstHard(e);
      final hard = _sig(await e.on(h));
      final all = sigs(await e.all());
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        legs: LegFeeling.muchWorse,
      );
      expect(r.wasWritten, isFalse);
      expect(sigs(await e.all()), all);
      await e.setMode(PlanAdaptationMode.adaptive, h);
      await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.muchWorse);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      await e.setMode(PlanAdaptationMode.fixed, h);
      await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonAdaptationFixed,
        legs: LegFeeling.muchWorse,
      );
      expect(_sig(await e.on(h)), hard);
    });

    test(
      'langer Lauf heute bleibt bei Angabe 4 und 5 in beiden Modi',
      () async {
        for (final mode in PlanAdaptationMode.values) {
          for (final f in [LegFeeling.worse, LegFeeling.muchWorse]) {
            final e = await _Env.open(mode: mode);
            int? l;
            for (var n = 1; n < 28 && l == null; n++) {
              final u = await e.plans.unitOn(_day(n));
              if (u?.kind == PlanUnitKind.long) l = n;
            }
            expect(l, isNotNull);
            final long = _sig(await e.on(l!));
            await e.recalc(PlanTrigger.feedback, l, legs: f);
            expect(_sig(await e.on(l)), long, reason: '${mode.name}, $f');
          }
        }
      },
    );

    test('Abstandstag nach Beintraining und Angabe 5 am selben Tag: eine '
        'Lockerung, Ursache `legTraining`', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.recalc(
        PlanTrigger.feedback,
        h,
        manual: [_legs(h - 1, LegTrainingLevel.hard)],
        legs: LegFeeling.muchWorse,
      );
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      final eased = recoveryEasedFromSummary(
        (await e.plans.history()).last.summary,
      );
      expect(eased.where((x) => x.day == _day(h)), hasLength(1));
      expect(
        eased.singleWhere((x) => x.day == _day(h)).cause,
        RecoveryEaseCause.legTraining,
      );
    });

    test('Warnsignal hat Vorrang: Ruhetag statt Lockerung', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.warning.set(
        WarningSignal(reportedOn: _day(h), source: WarningSource.manual),
      );
      await e.recalc(PlanTrigger.feedback, h, legs: LegFeeling.muchWorse);
      expect((await e.on(h)).kind, PlanUnitKind.rest);
    });

    test('JSON: Rundlauf mit Stufe; ungültige oder fehlende Stufe: '
        'unlesbar', () {
      final x = RecoveryEased.legFeeling(
        unit: _held(1),
        feeling: LegFeeling.muchWorse,
      );
      final back = RecoveryEased.fromJson(x.toJson())!;
      expect(back.cause, RecoveryEaseCause.legFeeling);
      expect(back.feeling, LegFeeling.muchWorse);
      expect(back.band, isNull);
      expect(back.leg, isNull);
      expect(RecoveryEased.fromJson({...x.toJson(), 'legFeeling': 6}), isNull);
      expect(
        RecoveryEased.fromJson({...x.toJson(), 'legFeeling': '5'}),
        isNull,
      );
      expect(RecoveryEased.fromJson(x.toJson()..remove('legFeeling')), isNull);
    });
  });

  group('selfReportEaseChange (Prüfung nach Nachtrag oder Morgenfrage)', () {
    final units = [
      PlanUnit(
        day: _day(1),
        kind: PlanUnitKind.easy,
        phase: PlanPhase.values.first,
        weekIndex: 0,
        minutes: 45,
        segments: const [],
      ),
    ];
    RecoveryEased feelingEase() => RecoveryEased.legFeeling(
      unit: WarningHeld(
        day: _day(1),
        kind: PlanUnitKind.intervals,
        fixed: PlanUnitFixed.none,
        pinned: false,
        minutes: 45,
      ),
      feeling: LegFeeling.muchWorse,
    );

    test('unveränderte Angabe 5: keine Änderung', () {
      expect(
        selfReportEaseChange(
          units: units,
          eased: [feelingEase()],
          legRest: const {},
          legFeeling: LegFeeling.muchWorse,
          today: _day(1),
        ),
        isNull,
      );
    });

    test('Angabe auf 4 geändert oder gelöscht: Ursache `legFeeling`', () {
      for (final f in [LegFeeling.worse, null]) {
        expect(
          selfReportEaseChange(
            units: units,
            eased: [feelingEase()],
            legRest: const {},
            legFeeling: f,
            today: _day(1),
          ),
          RecoveryEaseCause.legFeeling,
        );
      }
    });

    test('neue Angabe 5 bei harter Einheit: Ursache `legFeeling`', () {
      expect(
        selfReportEaseChange(
          units: [
            PlanUnit(
              day: _day(1),
              kind: PlanUnitKind.intervals,
              phase: PlanPhase.values.first,
              weekIndex: 0,
              minutes: 45,
              segments: const [],
            ),
          ],
          eased: const [],
          legRest: const {},
          legFeeling: LegFeeling.muchWorse,
          today: _day(1),
        ),
        RecoveryEaseCause.legFeeling,
      );
    });

    test('Angabe 5, harte Einheit nur morgen: keine Änderung (nur heute)', () {
      expect(
        selfReportEaseChange(
          units: [
            ...units,
            PlanUnit(
              day: _day(2),
              kind: PlanUnitKind.intervals,
              phase: PlanPhase.values.first,
              weekIndex: 0,
              minutes: 45,
              segments: const [],
            ),
          ],
          eased: [feelingEase()],
          legRest: const {},
          legFeeling: LegFeeling.muchWorse,
          today: _day(1),
        ),
        isNull,
      );
    });

    test('Beintraining kommt am selben Tag dazu: Ursache wechselt, '
        '`legTraining`', () {
      expect(
        selfReportEaseChange(
          units: units,
          eased: [feelingEase()],
          legRest: legRestDays([_legs(0, LegTrainingLevel.hard)]),
          legFeeling: LegFeeling.muchWorse,
          today: _day(1),
        ),
        RecoveryEaseCause.legTraining,
      );
    });
  });

  group('Schalter (FR-0216)', () {
    test('Vorgabe ist „fix“; nur `adaptive` ergibt „adaptiv“', () async {
      final e = await _Env.open();
      await e.settings.set('other', 'x', at: _now(0));
      final store = SettingsPlanAdaptationStore(
        (await FakeStorage().open(
          Uint8List.fromList(List.generate(32, (i) => i)),
        )).settings,
      );
      expect(await store.read(), PlanAdaptationMode.fixed);
      expect(PlanAdaptationMode.fromStorage(null), PlanAdaptationMode.fixed);
      expect(PlanAdaptationMode.fromStorage(''), PlanAdaptationMode.fixed);
      expect(
        PlanAdaptationMode.fromStorage('Adaptive'),
        PlanAdaptationMode.fixed,
      );
      expect(
        PlanAdaptationMode.fromStorage('adaptive'),
        PlanAdaptationMode.adaptive,
      );
    });

    test('gespeichert in `settings` unter plan.adaptation und im Archiv '
        '(kein technischer Merker)', () async {
      final e = await _Env.open();
      final store = SettingsPlanAdaptationStore(e.settings);
      await store.set(PlanAdaptationMode.adaptive, at: _now(0));
      expect(await e.settings.get(planAdaptationKey), 'adaptive');
      expect(await store.read(), PlanAdaptationMode.adaptive);
      await store.set(PlanAdaptationMode.fixed, at: _now(1));
      expect(await e.settings.get('plan.adaptation'), 'fixed');
      expect(archiveExcludedSettingKeys, isNot(contains(planAdaptationKey)));
    });
    test(
      '„Alles löschen“ entfernt den Schalter: danach wieder „fix“',
      () async {
        final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
        expect(await e.settings.get(planAdaptationKey), 'adaptive');
        await e.session.deleteAll();
        expect(await e.settings.get(planAdaptationKey), isNull);
        expect(
          await SettingsPlanAdaptationStore(e.settings).read(),
          PlanAdaptationMode.fixed,
        );
      },
    );
  });

  group('Lockerung nach PAR-173', () {
    test('adaptiv, Wert 49 am Tag der harten Einheit: sie wird locker, '
        'gleiche Dauer, Termin bleibt; Begründung im summary', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final before = await e.on(h);
      final others = [
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ];
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [_value(h, 49)],
        reason: planReasonReadiness,
      );
      expect(r.wasWritten, isTrue);
      final after = await e.on(h);
      expect(after.kind, PlanUnitKind.easy);
      expect(after.minutes, before.minutes);
      expect(after.pinned, before.pinned);
      expect(after.fixed, PlanUnitFixed.none);
      expect(after.segments, isNotEmpty);
      expect(
        after.segments.every(
          (s) =>
              s.kind != PlanSegmentKind.interval &&
              s.kind != PlanSegmentKind.tempo &&
              s.kind != PlanSegmentKind.endBlock,
        ),
        isTrue,
      );
      // Nur die Einheit dieses Tags ändert sich.
      expect([
        for (final u in await e.all())
          if (planDay(u.day) != _day(h)) _sig(u),
      ], others);
      final v = (await e.plans.history()).last;
      expect(v.trigger, PlanTrigger.feedback);
      expect(v.reason, planReasonReadiness);
      final eased = recoveryEasedFromSummary(v.summary);
      expect(eased, hasLength(1));
      expect(eased.single.day, _day(h));
      expect(eased.single.unit.kind, before.kind);
      expect(eased.single.band, ReadinessBand.elevatedLoad);
      expect(eased.single.drivers, [
        ReadinessFactorId.hrv,
        ReadinessFactorId.sleep,
      ]);
      // Gesundheitsdaten nur als Band und Faktor, kein Messwert.
      expect(v.summary.toString(), isNot(contains('49')));
    });

    test('Bandgrenze: 50 (normal belastbar) ändert nichts', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [_value(h, 50)],
      );
      expect(r.wasWritten, isFalse);
      expect((await e.on(h)).isHard, isTrue);
    });

    for (final v in [0, 24, 25]) {
      test(
        'Band „Erholung empfohlen“/„Erhöhte Belastung“ ($v) lockert',
        () async {
          final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
          final h = await _firstHard(e);
          await e.recalc(PlanTrigger.feedback, h, readiness: [_value(h, v)]);
          expect((await e.on(h)).kind, PlanUnitKind.easy);
        },
      );
    }

    test('ein hoher Wert erhöht nichts', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final before = (await e.all()).map(_sig).toList();
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [for (var n = h; n < h + 14; n++) _value(n, 100)],
      );
      expect(r.wasWritten, isFalse);
      expect((await e.all()).map(_sig).toList(), before);
    });

    test('nur der Wert des Tags der Einheit zählt: ein niedriger Wert am '
        'Vortag wird nicht übertragen', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e, from: 2);
      final r = await e.recalc(
        PlanTrigger.feedback,
        h - 1,
        readiness: [_value(h - 1, 10), _value(h + 1, 10)],
      );
      expect(r.wasWritten, isFalse);
      expect((await e.on(h)).isHard, isTrue);
    });

    test('eingeschränkte Einschätzung ohne Zahl wirkt nicht', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [PlanReadinessDay(day: _day(h), band: null)],
      );
      expect(r.wasWritten, isFalse);
      expect((await e.on(h)).isHard, isTrue);
    });

    test('„fix“: ein niedriger Wert ändert nichts', () async {
      final e = await _Env.open();
      final h = await _firstHard(e);
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [_value(h, 5)],
      );
      expect(r.wasWritten, isFalse);
      expect((await e.on(h)).isHard, isTrue);
    });

    test('Warnsignal hat Vorrang: Ruhetag, nicht locker; nach dem Aufheben '
        'am selben Tag gilt die Lockerung', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.warning.set(
        WarningSignal(reportedOn: _day(h), source: WarningSource.manual),
      );
      await e.recalc(PlanTrigger.feedback, h, readiness: [_value(h, 30)]);
      expect((await e.on(h)).kind, PlanUnitKind.rest);
      await e.warning.lift();
      await e.recalc(PlanTrigger.feedback, h);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
    });

    test('vom Nutzer festgelegte Art bleibt (ADR-0010)', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final u = await e.on(h);
      final other = u.kind == PlanUnitKind.tempo
          ? PlanUnitKind.intervals
          : PlanUnitKind.tempo;
      final goal = (await e.plans.currentGoal())!;
      final check = checkPlanReplace(
        units: await e.all(),
        unit: u,
        kind: other,
        goal: goal,
        inputs: (await e.plans.history()).last.inputs,
        today: _day(h),
      );
      await e.plans.replaceUnit(u.id!, check.unit!, today: _day(h));
      await e.recalc(PlanTrigger.feedback, h, readiness: [_value(h, 10)]);
      final after = await e.on(h);
      expect(after.kind, other);
      expect(after.fixed, PlanUnitFixed.kind);
    });

    test('die Lockerung bleibt für den Tag, auch bei besserem Wert und ohne '
        'Wert; am Folgetag wird die harte Einheit nicht übertragen', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      await e.recalc(PlanTrigger.feedback, h, readiness: [_value(h, 30)]);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      // Späterer, besserer Wert am selben Tag.
      final r1 = await e.recalc(
        PlanTrigger.feedback,
        h,
        readiness: [_value(h, 90)],
      );
      expect(r1.wasWritten, isFalse);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      // Neuberechnung aus anderem Grund am selben Tag.
      await e.recalc(PlanTrigger.manual, h);
      expect((await e.on(h)).kind, PlanUnitKind.easy);
      // Folgetage der Woche: keine harte Einheit mehr.
      final monday = _day(h).subtract(Duration(days: _day(h).weekday - 1));
      final end = monday.add(const Duration(days: 7));
      for (var n = h + 1; _day(n).isBefore(end); n++) {
        await e.recalc(PlanTrigger.weekly, n);
        await e.recalc(PlanTrigger.manual, n);
      }
      final week = await e.plans.unitsBetween(monday, end);
      expect(week.where((u) => u.isHard), isEmpty);
    });

    test('Wechsel auf „fix“ am selben Tag: die harte Einheit kehrt zurück; '
        'Vortage bleiben (nicht rückwirkend)', () async {
      final e = await _Env.open(mode: PlanAdaptationMode.adaptive);
      final h = await _firstHard(e);
      final hard = await e.on(h);
      await e.recalc(PlanTrigger.feedback, h, readiness: [_value(h, 30)]);
      final past = [
        for (final u in await e.all())
          if (u.day.isBefore(_day(h))) _sig(u),
      ];
      await e.setMode(PlanAdaptationMode.fixed, h);
      final r = await e.recalc(
        PlanTrigger.feedback,
        h,
        reason: planReasonAdaptationFixed,
      );
      expect(r.wasWritten, isTrue);
      expect(_sig(await e.on(h)), _sig(hard));
      expect([
        for (final u in await e.all())
          if (u.day.isBefore(_day(h))) _sig(u),
      ], past);
      expect(
        recoveryEasedFromSummary((await e.plans.history()).last.summary),
        isEmpty,
      );
    });
  });

  group('generatePlan(easedHardDays:)', () {
    TrainingGoal goal(Set<int> runDays) => TrainingGoal(
      type: GoalType.distance,
      distance: GoalDistance.tenKilometers,
      targetDate: DateTime(2027, 6, 1),
      runDays: runDays,
      maxSessionSeconds: 7200,
      weeklyCapSeconds: 300 * 60.0,
      createdAt: DateTime.utc(2026, 11, 1),
      hardSessionEnabled: true,
      canRun30: ContinuousRun30.yes,
    );

    (GeneratedPlan, DateTime) afterEase({required bool counted}) {
      final g0 = goal(const {1, 2, 4, 6});
      final inputs = PlanInputs.forNewGoal(
        g0,
        _day(0),
      ).copyWith(startWeeklyMinutes: 240);
      final p0 = generatePlan(g0, inputs, const [], _day(0));
      // Erste harte Einheit am Dienstag.
      final hard = p0.units.firstWhere((u) => u.isHard && u.day.weekday == 2);
      final eased = PlanUnit(
        day: hard.day,
        kind: PlanUnitKind.easy,
        phase: hard.phase,
        weekIndex: hard.weekIndex,
        minutes: hard.minutes,
        segments: const [],
      );
      final frozen = [
        for (final u in p0.units)
          if (u.day.isBefore(hard.day)) u,
        eased,
      ];
      final next = hard.day.add(const Duration(days: 1));
      // Zieländerung am Folgetag: Lauftage Do, Sa, So, so dass die harte
      // Einheit der Woche auf einen späteren Tag fiele.
      final g1 = goal(const {4, 6, 7});
      final p1 = generatePlan(
        g1,
        inputs.copyWith(today: next),
        frozen,
        next,
        easedHardDays: counted ? {planDay(hard.day)} : const {},
      );
      return (p1, hard.day);
    }

    List<PlanUnit> weekOf(GeneratedPlan p, DateTime day) {
      final monday = day.subtract(Duration(days: day.weekday - 1));
      final end = monday.add(const Duration(days: 7));
      return [
        for (final u in p.allUnits)
          if (!u.day.isBefore(monday) && u.day.isBefore(end)) u,
      ];
    }

    test('gelockerte harte Einheit zählt eingefroren als harte Einheit der '
        'Woche: keine neue harte Einheit später in der Woche', () {
      final (eased, day) = afterEase(counted: true);
      final week = weekOf(eased, day);
      expect(week.any((u) => u.day.isAfter(day)), isTrue);
      expect(week.where((u) => u.isHard), isEmpty);
      // Gegenprobe: ohne die Zählung entstünde eine neue harte Einheit.
      final (plain, _) = afterEase(counted: false);
      expect(weekOf(plain, day).where((u) => u.isHard), isNotEmpty);
    });
  });

  group('Eigenschaften über Readiness-Reihen', () {
    // Simulation über 8 Wochen: täglich eine Neuberechnung mit dem Wert des
    // Tags (zufällig, darunter Tage ohne Zahl), dazu ein Warnsignal und eine
    // Anpassung aus Phase 2 (keine harte Einheit bis …).
    Future<void> simulate(
      _Env e,
      Random rnd, {
      required bool withReadiness,
      required List<int?> values,
    }) async {
      for (var n = 1; n <= 56; n++) {
        if (n == 20) {
          await e.warning.set(
            WarningSignal(reportedOn: _day(n), source: WarningSource.manual),
          );
        }
        if (n == 24) await e.warning.lift();
        final v = values[n];
        final readiness = withReadiness
            ? [
                v == null
                    ? PlanReadinessDay(day: _day(n), band: null)
                    : _value(n, v),
              ]
            : const <PlanReadinessDay>[];
        PlanInputs? inputs;
        if (n == 35) {
          inputs = (await e.plans.history()).last.inputs.copyWith(
            today: _day(n),
            noHardUntil: _day(n + 6),
          );
        }
        await e.recalc(
          n % 7 == 0 ? PlanTrigger.weekly : PlanTrigger.feedback,
          n,
          readiness: readiness,
          inputs: inputs,
        );
      }
    }

    List<int?> series(Random rnd) => [
      for (var n = 0; n <= 56; n++)
        rnd.nextInt(5) == 0 ? null : rnd.nextInt(101),
    ];

    for (final seed in [1, 2, 3, 4, 5]) {
      test('„fix“: Plan gleich dem Plan ohne Gesundheitsdaten (Reihe $seed); '
          'Warnsignal und Phase-2-Anpassung wirken', () async {
        final values = series(Random(seed));
        final a = await _Env.open();
        final b = await _Env.open();
        await simulate(a, Random(seed), withReadiness: true, values: values);
        await simulate(b, Random(seed), withReadiness: false, values: values);
        expect(
          (await a.all()).map(_sig).toList(),
          (await b.all()).map(_sig).toList(),
        );
        // Warnsignal (Tag 20–23): nur Ruhetage.
        for (var n = 20; n < 24; n++) {
          final u = await a.plans.unitOn(_day(n));
          if (u != null) expect(u.kind, PlanUnitKind.rest);
        }
        // Phase 2: keine harte Einheit bis Tag 41.
        for (var n = 35; n <= 41; n++) {
          final u = await a.plans.unitOn(_day(n));
          if (u != null) expect(u.isHard, isFalse);
        }
      });

      test('„adaptiv“: keine Einheit steigt, nur Einheiten am Tag mit '
          'niedrigem Wert ändern sich (Reihe $seed)', () async {
        final values = series(Random(seed));
        final a = await _Env.open(mode: PlanAdaptationMode.adaptive);
        final b = await _Env.open(mode: PlanAdaptationMode.adaptive);
        await simulate(a, Random(seed), withReadiness: true, values: values);
        await simulate(b, Random(seed), withReadiness: false, values: values);
        final ua = {for (final u in await a.all()) planDay(u.day): u};
        final ub = {for (final u in await b.all()) planDay(u.day): u};
        expect(ua.keys.toSet(), ub.keys.toSet());
        var changed = 0;
        for (final d in ub.keys) {
          final x = ua[d]!, y = ub[d]!;
          if (_sig(x) == _sig(y)) continue;
          changed++;
          final n = d.difference(_d0).inDays;
          expect(_rank(x), lessThan(_rank(y)), reason: 'Tag $n');
          expect(x.kind, PlanUnitKind.easy, reason: 'Tag $n');
          expect(x.minutes, y.minutes, reason: 'Tag $n');
          final v = n >= 0 && n < values.length ? values[n] : null;
          expect(v, isNotNull, reason: 'Tag $n ohne Zahl');
          expect(v!, lessThan(50), reason: 'Tag $n');
        }
        expect(changed, greaterThan(0), reason: 'die Reihe prüft nichts');
      });
    }
  });

  group('Empfehlung bei „fix“ (recoveryRecommendsEasy)', () {
    PlanUnit unit({
      int n = 0,
      PlanUnitKind kind = PlanUnitKind.intervals,
      int? runId,
      PlanUnitFixed fixed = PlanUnitFixed.none,
    }) => PlanUnit(
      day: _day(n),
      kind: kind,
      phase: PlanPhase.build,
      weekIndex: 1,
      minutes: 40,
      segments: const [],
      runId: runId,
      fixed: fixed,
    );

    bool rec({
      PlanAdaptationMode mode = PlanAdaptationMode.fixed,
      PlanReadinessDay? readiness,
      PlanUnit? u,
      bool noReadiness = false,
      bool noUnit = false,
    }) => recoveryRecommendsEasy(
      mode: mode,
      readiness: noReadiness ? null : readiness ?? _value(0, 30),
      unit: noUnit ? null : u ?? unit(),
      today: _now(0),
    );

    test('„fix“, niedriger Wert heute, harte Einheit heute: Empfehlung', () {
      expect(rec(), isTrue);
      expect(rec(readiness: _value(0, 10)), isTrue);
      expect(rec(u: unit(kind: PlanUnitKind.tempo)), isTrue);
    });

    test('keine Empfehlung bei „adaptiv“ (dort lockert der Plan)', () {
      expect(rec(mode: PlanAdaptationMode.adaptive), isFalse);
    });

    test('keine Empfehlung ohne Wert, ohne Zahl oder mit hohem Wert', () {
      expect(rec(noReadiness: true), isFalse);
      expect(
        rec(readiness: PlanReadinessDay(day: _day(0), band: null)),
        isFalse,
      );
      expect(rec(readiness: _value(0, 60)), isFalse);
      expect(rec(readiness: _value(0, 95)), isFalse);
    });

    test('keine Empfehlung für Wert oder Einheit eines anderen Tags', () {
      expect(rec(readiness: _value(-1, 30)), isFalse);
      expect(rec(u: unit(n: 1)), isFalse);
      expect(rec(readiness: _value(1, 30), u: unit(n: 1)), isFalse);
    });

    test('keine Empfehlung ohne Einheit, für lockere, gelaufene oder vom '
        'Nutzer festgelegte Einheit', () {
      expect(rec(noUnit: true), isFalse);
      expect(rec(u: unit(kind: PlanUnitKind.easy)), isFalse);
      expect(rec(u: unit(kind: PlanUnitKind.rest)), isFalse);
      expect(rec(u: unit(runId: 7)), isFalse);
      expect(rec(u: unit(fixed: PlanUnitFixed.kind)), isFalse);
      expect(rec(u: unit(fixed: PlanUnitFixed.easyForHard)), isFalse);
    });
  });
}
