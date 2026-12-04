import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/plan/plan_controller.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';

import 'helpers/local_clock.dart';

/// Wochenprüfung mit Beintraining (PAR-242, PAR-201): Der Leser gibt je
/// lockerem Lauf an, ob sein Tag ([dayOfRun]) ein Abstandstag nach
/// Beintraining ist (PAR-239); die Abstandstage kommen bei jeder Prüfung neu
/// aus den Nachträgen. Speicher in-memory, synthetische Daten (SEC-0001 bis
/// SEC-0010).
final Uint8List _key = Uint8List.fromList(List.generate(32, (i) => i + 7));

/// Bewertete Woche: Montag 9.11. bis Sonntag 15.11.2026.
final _m0 = DateTime.utc(2026, 11, 9);
DateTime _day(int n) => _m0.add(Duration(days: n));

class _World {
  _World(this.fs, this.session, this.clock)
    : reader = PlanDataReader(session: session, clock: clock);

  final FakeStorage fs;
  final StorageSession session;
  final LocalFakeClock clock;
  final PlanDataReader reader;
  final runs = <int, StoredRun>{};
  var _unitId = 100;

  static Future<_World> open({Duration offset = Duration.zero}) async {
    final fs = FakeStorage();
    final session = await fs.open(_key);
    final clock = LocalFakeClock(DateTime.utc(2026, 11, 16, 12))
      ..utcOffset = offset;
    fs.data.planVersions[1] = PlanVersionRecord(
      id: 1,
      goalId: 1,
      createdAt: DateTime.utc(2026, 11, 1),
      validFrom: DateTime.utc(2026, 11, 1),
      trigger: PlanTrigger.create,
      reason: 'start',
      version: const PlanVersion(),
      inputsJson: '{}',
      summaryJson: '{}',
    );
    return _World(fs, session, clock);
  }

  /// Lauf von Ortszeit [from] bis [to] (als UTC-Felder) bei Versatz
  /// [offset], einer lockeren Einheit am Kalendertag [unitDay] zugeordnet.
  Future<int> easyRun(
    DateTime unitDay,
    DateTime from,
    DateTime to, {
    int? rpe,
    int? wellbeing,
    Duration offset = Duration.zero,
  }) async {
    final r = await session.runs.create(
      startedAt: from.subtract(offset),
      mode: RunMode.gps,
    );
    await session.runs.setState(
      r.id,
      RunState.finished,
      endedAt: to.subtract(offset),
      endedUtcOffset: offset,
    );
    if (rpe != null || wellbeing != null) {
      await session.subjective.save(
        r.id,
        RunSubjective(rpe: rpe, wellbeing: wellbeing),
      );
    }
    final id = _unitId++;
    fs.data.planUnits[id] = PlanUnit(
      id: id,
      day: unitDay,
      kind: PlanUnitKind.easy,
      phase: PlanPhase.build,
      weekIndex: 0,
      minutes: 40,
      runId: r.id,
      segments: const [],
    );
    fs.data.planUnitPlan[id] = 1;
    runs[r.id] = (await session.runs.get(r.id))!;
    return r.id;
  }

  /// Lockerer Lauf am Tag [n] der bewerteten Woche, 9:00 bis 9:40 Ortszeit.
  Future<int> easyAt(
    int n, {
    int? rpe,
    int? wellbeing,
    Duration offset = Duration.zero,
  }) => easyRun(
    _day(n),
    _day(n).add(const Duration(hours: 9)),
    _day(n).add(const Duration(hours: 9, minutes: 40)),
    rpe: rpe,
    wellbeing: wellbeing,
    offset: offset,
  );

  Future<int> legs(
    int n,
    LegTrainingLevel? level, {
    ManualTrainingKind kind = ManualTrainingKind.strengthLegs,
  }) async => (await session.manualTrainings.add(
    ManualTraining(
      day: _day(n),
      kind: kind,
      duration: const Duration(minutes: 45),
      rpe: 7,
      legLevel: level,
    ),
  )).id;

