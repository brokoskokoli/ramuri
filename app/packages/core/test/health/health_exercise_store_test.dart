import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

// Schema 22: Attrappe des Health-Speichers verhält sich wie der Drift-Speicher
// (gleiche Fälle wie adapters/test/storage/health_storage_test.dart). Nur
// synthetische Werte.

final _t0 = DateTime.utc(2030, 1, 1, 22);
DateTime _at(int minutes) => _t0.add(Duration(minutes: minutes));

HealthRecord _exercise(String id, {double? rpe}) => HealthRecord(
  kind: HealthDataKind.exercise,
  id: id,
  origin: 'com.example.a',
  start: _at(600),
  end: _at(660),
  exerciseType: 70,
  rpe: rpe,
  title: 'Titel',
  notes: 'Notiz',
);

HealthPlannedExercise _planned(
  String id,
  int minutes, {
  DateTime? day,
  StrengthClass? strength,
}) {
  final start = _at(minutes);
  final l = start.add(const Duration(hours: 1));
  return HealthPlannedExercise(
    id: id,
    origin: 'com.example.a',
    day: day ?? DateTime.utc(l.year, l.month, l.day),
    start: start,
    end: start.add(const Duration(hours: 1)),
    offsetSeconds: 3600,
    hasExplicitTime: true,
    exerciseType: 70,
    strength: strength,
  );
}

