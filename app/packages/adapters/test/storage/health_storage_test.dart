import 'dart:io';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart'
    show
        ArchiveRestoreService,
        HealthAutoState,
        HealthPlannedExercise,
        LegTrainingLevel,
        ManualTraining,
        ManualTrainingKind,
        StrengthArea,
        StrengthClass;
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../generated_migrations/schema.dart';
import 'support.dart';

// WP32 Teil B: Speicher der Health-Connect-Importdaten (nur synthetische Werte).

final _t0 = DateTime.utc(2030, 1, 1, 22);
DateTime _at(int minutes) => _t0.add(Duration(minutes: minutes));

HealthRecord _sleep(
  String id, {
  String origin = 'com.example.a',
  int len = 480,
  List<HealthSleepStage>? stages,
}) => HealthRecord(
  kind: HealthDataKind.sleep,
  id: id,
  origin: origin,
  start: _at(0),
  end: _at(len),
  offsetSeconds: 3600,
  stages:
      stages ??
      [
        HealthSleepStage(_at(0), _at(60), 4),
        HealthSleepStage(_at(60), _at(120), 5),
      ],
);

HealthRecord _value(
  HealthDataKind k,
  String id,
  double v, {
  String origin = 'com.example.a',
  int min = 480,
}) => HealthRecord(
  kind: k,
  id: id,
  origin: origin,
  start: _at(min),
  end: _at(min),
  value: v,
  unit: 'u',
);

HealthRecord _exercise(
  String id, {
  String origin = 'com.example.a',
  int type = 56,
  double? rpe,
}) => HealthRecord(
  kind: HealthDataKind.exercise,
  id: id,
  origin: origin,
  start: _at(600),
  end: _at(660),
  exerciseType: type,
  rpe: rpe,
);

Future<EncryptedStorageSession> _open(Directory dir) async {
  final db = AppDatabase(
    NativeDatabase(File('${dir.path}/h.db'), setup: ConnectionSetup.configure),
  );
  return EncryptedStorageSession(db);
}

Future<void> _fillAll(DriftHealthStore h) async {
  await h.upsertSleep([_sleep('s1')]);
  await h.upsertValues([
    _value(HealthDataKind.hrvRmssd, 'v1', 42.5),
    _value(HealthDataKind.restingHeartRate, 'v2', 55),
    _value(HealthDataKind.vo2Max, 'v3', 48.25),
  ]);
  await h.upsertExercises([_exercise('e1')]);
  await h.replaceExerciseHeartRate('e1', [
    HealthHeartRateSample(_at(601), 120),
    HealthHeartRateSample(_at(602), 150),
  ]);
  await h.replacePlannedExercises(
    _at(0),
    _at(10000),
    fromDay: DateTime.utc(2030, 1, 1),
    planned: [_planned('p1', 700), _planned('p2', 900)],
  );
}

Future<Map<HealthDataKind, int>> _counts(DriftHealthStore h) async => {
  for (final k in HealthDataKind.values) k: await h.count(k),
};