  Future<WeekEvidence> evidence(DateTime today) => reader.weekEvidence(today);
}

/// RPE 6 am Dienstag, RPE 7 am Donnerstag, RPE 4 am Samstag.
Future<void> _week(_World w, {Duration offset = Duration.zero}) async {
  await w.easyAt(1, rpe: 6, offset: offset);
  await w.easyAt(3, rpe: 7, offset: offset);
  await w.easyAt(5, rpe: 4, offset: offset);
}

void main() {
  group('Leser: Abstandstag je lockerem Lauf (PAR-242)', () {
    test('ohne Beintraining: kein Lauf an einem Abstandstag, Kürzung wie '
        'heute', () async {
      final w = await _World.open();
      await _week(w);
      final ev = await w.evidence(_day(7));
      expect(ev.recentEasyRuns, const [
        EasyRunEffort(6),
        EasyRunEffort(7),
        EasyRunEffort(4),
      ]);
    });

    test('„mittel“ am Mittwoch: der Lauf am Donnerstag liegt am Abstandstag; '
        'die RPE bleibt unterscheidbar von „keine Angabe“', () async {
      final w = await _World.open();
      await _week(w);
      await w.legs(2, LegTrainingLevel.moderate);
      final ev = await w.evidence(_day(7));
      expect(ev.recentEasyRuns, const [
        EasyRunEffort(6),
        EasyRunEffort(7, legRest: true),
        EasyRunEffort(4),
      ]);
      expect(ev.recentEasyRuns[1].rpe, 7);
    });

    test('„hart“ am Dienstag: Donnerstag ist zweiter Abstandstag; „hart“ am '
        'Montag: Donnerstag ist dritter Tag und zählt', () async {
      final w = await _World.open();
      await _week(w);
      final id = await w.legs(1, LegTrainingLevel.hard);
      expect(
        [for (final r in (await w.evidence(_day(7))).recentEasyRuns) r.legRest],
        [false, true, false],
      );
      await w.session.manualTrainings.update(
        id,
        ManualTraining(
          day: _day(0),
          kind: ManualTrainingKind.strengthLegs,
          duration: const Duration(minutes: 45),
          rpe: 7,
          legLevel: LegTrainingLevel.hard,
        ),
      );
      // Abstandstage Dienstag und Mittwoch: der Dienstagslauf liegt darauf.
      expect(
        [for (final r in (await w.evidence(_day(7))).recentEasyRuns) r.legRest],
        [true, false, false],
      );
    });

    test('„leicht“ und „Kraft Oberkörper/Rumpf“ am Mittwoch: kein '
        'Abstandstag', () async {
      final w = await _World.open();
      await _week(w);
      await w.legs(2, LegTrainingLevel.light);
      await w.legs(2, null, kind: ManualTrainingKind.strengthUpper);
      final ev = await w.evidence(_day(7));
      expect(ev.recentEasyRuns.any((r) => r.legRest), isFalse);
    });

    for (final offset in const [Duration(hours: -8), Duration(hours: 14)]) {
      test('Versatz ${offset.inHours} h: Lauf 23:30 bis 00:20 vom letzten '
          'Abstandstag in den Folgetag nimmt den Tag aus dayOfRun', () async {
        final w = await _World.open(offset: offset);
        await w.easyAt(1, rpe: 6, offset: offset);
        // „hart“ am Dienstag: Abstandstage Mittwoch und Donnerstag.
        await w.legs(1, LegTrainingLevel.hard);
        final id = await w.easyRun(
          _day(3),
          _day(3).add(const Duration(hours: 23, minutes: 30)),
          _day(4).add(const Duration(minutes: 20)),
          rpe: 7,
          offset: offset,
        );
        final runDay = DateTime.parse('${dayOfRun(w.runs[id]!)}T00:00:00Z');
        final rest = legRestDays([
          for (final m in await w.session.manualTrainings.list()) m.training,
        ]);
        final ev = await w.evidence(_day(7));
        expect(ev.recentEasyRuns, [
          const EasyRunEffort(6),
          EasyRunEffort(7, legRest: rest.containsKey(runDay)),
        ]);
      });
    }

    test('Wochenwechsel: „hart“ am Sonntag, Montag RPE 8; die Prüfung der '
        'Woche bis Sonntag ist unverändert, in der nächsten zählt der '
        'Montagslauf nicht als zu schwer', () async {
      final w = await _World.open();
      await _week(w);
      final before = await w.evidence(_day(7));
      await w.legs(6, LegTrainingLevel.hard);
      await w.easyAt(7, rpe: 8);
      final same = await w.evidence(_day(7));
      expect(same.recentEasyRuns, before.recentEasyRuns);
      expect(same.doneMinutes, before.doneMinutes);
      final next = await w.evidence(_day(14));
      expect(next.recentEasyRuns.last, const EasyRunEffort(8, legRest: true));
      expect(
        // Letzte 3: RPE 7, 4 und 8 am Abstandstag; nur RPE 7 zählt.
        next.recentEasyRuns
            .skip(next.recentEasyRuns.length - 3)
            .where((r) => r.countsAsHard(w.reader.parameters)),
        hasLength(1),
      );
    });

    test('gemeldete Ermüdung: Befinden 2 beim Lauf am Abstandstag (2 Tage '
        'alt) zählt weiter (PAR-188)', () async {
      final w = await _World.open();
      await w.easyAt(1, rpe: 4);
      await w.legs(4, LegTrainingLevel.hard);
      await w.easyAt(5, rpe: 8, wellbeing: 2);
      final ev = await w.evidence(_day(7));
      expect(ev.recentEasyRuns.last, const EasyRunEffort(8, legRest: true));
      expect(ev.fatigueReported, isTrue);
    });

    test('Nachtrag geändert: auf „leicht“ gesetzt oder gelöscht zählt die '
        'RPE in der nächsten Prüfung wieder', () async {
      final w = await _World.open();
      await _week(w);
      final id = await w.legs(2, LegTrainingLevel.moderate);
      bool restThu(WeekEvidence e) => e.recentEasyRuns[1].legRest;
      expect(restThu(await w.evidence(_day(7))), isTrue);
      ManualTraining at(LegTrainingLevel level) => ManualTraining(
        day: _day(2),
        kind: ManualTrainingKind.strengthLegs,
        duration: const Duration(minutes: 45),
        rpe: 7,
        legLevel: level,
      );
      await w.session.manualTrainings.update(id, at(LegTrainingLevel.light));
      expect(restThu(await w.evidence(_day(7))), isFalse);
      await w.session.manualTrainings.update(id, at(LegTrainingLevel.moderate));
      expect(restThu(await w.evidence(_day(7))), isTrue);
      await w.session.manualTrainings.delete(id);
      expect(restThu(await w.evidence(_day(7))), isFalse);
    });
  });

  group('Wochenprüfung über den Plan (PAR-201, PAR-242)', () {
    // Plan seit 21.10.; bewertet wird die Woche 16.-22.11., geöffnet wird
    // Dienstag 24.11.
    final monday = DateTime.utc(2026, 11, 16);
    final goal = TrainingGoal(
      type: GoalType.distance,
      distance: GoalDistance.tenKilometers,
      targetDate: DateTime.utc(2027, 6, 1),
      runDays: const {2, 4, 6},
      maxSessionSeconds: 7200,
      weeklyCapSeconds: 240 * 60.0,
      createdAt: DateTime.utc(2026, 11, 1),
      hardSessionEnabled: true,
      canRun30: ContinuousRun30.yes,
    );
    late StorageSession session;
    late LocalFakeClock clock;
    late PlanController controller;
    PlanRepository plans() => (session as PlanStorage).plans;

    bool easy(PlanUnit u) =>
        u.kind == PlanUnitKind.easy || u.kind == PlanUnitKind.long;

    /// Alle Einheiten der Woche voll gelaufen, 8 Uhr UTC; die ersten beiden
    /// lockeren mit RPE 7, die übrigen mit RPE 3. Ergebnis: die lockeren
    /// Einheiten.
    Future<List<PlanUnit>> runWeek() async {
      final units = [
        for (final u in await plans().unitsBetween(
          monday,
          monday.add(const Duration(days: 6)),
        ))
          if (u.kind != PlanUnitKind.rest) u,
      ];
      var n = 0;
      for (final u in units) {
        final start = u.day.add(const Duration(hours: 8));
        final r = await session.runs.create(startedAt: start);
        await session.runs.setState(
          r.id,
          RunState.finished,
          endedAt: start.add(Duration(minutes: u.minutes)),
          endedUtcOffset: Duration.zero,
        );
        final rpe = easy(u) && n++ < 2 ? 7 : 3;
        await session.subjective.save(r.id, RunSubjective(rpe: rpe));
        await plans().assignRun(u.id!, r.id, expectedRunId: null);
      }
      return units.where(easy).toList();
    }

    Future<int> legsBefore(PlanUnit u, LegTrainingLevel level) async =>
        (await session.manualTrainings.add(
          ManualTraining(
            day: u.day.subtract(const Duration(days: 1)),
            kind: ManualTrainingKind.strengthLegs,
            duration: const Duration(minutes: 45),
            rpe: 7,
            legLevel: level,
          ),
        )).id;

    Future<PlanVersionRecord?> opened() async {
      final before = (await plans().history()).length;
      await controller.open();
      final h = await plans().history();
      return h.length > before ? h.last : null;
    }

    setUp(() async {
      session = await FakeStorage().open(_key);
      clock = LocalFakeClock(DateTime(2026, 10, 21, 12));
      controller = PlanController(
        session: session,
        clock: clock,
        reader: PlanDataReader(session: session, clock: clock),
      );
      await controller.saveGoal(goal);
      clock.set(DateTime(2026, 11, 24, 12));
    });

    test('ohne Beintraining: 2 von 3 lockeren mit RPE 7 kürzen', () async {
      final easyUnits = await runWeek();
      expect(easyUnits.length, greaterThanOrEqualTo(2));
      expect((await opened())?.reason, 'fatigue');
    });

    test('„mittel“ am Tag vor einem der beiden Läufe mit RPE 7: keine '
        'Kürzung, keine Sperre der harten Einheit', () async {
      final easyUnits = await runWeek();
      await legsBefore(easyUnits.first, LegTrainingLevel.moderate);
      final v = await opened();
      expect(v?.reason, isNot(contains('fatigue')));
      expect(v?.inputs.noHardUntil, isNull);
    });

    test('Nachtrag auf „leicht“ gesetzt: die nächste Prüfung kürzt', () async {
      final easyUnits = await runWeek();
      final id = await legsBefore(easyUnits.first, LegTrainingLevel.moderate);
      final training = (await session.manualTrainings.get(id))!.training;
      await session.manualTrainings.update(
        id,
        ManualTraining(
          day: training.day,
          kind: training.kind,
          duration: training.duration,
          rpe: training.rpe,
          legLevel: LegTrainingLevel.light,
        ),
      );
      expect((await opened())?.reason, 'fatigue');
    });

    test('Nachtrag gelöscht: die nächste Prüfung kürzt', () async {
      final easyUnits = await runWeek();
      final id = await legsBefore(easyUnits.first, LegTrainingLevel.moderate);
      await session.manualTrainings.delete(id);
      expect((await opened())?.reason, 'fatigue');
    });

    test('schon geschriebene Wochenbewertung bleibt, wenn das Beintraining '
        'danach nachgetragen wird (ADR-0010)', () async {
      final easyUnits = await runWeek();
      final v = (await opened())!;
      expect(v.reason, 'fatigue');
      final history = await plans().history();
      await legsBefore(easyUnits.first, LegTrainingLevel.hard);
      expect(await opened(), isNull);
      final after = await plans().history();
      expect(after.length, history.length);
      expect(after.last.id, v.id);
      expect(after.last.reason, 'fatigue');
      expect(after.last.inputs.noHardUntil, v.inputs.noHardUntil);
    });
  });
}