void main() {
  late FakeHealthImportStore h;
  setUp(() => h = FakeHealthImportStore());

  test('upsertExercises: RPE, Bereich und Stufe überschrieben; Stand, Tag und '
      'Pulswerte bleiben; Titel und Notiz fallen weg', () async {
    final legs = StrengthClass(
      StrengthArea.legs,
      legLevel: LegTrainingLevel.hard,
    );
    await h.upsertExercises([_exercise('e1', rpe: 6)], strength: {'e1': legs});
    await h.replaceExerciseHeartRate('e1', [
      HealthHeartRateSample(_at(601), 120),
    ]);
    expect(
      await h.setExerciseAuto(
        'e1',
        state: HealthAutoState.adoptedUnseen,
        day: DateTime(2030, 1, 2, 23),
      ),
      isTrue,
    );
    var e = (await h.exercises(_at(0), _at(1000))).single;
    expect(
      (e.record.rpe, e.strength, e.autoState, e.autoDay),
      (6, legs, HealthAutoState.adoptedUnseen, DateTime.utc(2030, 1, 2)),
    );
    expect((e.record.title, e.record.notes), (null, null));
    await h.upsertExercises(
      [_exercise('e1', rpe: 7.5)],
      strength: {'e1': StrengthClass(StrengthArea.upper)},
    );
    e = (await h.exercises(_at(0), _at(1000))).single;
    expect(
      (e.record.rpe, e.strength, e.autoState, e.autoDay),
      (
        7.5,
        StrengthClass(StrengthArea.upper),
        HealthAutoState.adoptedUnseen,
        DateTime.utc(2030, 1, 2),
      ),
    );
    expect((await h.exerciseHeartRate('e1')).single.beatsPerMinute, 120);
    await h.upsertExercises([_exercise('e1')]);
    e = (await h.exercises(_at(0), _at(1000))).single;
    expect((e.record.rpe, e.strength), (null, null));
  });

  test('setExerciseAuto: unbekannte ID false, zurücksetzen auf leer', () async {
    await h.upsertExercises([_exercise('e1')]);
    expect(
      await h.setExerciseAuto(
        'fremd',
        state: HealthAutoState.declined,
        day: DateTime.utc(2030, 1, 3),
      ),
      isFalse,
    );
    await h.setExerciseAuto(
      'e1',
      state: HealthAutoState.declined,
      day: DateTime.utc(2030, 1, 3),
    );
    await h.setExerciseAuto('e1', state: null, day: null);
    final e = (await h.exercises(_at(0), _at(1000))).single;
    expect((e.autoState, e.autoDay), (null, null));
  });

  test('deleteKind(exercise) leert Einheiten samt Angaben, geplante bleiben; '
      'clear leert auch die geplanten', () async {
    await h.upsertExercises(
      [_exercise('e1', rpe: 5)],
      strength: {'e1': StrengthClass(StrengthArea.legs)},
    );
    await h.setExerciseAuto(
      'e1',
      state: HealthAutoState.adoptedSeen,
      day: DateTime.utc(2030, 1, 2),
    );
    await h.replacePlannedExercises(
      _at(0),
      _at(10000),
      fromDay: DateTime.utc(2030, 1, 1),
      planned: [_planned('p1', 700)],
    );
    await h.deleteKind(HealthDataKind.exercise);
    expect(await h.exercises(_at(0), _at(1000)), isEmpty);
    expect(await h.countPlannedExercises(), 1);
    // Gleiche ID neu: ohne alte Angaben.
    await h.upsertExercises([_exercise('e1')]);
    final e = (await h.exercises(_at(0), _at(1000))).single;
    expect((e.strength, e.autoState), (null, null));
    h.clear();
    expect(await h.countPlannedExercises(), 0);
  });

  test('geplante Einheiten ersetzen: {A, B} -> {B′, C}, alter Tag weg, '
      'Beginn nach dem Fenster bleibt, nach Beginn sortiert', () async {
    final from = _at(0);
    final to = _at(3 * 1440);
    await h.replacePlannedExercises(
      from,
      to,
      fromDay: DateTime.utc(2030, 1, 1),
      planned: [
        _planned('A', 60),
        _planned('B', 120),
        _planned('alt', -1440, day: DateTime.utc(2029, 12, 31)),
        _planned('spaet', 3 * 1440 + 10),
      ],
    );
    final bNew = _planned(
      'B',
      300,
      strength: StrengthClass(
        StrengthArea.legs,
        legLevel: LegTrainingLevel.light,
      ),
    );
    await h.replacePlannedExercises(
      from,
      to,
      fromDay: DateTime.utc(2030, 1, 2),
      planned: [bNew, _planned('C', 240)],
    );
    expect(await h.plannedExercises(from, to), [_planned('C', 240), bNew]);
    expect(
      (await h.plannedExercises(
        _at(-10 * 1440),
        _at(10 * 1440),
      )).map((p) => p.id),
      ['C', 'B', 'spaet'],
    );
    await h.deletePlannedExercises();
    expect(await h.countPlannedExercises(), 0);
  });

  test('geplante Einheiten ersetzen: Fenster beginnt mitten am Tag; Beginn '
      'vor from am Ortstag von from bleibt, genau auf from weg, genau auf to '
      'bleibt', () async {
    // from = 2030-01-02 08:00 UTC (Ortstag 2030-01-02 bei +1 h).
    await h.replacePlannedExercises(
      _at(0),
      _at(3 * 1440),
      fromDay: DateTime.utc(2030, 1, 1),
      planned: [
        _planned('vor', 300),
        _planned('genau', 600),
        _planned('innen', 900),
        _planned('ende', 1200),
      ],
    );
    expect([
      for (final p in await h.plannedExercises(_at(0), _at(3 * 1440))) p.day,
    ], everyElement(DateTime.utc(2030, 1, 2)));
    await h.replacePlannedExercises(
      _at(600),
      _at(1200),
      fromDay: DateTime.utc(2030, 1, 2),
      planned: const [],
    );
    expect(
      (await h.plannedExercises(
        _at(-10 * 1440),
        _at(10 * 1440),
      )).map((p) => p.id),
      ['vor', 'ende'],
    );
  });

  test('Alles löschen (FakeStorageData.deleteAll) leert auch die geplanten '
      'Einheiten', () async {
    final data = FakeStorageData();
    await data.health.replacePlannedExercises(
      _at(0),
      _at(10000),
      fromDay: DateTime.utc(2030, 1, 1),
      planned: [_planned('p1', 700)],
    );
    expect(await data.health.countPlannedExercises(), 1);
    data.deleteAll();
    expect(await data.health.countPlannedExercises(), 0);
  });

  test('geplante Einheit: leere IDs und Ende vor Beginn abgelehnt, '
      'Stufe nur bei Beinen', () {
    HealthPlannedExercise p({
      String id = 'p',
      String origin = 'o',
      int endMin = 60,
      String? completed,
    }) => HealthPlannedExercise(
      id: id,
      origin: origin,
      day: DateTime.utc(2030, 1, 2),
      start: _at(0),
      end: _at(endMin),
      hasExplicitTime: false,
      exerciseType: 70,
      completedId: completed,
    );
    expect(p().day, DateTime.utc(2030, 1, 2));
    expect(() => p(id: ''), throwsArgumentError);
    expect(() => p(origin: ''), throwsArgumentError);
    expect(() => p(endMin: -1), throwsArgumentError);
    expect(() => p(completed: ''), throwsArgumentError);
    expect(
      () => StrengthClass(StrengthArea.upper, legLevel: LegTrainingLevel.hard),
      throwsArgumentError,
    );
    expect(StrengthArea.fromWire('core'), isNull);
    expect(HealthAutoState.fromWire('adopted'), isNull);
    expect(HealthAutoState.values.map((s) => s.wire), [
      'adopted_unseen',
      'adopted_seen',
      'declined',
    ]);
  });
}