void main() {
  late Directory dir;
  late EncryptedStorageSession session;
  late DriftHealthStore health;

  setUp(() async {
    dir = tempDir();
    session = await _open(dir);
    health = DriftHealthStore(session.database);
  });
  tearDown(() async {
    await session.database.close();
    dir.deleteSync(recursive: true);
  });

  test(
    'Importdaten machen die Datenbank nicht leer (Wiederherstellen fragt)',
    () async {
      expect(await ArchiveRestoreService.isEmpty(session), isTrue);
      await session.health.upsertValues([
        _value(HealthDataKind.vo2Max, 'v', 48),
      ]);
      expect(await ArchiveRestoreService.isEmpty(session), isFalse);
      await session.health.deleteKind(HealthDataKind.vo2Max);
      expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    },
  );

  test('Jede Art allein macht die Datenbank nicht leer', () async {
    for (final k in HealthDataKind.values) {
      expect(
        await ArchiveRestoreService.isEmpty(session),
        isTrue,
        reason: k.key,
      );
      switch (k) {
        case HealthDataKind.sleep:
          await session.health.upsertSleep([_sleep('s1')]);
        case HealthDataKind.hrvRmssd:
        case HealthDataKind.restingHeartRate:
        case HealthDataKind.vo2Max:
          await session.health.upsertValues([_value(k, 'v', 50)]);
        case HealthDataKind.exercise:
          await session.health.upsertExercises([_exercise('e1')]);
        case HealthDataKind.heartRate:
          await session.health.upsertExercises([_exercise('e1')]);
          await session.health.replaceExerciseHeartRate('e1', [
            HealthHeartRateSample(_at(1), 120),
          ]);
        // Pulsverlauf hängt an der Einheit (Fremdschlüssel); deleteKind räumt beides.
        case HealthDataKind.plannedExercise:
          await session.health.replacePlannedExercises(
            _at(0),
            _at(10000),
            fromDay: DateTime.utc(2030, 1, 1),
            planned: [_planned('p1', 700)],
          );
      }
      expect(await session.health.count(k), greaterThan(0), reason: k.key);
      expect(
        await ArchiveRestoreService.isEmpty(session),
        isFalse,
        reason: k.key,
      );
      await session.health.deleteKind(
        HealthDataKind.heartRate == k ? HealthDataKind.exercise : k,
      );
    }
  });

  group('Upsert je Health-Connect-ID', () {
    test('Schlaf: gleiche ID überschreibt Sitzung und ersetzt die Phasen, kein Duplikat', () async {
      await health.upsertSleep([_sleep('s1')]);
      await health.upsertSleep([
        _sleep(
          's1',
          origin: 'com.example.b',
          len: 400,
          stages: [HealthSleepStage(_at(0), _at(30), 2)],
        ),
      ]);
      final got = await health.sleepSessions(_at(-60), _at(1000));
      expect(got, hasLength(1));
      expect(got.single.origin, 'com.example.b');
      expect(got.single.end, _at(400));
      expect(got.single.stages, hasLength(1));
      expect(got.single.stages.single.stage, 2);
      // Auch die Phasentabelle hat keine Reste der alten Fassung.
      expect(
        (await session.database
                .customSelect('SELECT COUNT(*) AS n FROM health_sleep_stages')
                .getSingle())
            .read<int>('n'),
        1,
      );
    });

    test(
      'Einzelwerte: gleiche ID überschreibt, andere ID ist ein zweiter Satz',
      () async {
        await health.upsertValues([_value(HealthDataKind.hrvRmssd, 'v1', 40)]);
        await health.upsertValues([
          _value(HealthDataKind.hrvRmssd, 'v1', 41, origin: 'com.example.b'),
        ]);
        var got = await health.values(
          HealthDataKind.hrvRmssd,
          _at(0),
          _at(1000),
        );
        expect(got, hasLength(1));
        expect(got.single.value, 41);
        expect(got.single.origin, 'com.example.b');
        expect(got.single.unit, 'u');
        await health.upsertValues([
          _value(HealthDataKind.hrvRmssd, 'v2', 43, min: 500),
        ]);
        got = await health.values(HealthDataKind.hrvRmssd, _at(0), _at(1000));
        expect(got.map((r) => r.id), ['v1', 'v2']);
      },
    );

    test('Einheiten: gleiche ID überschreibt und behält die Pulswerte', () async {
      await health.upsertExercises([_exercise('e1')]);
      await health.replaceExerciseHeartRate('e1', [
        HealthHeartRateSample(_at(601), 120),
      ]);
      await health.upsertExercises([
        _exercise('e1', type: 8, origin: 'com.example.b'),
      ]);
      final got = await health.exercises(_at(0), _at(1000));
      expect(got, hasLength(1));
      expect(got.single.record.exerciseType, 8);
      expect(got.single.record.origin, 'com.example.b');
      expect(
        (await health.exerciseHeartRate('e1')).map((s) => s.beatsPerMinute),
        [120],
      );
      // Pulswerte ersetzen statt anhängen; unbekannte Einheit speichert nichts.
      expect(
        await health.replaceExerciseHeartRate('e1', [
          HealthHeartRateSample(_at(603), 99),
        ]),
        isTrue,
      );
      expect(
        (await health.exerciseHeartRate('e1')).map((s) => s.beatsPerMinute),
        [99],
      );
      expect(
        await health.replaceExerciseHeartRate('fremd', [
          HealthHeartRateSample(_at(603), 99),
        ]),
        isFalse,
      );
      expect(await health.count(HealthDataKind.heartRate), 1);
    });

    test('Die ID ist je Tabelle eindeutig: gleiche ID in zwei Tabellen sind zwei Sätze', () async {
      await health.upsertSleep([_sleep('x')]);
      await health.upsertValues([_value(HealthDataKind.vo2Max, 'x', 50)]);
      await health.upsertExercises([_exercise('x')]);
      expect(await health.count(HealthDataKind.sleep), 1);
      expect(await health.count(HealthDataKind.vo2Max), 1);
      expect(await health.count(HealthDataKind.exercise), 1);
    });

    test(
      'falsche Art oder fehlender Wert: ArgumentError, nichts gespeichert',
      () async {
        expect(
          () => health.upsertSleep([_value(HealthDataKind.vo2Max, 'a', 1)]),
          throwsArgumentError,
        );
        expect(() => health.upsertValues([_sleep('a')]), throwsArgumentError);
        expect(
          () => health.upsertValues([
            HealthRecord(
              kind: HealthDataKind.vo2Max,
              id: 'a',
              origin: 'o',
              start: _t0,
              end: _t0,
            ),
          ]),
          throwsArgumentError,
        );
        expect(
          () => health.upsertExercises([_sleep('a')]),
          throwsArgumentError,
        );
        expect((await _counts(health)).values.every((n) => n == 0), isTrue);
      },
    );
  });

  test('Lesen nach Zeitraum: Einzelwerte [von, bis), Sitzungen und Einheiten berühren das Fenster', () async {
    await health.upsertValues([
      _value(HealthDataKind.restingHeartRate, 'a', 50, min: 10),
      _value(HealthDataKind.restingHeartRate, 'b', 51, min: 20),
      _value(HealthDataKind.restingHeartRate, 'c', 52, min: 30),
      _value(HealthDataKind.hrvRmssd, 'd', 40, min: 20),
    ]);
    expect(
      (await health.values(
        HealthDataKind.restingHeartRate,
        _at(20),
        _at(30),
      )).map((r) => r.id),
      ['b'],
    );
    await health.upsertSleep([_sleep('s1', len: 60)]);
    expect(await health.sleepSessions(_at(60), _at(120)), isEmpty);
    expect(await health.sleepSessions(_at(59), _at(120)), hasLength(1));
    expect(await health.sleepSessions(_at(-60), _at(0)), isEmpty);
    await health.upsertExercises([_exercise('e1')]);
    expect(await health.exercises(_at(660), _at(700)), isEmpty);
    expect(await health.exercises(_at(659), _at(700)), hasLength(1));
    expect(
      () => health.values(HealthDataKind.sleep, _at(0), _at(1)),
      throwsArgumentError,
    );
  });

  group('Löschen', () {
    Future<void> manual() => session.database.customStatement(
      "INSERT INTO manual_trainings (day, kind, duration_s, rpe, hc_id) VALUES ('2030-01-02', 'run', 3600, 5, 'e1')",
    );

    Future<int> manualCount() async =>
        (await session.database
                .customSelect('SELECT COUNT(*) AS n FROM manual_trainings')
                .getSingle())
            .read<int>('n');

    for (final (kind, gone) in [
      (HealthDataKind.sleep, {HealthDataKind.sleep}),
      (HealthDataKind.hrvRmssd, {HealthDataKind.hrvRmssd}),
      (HealthDataKind.restingHeartRate, {HealthDataKind.restingHeartRate}),
      (HealthDataKind.vo2Max, {HealthDataKind.vo2Max}),
      (HealthDataKind.heartRate, {HealthDataKind.heartRate}),
      (
        HealthDataKind.exercise,
        {HealthDataKind.exercise, HealthDataKind.heartRate},
      ),
      (HealthDataKind.plannedExercise, {HealthDataKind.plannedExercise}),
    ]) {
      test('${kind.key}: leert nur diese Art, Nachtrag bleibt', () async {
        await _fillAll(health);
        await manual();
        final before = await _counts(health);
        expect(before.values.every((n) => n > 0), isTrue);
        await health.deleteKind(kind);
        final after = await _counts(health);
        for (final k in HealthDataKind.values) {
          expect(
            after[k],
            gone.contains(k) ? 0 : before[k],
            reason: '${kind.key} -> ${k.key}',
          );
        }
        expect(await manualCount(), 1);
        // Schlafphasen ohne Sitzung bleiben nie stehen.
        if (kind == HealthDataKind.sleep) {
          expect(
            (await session.database
                    .customSelect(
                      'SELECT COUNT(*) AS n FROM health_sleep_stages',
                    )
                    .getSingle())
                .read<int>('n'),
            0,
          );
        }
      });
    }

    test('Alles löschen leert alle Health-Tabellen und den Nachtrag', () async {
      await _fillAll(health);
      await manual();
      await session.deleteAll();
      expect((await _counts(health)).values, everyElement(0));
      expect(await manualCount(), 0);
      for (final t in [
        'health_sleep_sessions',
        'health_sleep_stages',
        'health_values',
        'health_exercises',
        'health_exercise_heart_rates',
      ]) {
        expect(
          (await session.database
                  .customSelect('SELECT COUNT(*) AS n FROM $t')
                  .getSingle())
              .read<int>('n'),
          0,
          reason: t,
        );
      }
    });
  });

  test('manual_trainings.hc_id: eindeutig, mehrere ohne ID erlaubt, leere ID abgelehnt', () async {
    final db = session.database;
    Future<void> ins(String? hc) => db.customStatement(
      "INSERT INTO manual_trainings (day, kind, duration_s, rpe, hc_id) VALUES ('2030-01-02', 'run', 60, 1, ?)",
      [hc],
    );
    await ins(null);
    await ins(null);
    await ins('e1');
    await expectLater(ins('e1'), throwsA(anything));
    await expectLater(ins(''), throwsA(anything));
  });

  group('Schema 22: Kraftangaben, Übernahme-Stand, geplante Einheiten', () {
    Future<void> sql(String q, [List<Object?> args = const []]) =>
        session.database.customStatement(q, args);

    Future<int> rows(String table) async =>
        (await session.database
                .customSelect('SELECT COUNT(*) AS n FROM $table')
                .getSingle())
            .read<int>('n');

    Future<void> exerciseRow(String hc, String cols, List<Object?> vals) => sql(
      'INSERT INTO health_exercises (hc_id, origin, exercise_type, start_us, '
      'end_us${cols.isEmpty ? '' : ', $cols'}) VALUES (?, ?, 56, 1, 2'
      '${', ?' * vals.length})',
      [hc, 'com.example.a', ...vals],
    );

    test(
      'health_exercises: CHECKs für RPE, Bereich, Stufe, Stand und Tag',
      () async {
        await exerciseRow('r0', 'rpe', [0.0]);
        await exerciseRow('r10', 'rpe', [10]);
        await exerciseRow('r5', 'rpe', [5.5]);
        await expectLater(exerciseRow('rm', 'rpe', [-0.1]), throwsA(anything));
        await expectLater(exerciseRow('rp', 'rpe', [10.1]), throwsA(anything));
        await exerciseRow('a1', 'strength_area', ['legs']);
        await exerciseRow('a2', 'strength_area', ['upper']);
        await expectLater(
          exerciseRow('a3', 'strength_area', ['core']),
          throwsA(anything),
        );
        for (final l in ['light', 'moderate', 'hard']) {
          await exerciseRow('l-$l', 'strength_area, leg_level', ['legs', l]);
        }
        await expectLater(
          exerciseRow('l4', 'strength_area, leg_level', ['legs', 'extreme']),
          throwsA(anything),
        );
        // Stufe nur bei Beinen: ohne Bereich und bei Oberkörper abgelehnt.
        await expectLater(
          exerciseRow('l5', 'leg_level', ['hard']),
          throwsA(anything),
        );
        await expectLater(
          exerciseRow('l6', 'strength_area, leg_level', ['upper', 'hard']),
          throwsA(anything),
        );
        for (final st in ['adopted_unseen', 'adopted_seen', 'declined']) {
          await exerciseRow('s-$st', 'auto_state', [st]);
        }
        await expectLater(
          exerciseRow('s4', 'auto_state', ['adopted']),
          throwsA(anything),
        );
        await exerciseRow('d1', 'auto_day', ['2030-02-28']);
        for (final bad in ['2030-02-30', '2030-2-28', '20300228', '']) {
          await expectLater(
            exerciseRow('d-$bad', 'auto_day', [bad]),
            throwsA(anything),
            reason: bad,
          );
        }
        // Nachträglich eine Stufe ohne Beine setzen geht ebenso wenig.
        await expectLater(
          sql(
            "UPDATE health_exercises SET strength_area = 'upper' "
            "WHERE hc_id = 'l-hard'",
          ),
          throwsA(anything),
        );
      },
    );

    test('manual_trainings.hc_auto: 0/1, Vorgabe 0, 1 nur mit hc_id', () async {
      Future<void> ins(String? hc, Object? auto) => sql(
        'INSERT INTO manual_trainings (day, kind, duration_s, rpe, hc_id, '
        "hc_auto) VALUES ('2030-01-02', 'run', 60, 1, ?, ?)",
        [hc, auto],
      );
      await sql(
        'INSERT INTO manual_trainings (day, kind, duration_s, rpe) '
        "VALUES ('2030-01-02', 'run', 60, 1)",
      );
      expect(
        (await session.database
                .customSelect('SELECT hc_auto FROM manual_trainings')
                .getSingle())
            .data['hc_auto'],
        0,
      );
      await ins('e1', 1);
      await ins('e2', 0);
      await ins(null, 0);
      await expectLater(ins(null, 1), throwsA(anything));
      await expectLater(ins('e3', 2), throwsA(anything));
      await expectLater(ins('e4', -1), throwsA(anything));
      await expectLater(ins('e6', null), throwsA(anything));
      // Die ID entfernen, solange der Merker steht, geht nicht.
      await expectLater(
        sql("UPDATE manual_trainings SET hc_id = NULL WHERE hc_id = 'e1'"),
        throwsA(anything),
      );
    });

    test(
      'health_planned_exercises: CHECKs, eindeutige ID, Index auf day',
      () async {
        Future<void> ins({
          String hc = 'p1',
          String origin = 'com.example.a',
          String day = '2030-01-02',
          int start = 10,
          int end = 20,
          Object? explicit = 1,
          String? area,
          String? level,
          String? completed,
        }) => sql(
          'INSERT INTO health_planned_exercises (hc_id, origin, day, start_us, '
          'end_us, offset_s, has_explicit_time, exercise_type, strength_area, '
          'leg_level, completed_hc_id) VALUES (?, ?, ?, ?, ?, 3600, ?, 70, ?, ?, ?)',
          [hc, origin, day, start, end, explicit, area, level, completed],
        );
        await ins(area: 'legs', level: 'moderate', completed: 'e1');
        await ins(hc: 'p2', start: 20, end: 20, explicit: 0, area: 'upper');
        for (final (reason, bad) in <(String, Future<void> Function())>[
          ('leere hc_id', () => ins(hc: '')),
          ('doppelte hc_id', () => ins()),
          ('leere Herkunft', () => ins(hc: 'x1', origin: '')),
          ('Ende vor Beginn', () => ins(hc: 'x2', start: 20, end: 19)),
          ('kein Kalendertag', () => ins(hc: 'x3', day: '2030-02-30')),
          ('kein Tagesformat', () => ins(hc: 'x4', day: '2030-1-02')),
          ('has_explicit_time 2', () => ins(hc: 'x5', explicit: 2)),
          ('unbekannter Bereich', () => ins(hc: 'x6', area: 'core')),
          ('unbekannte Stufe', () => ins(hc: 'x7', area: 'legs', level: 'max')),
          ('Stufe ohne Beine', () => ins(hc: 'x8', level: 'hard')),
          (
            'Stufe bei Oberkörper',
            () => ins(hc: 'x9', area: 'upper', level: 'hard'),
          ),
          ('leere erledigte ID', () => ins(hc: 'x10', completed: '')),
        ]) {
          await expectLater(bad(), throwsA(anything), reason: reason);
        }
        expect(await rows('health_planned_exercises'), 2);
        expect(
          await pragmaRow(
            session.database,
            'index_info(health_planned_exercises_day)',
          ),
          isNotEmpty,
        );
        final cols =
            (await session.database
                    .customSelect(
                      "SELECT name FROM pragma_index_info('health_planned_exercises_day')",
                    )
                    .get())
                .map((r) => r.data['name']);
        expect(cols, ['day']);
      },
    );

    test('upsertExercises: gleiche ID überschreibt RPE, Bereich und Stufe; '
        'Stand, Tag und Pulswerte bleiben', () async {
      await health.upsertExercises(
        [_exercise('e1', rpe: 6)],
        strength: {
          'e1': StrengthClass(
            StrengthArea.legs,
            legLevel: LegTrainingLevel.hard,
          ),
        },
      );
      await health.replaceExerciseHeartRate('e1', [
        HealthHeartRateSample(_at(601), 120),
        HealthHeartRateSample(_at(602), 130),
      ]);
      expect(
        await health.setExerciseAuto(
          'e1',
          state: HealthAutoState.adoptedUnseen,
          day: DateTime.utc(2030, 1, 2),
        ),
        isTrue,
      );
      var got = (await health.exercises(_at(0), _at(1000))).single;
      expect(got.record.rpe, 6);
      expect(
        got.strength,
        StrengthClass(StrengthArea.legs, legLevel: LegTrainingLevel.hard),
      );
      expect(got.autoState, HealthAutoState.adoptedUnseen);
      expect(got.autoDay, DateTime.utc(2030, 1, 2));

      await health.upsertExercises(
        [_exercise('e1', rpe: 7.5)],
        strength: {'e1': StrengthClass(StrengthArea.upper)},
      );
      got = (await health.exercises(_at(0), _at(1000))).single;
      expect(got.record.rpe, 7.5);
      expect(got.strength, StrengthClass(StrengthArea.upper));
      expect(got.autoState, HealthAutoState.adoptedUnseen);
      expect(got.autoDay, DateTime.utc(2030, 1, 2));
      expect(
        (await health.exerciseHeartRate('e1')).map((s) => s.beatsPerMinute),
        [120, 130],
      );

      // Ohne Angabe in der Zuordnung und ohne RPE: beide werden leer.
      await health.upsertExercises([_exercise('e1')]);
      got = (await health.exercises(_at(0), _at(1000))).single;
      expect(got.record.rpe, isNull);
      expect(got.strength, isNull);
      expect(got.autoState, HealthAutoState.adoptedUnseen);
    });

    test('setExerciseAuto: setzen, ändern, zurücksetzen; unbekannte ID ändert nichts', () async {
      await health.upsertExercises([_exercise('e1'), _exercise('e2')]);
      expect(
        await health.setExerciseAuto(
          'fremd',
          state: HealthAutoState.declined,
          day: DateTime.utc(2030, 1, 3),
        ),
        isFalse,
      );
      for (final e in await health.exercises(_at(0), _at(1000))) {
        expect(e.autoState, isNull);
        expect(e.autoDay, isNull);
      }
      // Ortstag zählt nur mit Jahr, Monat und Tag.
      await health.setExerciseAuto(
        'e2',
        state: HealthAutoState.declined,
        day: DateTime(2030, 1, 3, 23, 59),
      );
      Future<StoredHealthExerciseView> e2() async {
        final e = (await health.exercises(
          _at(0),
          _at(1000),
        )).firstWhere((e) => e.record.id == 'e2');
        return (e.autoState, e.autoDay);
      }

      expect(await e2(), (HealthAutoState.declined, DateTime.utc(2030, 1, 3)));
      await health.setExerciseAuto(
        'e2',
        state: HealthAutoState.adoptedSeen,
        day: DateTime.utc(2030, 1, 4),
      );
      expect(await e2(), (
        HealthAutoState.adoptedSeen,
        DateTime.utc(2030, 1, 4),
      ));
      await health.setExerciseAuto('e2', state: null, day: null);
      expect(await e2(), (null, null));
      final e1 = (await health.exercises(
        _at(0),
        _at(1000),
      )).firstWhere((e) => e.record.id == 'e1');
      expect(e1.autoState, isNull);
    });

    test(
      'deleteKind(exercise) leert die Einheiten samt neuer Spalten; '
      'automatisch übernommener Nachtrag und geplante Einheiten bleiben',
      () async {
        await health.upsertExercises(
          [_exercise('e1', rpe: 5)],
          strength: {'e1': StrengthClass(StrengthArea.legs)},
        );
        await health.setExerciseAuto(
          'e1',
          state: HealthAutoState.adoptedUnseen,
          day: DateTime.utc(2030, 1, 2),
        );
        await session.manualTrainings.add(
          ManualTraining(
            day: DateTime.utc(2030, 1, 2),
            kind: ManualTrainingKind.strengthLegs,
            legLevel: LegTrainingLevel.moderate,
            duration: const Duration(minutes: 60),
            rpe: 5,
            hcId: 'e1',
            hcAuto: true,
          ),
        );
        await health.replacePlannedExercises(
          _at(0),
          _at(10000),
          fromDay: DateTime.utc(2030, 1, 1),
          planned: [_planned('p1', 700)],
        );
        await health.deleteKind(HealthDataKind.exercise);
        expect(await rows('health_exercises'), 0);
        expect(await health.exercises(_at(0), _at(1000)), isEmpty);
        final kept = (await session.manualTrainings.list()).single.training;
        expect(kept.hcAuto, isTrue);
        expect(kept.hcId, 'e1');
        expect(await health.countPlannedExercises(), 1);
      },
    );

    test('geplante Einheiten ersetzen: {A, B} -> {B′, C}, alter Tag weg, '
        'Beginn nach dem Fenster bleibt', () async {
      final from = _at(0); // 2030-01-01 22:00 UTC
      final to = _at(3 * 1440);
      await health.replacePlannedExercises(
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
      expect(await health.countPlannedExercises(), 4);
      Future<Object?> rowId(String hc) async =>
          (await session.database
                  .customSelect(
                    'SELECT id FROM health_planned_exercises WHERE hc_id = ?',
                    variables: [Variable.withString(hc)],
                  )
                  .getSingle())
              .data['id'];
      final bId = await rowId('B');
      final bNew = _planned(
        'B',
        180,
        explicit: false,
        strength: StrengthClass(
          StrengthArea.legs,
          legLevel: LegTrainingLevel.light,
        ),
        completed: 'e9',
      );
      await health.replacePlannedExercises(
        from,
        to,
        fromDay: DateTime.utc(2030, 1, 2),
        planned: [bNew, _planned('C', 240)],
      );
      final inWindow = await health.plannedExercises(from, to);
      expect(inWindow, [bNew, _planned('C', 240)]);
      // Überschreiben, nicht löschen und neu anlegen: B bleibt dieselbe Zeile.
      expect(await rowId('B'), bId);
      // Beginn nach `to` bleibt, Tag vor dem Ortstag von `from` ist weg.
      final all = await health.plannedExercises(
        _at(-10 * 1440),
        _at(10 * 1440),
      );
      expect(all.map((p) => p.id), ['B', 'C', 'spaet']);
      expect(await health.countPlannedExercises(), 3);

      // Leere Liste: alles im Fenster weg, danach bleibt.
      await health.replacePlannedExercises(
        from,
        to,
        fromDay: DateTime.utc(2030, 1, 2),
        planned: const [],
      );
      expect(
        (await health.plannedExercises(
          _at(-10 * 1440),
          _at(10 * 1440),
        )).map((p) => p.id),
        ['spaet'],
      );
      await health.deletePlannedExercises();
      expect(await health.countPlannedExercises(), 0);
    });

    test('geplante Einheiten ersetzen: Fenster beginnt mitten am Tag; Beginn '
        'vor from am Ortstag von from bleibt, genau auf from weg, genau auf '
        'to bleibt', () async {
      // from = 2030-01-02 08:00 UTC (Ortstag 2030-01-02 bei +1 h).
      final from = _at(600);
      final to = _at(1200);
      await health.replacePlannedExercises(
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
        for (final p in await health.plannedExercises(_at(0), _at(3 * 1440)))
          p.day,
      ], everyElement(DateTime.utc(2030, 1, 2)));
      await health.replacePlannedExercises(
        from,
        to,
        fromDay: DateTime.utc(2030, 1, 2),
        planned: const [],
      );
      expect(
        (await health.plannedExercises(
          _at(-10 * 1440),
          _at(10 * 1440),
        )).map((p) => p.id),
        ['vor', 'ende'],
      );
    });

    test('geplante Einheiten über Mitternacht und Zeitumstellung: der Ortstag '
        'aus Beginn und Versatz entscheidet', () async {
      // Europa, Umstellung am 2026-10-25 um 03:00 Sommerzeit (UTC+2 -> UTC+1).
      HealthPlannedExercise local(String id, DateTime startUtc, int offsetS) {
        final l = startUtc.add(Duration(seconds: offsetS));
        return HealthPlannedExercise(
          id: id,
          origin: 'com.example.a',
          day: DateTime.utc(l.year, l.month, l.day),
          start: startUtc,
          end: startUtc.add(const Duration(hours: 1)),
          offsetSeconds: offsetS,
          hasExplicitTime: true,
          exerciseType: 70,
        );
      }

      // 24.10. 23:30 bis 25.10. 00:30 Ortszeit (UTC+2): Tag 24.10.
      final night = local('nacht', DateTime.utc(2026, 10, 24, 21, 30), 7200);
      // 25.10. 23:30 Ortszeit nach der Umstellung (UTC+1): Tag 25.10.
      final after = local('nach', DateTime.utc(2026, 10, 25, 22, 30), 3600);
      // 25.10. 00:30 Ortszeit (UTC+2), also 24.10. 22:30 UTC: Tag 25.10.
      final early = local('frueh', DateTime.utc(2026, 10, 24, 22, 30), 7200);
      expect(night.day, DateTime.utc(2026, 10, 24));
      expect(after.day, DateTime.utc(2026, 10, 25));
      expect(early.day, DateTime.utc(2026, 10, 25));
      // Fenster ab Mitternacht 24.10. Ortszeit.
      await health.replacePlannedExercises(
        DateTime.utc(2026, 10, 23, 22),
        DateTime.utc(2026, 10, 30),
        fromDay: DateTime.utc(2026, 10, 24),
        planned: [night, after, early],
      );
      expect(
        (await health.plannedExercises(
          DateTime.utc(2026, 10, 1),
          DateTime.utc(2026, 11, 1),
        )).map((p) => (p.id, p.day)),
        [
          ('nacht', DateTime.utc(2026, 10, 24)),
          ('frueh', DateTime.utc(2026, 10, 25)),
          ('nach', DateTime.utc(2026, 10, 25)),
        ],
      );
      // Ein Tag später, ab Mitternacht 25.10. Ortszeit (22:00 UTC am 24.10.):
      // Die Einheit über Mitternacht gehört zum 24.10. und fällt weg, obwohl
      // sie erst 00:30 endet; die frühe Einheit am 25.10. bleibt, obwohl ihr
      // Beginn in UTC noch am 24.10. liegt.
      await health.replacePlannedExercises(
        DateTime.utc(2026, 10, 24, 22),
        DateTime.utc(2026, 10, 31),
        fromDay: DateTime.utc(2026, 10, 25),
        planned: [after, early],
      );
      expect(
        (await health.plannedExercises(
          DateTime.utc(2026, 10, 1),
          DateTime.utc(2026, 11, 1),
        )).map((p) => p.id),
        ['frueh', 'nach'],
      );
    });

    test('Alles löschen leert health_planned_exercises', () async {
      await health.replacePlannedExercises(
        _at(0),
        _at(1440),
        fromDay: DateTime.utc(2030, 1, 1),
        planned: [_planned('p1', 60), _planned('p2', 120)],
      );
      expect(await rows('health_planned_exercises'), 2);
      await session.deleteAll();
      expect(await rows('health_planned_exercises'), 0);
      expect(await health.countPlannedExercises(), 0);
    });
  });

  group('Migration 21 -> 22 (alte Daten, neue Version)', () {
    test('Zeilen bleiben, neue Spalten leer bzw. 0, neue Tabelle leer, '
        'Schema = Dump v22', () async {
      final verifier = SchemaVerifier(GeneratedHelper());
      final v21 = await verifier.schemaAt(21);
      v21.rawDatabase
        ..execute(
          'INSERT INTO manual_trainings (id, day, kind, duration_s, rpe, '
          'hc_id, leg_level) VALUES '
          "(1, '2030-01-01', 'run', 2700, 4, NULL, NULL), "
          "(2, '2030-01-02', 'other', 3000, 6, 'hc-o', NULL), "
          "(3, '2030-01-03', 'strength_legs', 3600, 7, 'hc-l', 'hard'), "
          "(4, '2030-01-04', 'strength_upper', 1800, 5, NULL, NULL), "
          "(5, '2030-01-05', 'strength_legs', 1200, 3, NULL, 'light')",
        )
        ..execute(
          'INSERT INTO health_exercises (id, hc_id, origin, exercise_type, '
          "start_us, end_us, offset_s) VALUES (7, 'hc-l', 'com.example.a', 70, "
          "100, 200, 3600), (9, 'hc-r', 'com.example.b', 56, 300, 400, NULL)",
        )
        ..execute(
          'INSERT INTO health_exercise_heart_rates (id, exercise_id, time_us, '
          'bpm) VALUES (1, 7, 110, 120), (2, 7, 120, 125), (3, 9, 310, 140)',
        )
        ..execute(
          "INSERT INTO morning_legs (day, level) VALUES ('2030-01-03', 2), "
          "('2030-01-04', 5)",
        );
      final db = AppDatabase(v21.newConnection());
      addTearDown(db.close);
      await verifier.migrateAndValidate(db, 22);
      Future<List<String>> dump(String q) async => [
        for (final r in await db.customSelect(q).get()) r.data.values.join('|'),
      ];
      expect(
        await dump(
          'SELECT id, day, kind, duration_s, rpe, hc_id, leg_level, hc_auto '
          'FROM manual_trainings ORDER BY id',
        ),
        [
          '1|2030-01-01|run|2700|4|null|null|0',
          '2|2030-01-02|other|3000|6|hc-o|null|0',
          '3|2030-01-03|strength_legs|3600|7|hc-l|hard|0',
          '4|2030-01-04|strength_upper|1800|5|null|null|0',
          '5|2030-01-05|strength_legs|1200|3|null|light|0',
        ],
      );
      expect(
        await dump(
          'SELECT id, hc_id, origin, exercise_type, start_us, end_us, '
          'offset_s, rpe, strength_area, leg_level, auto_state, auto_day '
          'FROM health_exercises ORDER BY id',
        ),
        [
          '7|hc-l|com.example.a|70|100|200|3600|null|null|null|null|null',
          '9|hc-r|com.example.b|56|300|400|null|null|null|null|null|null',
        ],
      );
      expect(
        await dump(
          'SELECT id, exercise_id, time_us, bpm FROM '
          'health_exercise_heart_rates ORDER BY id',
        ),
        ['1|7|110|120', '2|7|120|125', '3|9|310|140'],
      );
      expect(await dump('SELECT day, level FROM morning_legs ORDER BY day'), [
        '2030-01-03|2',
        '2030-01-04|5',
      ]);
      expect(await dump('SELECT COUNT(*) FROM health_planned_exercises'), [
        '0',
      ]);
      expect(await dump('PRAGMA foreign_key_check'), isEmpty);
    });

    test('über die App-Strategie auf verschlüsselter Datei', () async {
      final path = '${dir.path}/app.db';
      final s0 = await EncryptedStorage(path).open(testKey());
      final db0 = (s0 as EncryptedStorageSession).database;
      await s0.health.upsertExercises([_exercise('e1')]);
      await s0.health.replaceExerciseHeartRate('e1', [
        HealthHeartRateSample(_at(601), 120),
      ]);
      await s0.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2030, 1, 2),
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 30),
          rpe: 4,
          hcId: 'e1',
        ),
      );
      // Stand von Version 21 nachbauen: neue Spalten und Tabelle entfernen
      // (Index der Tabelle geht mit ihr).
      for (final q in [
        'DROP TABLE health_planned_exercises',
        'ALTER TABLE health_exercises DROP COLUMN auto_day',
        'ALTER TABLE health_exercises DROP COLUMN auto_state',
        'ALTER TABLE health_exercises DROP COLUMN leg_level',
        'ALTER TABLE health_exercises DROP COLUMN strength_area',
        'ALTER TABLE health_exercises DROP COLUMN rpe',
        'ALTER TABLE manual_trainings DROP COLUMN hc_auto',
        'PRAGMA user_version = 21',
      ]) {
        await db0.customStatement(q);
      }
      await s0.close();

      final s1 = await EncryptedStorage(path).open(testKey());
      addTearDown(s1.close);
      final db1 = (s1 as EncryptedStorageSession).database;
      expect(
        (await db1.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        22,
      );
      await db1.validateDatabaseSchema();
      final t = (await s1.manualTrainings.list()).single.training;
      expect((t.hcId, t.hcAuto, t.rpe), ('e1', false, 4));
      final e = (await s1.health.exercises(_at(0), _at(1000))).single;
      expect(
        (e.record.rpe, e.strength, e.autoState, e.autoDay),
        (null, null, null, null),
      );
      expect(
        (await s1.health.exerciseHeartRate('e1')).map((s) => s.beatsPerMinute),
        [120],
      );
      expect(await s1.health.countPlannedExercises(), 0);
    });
  });
}

typedef StoredHealthExerciseView = (HealthAutoState?, DateTime?);

/// Geplante Einheit [minutes] nach `_t0` (UTC+1), eine Stunde lang; der
/// Ortstag folgt aus Beginn und Versatz, wenn [day] fehlt.
HealthPlannedExercise _planned(
  String id,
  int minutes, {
  DateTime? day,
  bool explicit = true,
  StrengthClass? strength,
  String? completed,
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
    hasExplicitTime: explicit,
    exerciseType: 70,
    strength: strength,
    completedId: completed,
  );
}
