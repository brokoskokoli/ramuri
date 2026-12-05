import 'dart:async';
import 'dart:io';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(healthChannelName);
  final calls = <MethodCall>[];
  Object? Function(MethodCall)? answer;

  setUp(() {
    calls.clear();
    answer = null;
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return answer!(c);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Kanalname und Methoden stehen auch im Kotlin-Teil', () {
    final kt = File(
      '../../android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/HealthConnectChannel.kt',
    ).readAsStringSync();
    expect(kt, contains('"$healthChannelName"'));
    for (final m in [
      'sdkStatus',
      'grantedKinds',
      'supportedKinds',
      'requestPermissions',
      'readPage',
      'openInstall',
    ]) {
      expect(kt, contains('"$m"'));
    }
    final logic = File(
      '../../android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/HealthConnectLogic.kt',
    ).readAsStringSync();
    for (final k in HealthDataKind.values) {
      expect(logic, contains('"${k.key}"'));
    }
  });

  test('sdkStatus und Fehler ohne Kanal', () async {
    answer = (_) => 'update_required';
    final port = MethodChannelHealthConnect();
    expect(await port.sdkStatus(), HealthSdkStatus.updateRequired);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await port.sdkStatus(), HealthSdkStatus.unavailable);
  });

  test(
    'grantedKinds und requestPermissions übersetzen die Schlüssel',
    () async {
      answer = (_) => ['sleep', 'vo2_max', 'unbekannt'];
      final port = MethodChannelHealthConnect();
      expect(await port.grantedKinds(), {
        HealthDataKind.sleep,
        HealthDataKind.vo2Max,
      });
      await port.requestPermissions({HealthDataKind.hrvRmssd});
      expect(calls.last.method, 'requestPermissions');
      expect(calls.last.arguments, {
        'kinds': ['hrv_rmssd'],
      });
    },
  );

  test(
    'readPage schickt Fenster in UTC-Millisekunden und liest Datensätze',
    () async {
      answer = (_) => {
        'records': [
          {
            'id': 'a1',
            'origin': 'com.example.watch',
            'startMs': 1000,
            'endMs': 61000,
            'offsetSeconds': 3600,
            'stages': [
              [1000, 31000, 5],
              [31000, 61000, 4],
            ],
          },
        ],
        'nextToken': 'n2',
      };
      final page = await MethodChannelHealthConnect().readPage(
        kind: HealthDataKind.sleep,
        from: DateTime.utc(2026, 11, 1),
        to: DateTime.utc(2026, 11, 2),
        pageSize: 100,
      );
      expect(calls.single.arguments, {
        'kind': 'sleep',
        'fromMs': DateTime.utc(2026, 11, 1).millisecondsSinceEpoch,
        'toMs': DateTime.utc(2026, 11, 2).millisecondsSinceEpoch,
        'pageToken': null,
        'pageSize': 100,
      });
      final r = page.records.single;
      expect(page.nextToken, 'n2');
      expect(r.id, 'a1');
      expect(r.origin, 'com.example.watch');
      expect(r.start, DateTime.utc(1970, 1, 1, 0, 0, 1));
      expect(r.offsetSeconds, 3600);
      expect(r.stages.map((s) => s.stage), [5, 4]);
    },
  );

  test('Schlafphasen vom Kanal bis zur Schlafzeit: nur SLEEPING, LIGHT, DEEP, REM zählen (PAR-166)', () async {
    final t0 = DateTime.utc(2026, 11, 13, 22).millisecondsSinceEpoch;
    int m(int minutes) => t0 + minutes * 60000;
    // Phasen wie Health Connect sie liefert: 5 DEEP, 4 LIGHT, 6 REM, 2 SLEEPING, 1 AWAKE, 7 AWAKE_IN_BED, 3 OUT_OF_BED, 0 UNKNOWN.
    final stages = [
      [m(0), m(60), 5],
      [m(60), m(120), 4],
      [m(120), m(150), 6],
      [m(150), m(180), 2],
      [m(180), m(200), 1],
      [m(200), m(210), 7],
      [m(210), m(220), 3],
      [m(220), m(240), 0],
    ];
    answer = (_) => {
      'records': [
        {
          'id': 's1',
          'origin': 'com.example.watch',
          'startMs': m(0),
          'endMs': m(240),
          'stages': stages,
        },
      ],
    };
    final page = await MethodChannelHealthConnect().readPage(
      kind: HealthDataKind.sleep,
      from: DateTime.utc(2026, 11, 13),
      to: DateTime.utc(2026, 11, 14),
    );
    final session = sleepSessionOf(page.records.single);
    expect(session.stages.map((s) => s.kind), [
      SleepStageKind.deep,
      SleepStageKind.light,
      SleepStageKind.rem,
      SleepStageKind.sleeping,
      SleepStageKind.awake,
      SleepStageKind.awake,
      SleepStageKind.awake,
      SleepStageKind.other,
    ]);
    final summary = const HealthProcessing().sleepSummary(session);
    expect(summary.isEstimate, isFalse);
    expect(summary.sleepDuration, const Duration(minutes: 180));
    expect(summary.sessionDuration, const Duration(minutes: 240));
  });

  test(
    'openInstall: Kanalantwort, Fehler und fehlender Kanal ergeben false',
    () async {
      answer = (_) => true;
      final port = MethodChannelHealthConnect();
      expect(await port.openInstall(), isTrue);
      expect(calls.single.method, 'openInstall');
      answer = (_) => false;
      expect(await port.openInstall(), isFalse);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'x'),
      );
      expect(await port.openInstall(), isFalse);
      messenger.setMockMethodCallHandler(channel, null);
      expect(await port.openInstall(), isFalse);
    },
  );

  test('Fehlercodes werden zu HealthReadError', () async {
    final port = MethodChannelHealthConnect();
    Future<HealthReadError?> err(String code) async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: code),
      );
      try {
        await port.readPage(
          kind: HealthDataKind.sleep,
          from: DateTime.utc(2026),
          to: DateTime.utc(2027),
        );
      } on HealthReadException catch (e) {
        return e.error;
      }
      return null;
    }

    expect(await err('permission_missing'), HealthReadError.permissionMissing);
    expect(await err('rate_limited'), HealthReadError.rateLimited);
    expect(await err('bad_arguments'), HealthReadError.badArguments);
    expect(await err('zzz'), HealthReadError.other);
  });

  test(
    'fehlerhafter Datensatz wird HealthReadException, kein TypeError',
    () async {
      final port = MethodChannelHealthConnect();
      final bad = <Object?>[
        {'origin': 'app.a', 'startMs': 1, 'endMs': 2}, // ohne id
        {'id': 'x', 'startMs': 1, 'endMs': 2}, // ohne origin
        {'id': 'x', 'origin': 'app.a', 'startMs': 'eins', 'endMs': 2},
        {'id': 7, 'origin': 'app.a', 'startMs': 1, 'endMs': 2},
        'kein Datensatz',
      ];
      for (final record in bad) {
        answer = (_) => {
          'records': [record],
          'nextToken': null,
        };
        await expectLater(
          port.readPage(
            kind: HealthDataKind.sleep,
            from: DateTime.utc(2026),
            to: DateTime.utc(2027),
          ),
          throwsA(
            isA<HealthReadException>().having(
              (e) => e.error,
              'error',
              HealthReadError.other,
            ),
          ),
        );
      }
    },
  );

  // Trainingseinheit mit Titel, Notiz, RPE und Übungsabschnitten (ADR-0007, Nachtrag 2026-12-04; Form wie
  // HealthChannelMapTest.exerciseWithTitleNotesRpeAndSegments). Synthetische Werte.
  const t0 = 1700000000000;
  Map<String, Object?> exerciseMap({
    Object? rpe = 7.5,
    List<Object?>? segments,
  }) => {
    'id': 'e1',
    'origin': 'com.example.strength',
    'startMs': t0,
    'endMs': t0 + 600000,
    'offsetSeconds': 7200,
    'exerciseType': 70,
    'title': 'Titel A',
    'notes': 'Notiz B',
    'rpe': rpe,
    'segments':
        segments ??
        [
          [t0, t0 + 60000, 51, 12, 0, 20.0, 9.0],
          [t0 + 60000, t0 + 120000, 44, 0, null, null, null],
          [t0 + 120000, t0 + 180000, 42, 5, null, null, null],
        ],
  };

  Future<HealthRecord> readExercise(Map<String, Object?> record) async {
    answer = (_) => {
      'records': [record],
    };
    final page = await MethodChannelHealthConnect().readPage(
      kind: HealthDataKind.exercise,
      from: DateTime.utc(2023),
      to: DateTime.utc(2024),
    );
    return page.records.single;
  }

  DateTime ms(int v) => DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);

  test('Trainingseinheit: Titel, Notiz, RPE und Abschnitte werden zum HealthRecord', () async {
    final r = await readExercise(exerciseMap());
    expect(r.kind, HealthDataKind.exercise);
    expect(r.exerciseType, 70);
    expect(r.title, 'Titel A');
    expect(r.notes, 'Notiz B');
    expect(r.rpe, 7.5);
    expect(r.segments, hasLength(3));
    final [a, b, c] = r.segments;
    expect(a.start, ms(t0));
    expect(a.end, ms(t0 + 60000));
    expect(a.type, 51);
    expect(a.repetitions, 12);
    expect(a.setIndex, 0);
    expect(a.weightKg, 20.0);
    expect(a.rpe, 9.0);
    expect(
      [b.start, b.end, b.type, b.repetitions, b.setIndex, b.weightKg, b.rpe],
      [ms(t0 + 60000), ms(t0 + 120000), 44, 0, null, null, null],
    );
    expect(
      [c.start, c.end, c.type, c.repetitions, c.setIndex, c.weightKg, c.rpe],
      [ms(t0 + 120000), ms(t0 + 180000), 42, 5, null, null, null],
    );
  });

  test('Trainingseinheit ohne die neuen Schlüssel (älterer nativer Teil) ergibt die Vorgaben', () async {
    final r = await readExercise({
      'id': 'e0',
      'origin': 'com.example.watch',
      'startMs': t0,
      'endMs': t0 + 600000,
      'offsetSeconds': 7200,
      'exerciseType': 56,
    });
    expect(r.exerciseType, 56);
    expect(r.title, isNull);
    expect(r.notes, isNull);
    expect(r.rpe, isNull);
    expect(r.segments, isEmpty);
  });

  Future<HealthRecord> readPlanned(Map<String, Object?> m) async {
    answer = (_) => {
      'records': [m],
      'nextToken': null,
    };
    final page = await MethodChannelHealthConnect().readPage(
      kind: HealthDataKind.plannedExercise,
      from: ms(t0),
      to: ms(t0 + 1000),
    );
    expect(calls.single.arguments['kind'], 'planned_exercise');
    return page.records.single;
  }

  test('geplante Einheit: Datum ohne Uhrzeit, verknüpfte Einheit und Schritte '
      'werden zum HealthRecord', () async {
    final r = await readPlanned({
      'id': 'p1',
      'origin': 'com.example.plan',
      'startMs': t0,
      'endMs': t0 + 3600000,
      'offsetSeconds': 7200,
      'exerciseType': 70,
      'notes': '[strength:legs:moderate]',
      'hasExplicitTime': false,
      'completedId': 'e9',
      'steps': [
        [51, 7],
        [44, null],
        [42, null],
      ],
    });
    expect(r.kind, HealthDataKind.plannedExercise);
    expect(
      (r.id, r.origin, r.start, r.end, r.offsetSeconds),
      ('p1', 'com.example.plan', ms(t0), ms(t0 + 3600000), 7200),
    );
    expect(r.exerciseType, 70);
    expect(r.notes, '[strength:legs:moderate]');
    expect(r.hasExplicitTime, isFalse);
    expect(r.completedId, 'e9');
    expect(r.plannedSteps, const [
      HealthPlannedStep(51, 7),
      HealthPlannedStep(44),
      HealthPlannedStep(42),
    ]);
  });

  test(
    'geplante Einheit ohne die neuen Schlüssel ergibt die Vorgaben',
    () async {
      final r = await readPlanned({
        'id': 'p0',
        'origin': 'com.example.plan',
        'startMs': t0,
        'endMs': t0 + 600000,
        'exerciseType': 13,
      });
      expect(r.hasExplicitTime, isTrue);
      expect(r.completedId, isNull);
      expect(r.plannedSteps, isEmpty);
      expect(r.notes, isNull);
      expect(r.offsetSeconds, isNull);
    },
  );

  test('geplante Einheit: ungültige Einzelwerte werden Vorgaben, ungültige '
      'Schritte entfallen', () async {
    final r = await readPlanned({
      'id': 'p2',
      'origin': 'com.example.plan',
      'startMs': t0,
      'endMs': t0 + 600000,
      'exerciseType': 13,
      'hasExplicitTime': 'nein',
      'completedId': '',
      'steps': [
        [51, 11],
        [51, -1],
        [51, 10],
        [51, 0],
        [51, 7.5],
        ['51', 7],
        [51],
        42,
      ],
    });
    expect(r.hasExplicitTime, isTrue);
    expect(r.completedId, isNull);
    expect(r.plannedSteps, const [
      HealthPlannedStep(51),
      HealthPlannedStep(51),
      HealthPlannedStep(51, 10),
      HealthPlannedStep(51, 0),
      HealthPlannedStep(51),
    ]);
  });

  test('supportedKinds übersetzt die Schlüssel; ohne Methode die sechs '
      'bisherigen Arten', () async {
    answer = (c) => c.method == 'supportedKinds'
        ? ['exercise', 'sleep', 'planned_exercise', 'steps']
        : null;
    final port = MethodChannelHealthConnect();
    expect(await port.supportedKinds(), {
      HealthDataKind.exercise,
      HealthDataKind.sleep,
      HealthDataKind.plannedExercise,
    });
    answer = (_) => throw PlatformException(code: 'error');
    final six = {...HealthDataKind.values}
      ..remove(HealthDataKind.plannedExercise);
    expect(await port.supportedKinds(), six);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await port.supportedKinds(), six);
  });

  test(
    'RPE der Einheit: 0 und 10 bleiben, -0,1, 10,1 und NaN werden null',
    () async {
      expect((await readExercise(exerciseMap(rpe: 0))).rpe, 0);
      expect((await readExercise(exerciseMap(rpe: 0.0))).rpe, 0.0);
      expect((await readExercise(exerciseMap(rpe: 10.0))).rpe, 10.0);
      for (final bad in <Object?>[
        -0.1,
        10.1,
        double.nan,
        double.infinity,
        'sieben',
      ]) {
        final r = await readExercise(exerciseMap(rpe: bad));
        expect(r.rpe, isNull, reason: '$bad');
        // Der Datensatz bleibt mit allen übrigen Werten.
        expect(r.id, 'e1');
        expect(r.title, 'Titel A');
        expect(r.segments, hasLength(3));
      }
    },
  );

  test(
    'Ungültige Abschnitte fehlen, die übrigen und der Datensatz bleiben',
    () async {
      final r = await readExercise(
        exerciseMap(
          segments: [
            [t0, t0 + 1000, 51, 1, 0, 20.0, 8.0], // gültig
            [t0, t0 + 1000, 51, -1, 0, 20.0, 8.0], // -1 Wiederholungen
            [t0, t0 + 1000, 51, 2, 1, -1.0, 8.0], // Gewicht -1
            [t0 + 1000, t0 + 999, 51, 3, 2, 20.0, 8.0], // Ende vor Beginn
            [t0, t0 + 1000, 51, 4, 3, 20.0], // falsche Länge
            [t0, t0 + 1000, 51, 4, 3, 20.0, 8.0, 0], // falsche Länge
            [t0, t0 + 1000, 51, 5, 4, double.nan, 8.0], // Gewicht nicht endlich
            [t0, t0 + 1000, 51, 6, 'x', 20.0, 8.0], // Satznummer kein Int
            'kein Abschnitt',
            [
              t0 + 2000,
              t0 + 2000,
              42,
              0,
              null,
              0.0,
              10.1,
            ], // gültig, RPE -> null
          ],
        ),
      );
      expect(r.id, 'e1');
      expect(r.rpe, 7.5);
      expect(r.segments.map((s) => s.repetitions), [1, 0]);
      expect(r.segments.last.weightKg, 0.0);
      expect(r.segments.last.rpe, isNull);
      expect(r.segments.first.rpe, 8.0);
    },
  );

  test('Titel, Notiz und Werte der Einheit erscheinen in keiner Fehlermeldung und keinem Log (SEC-0001)', () async {
    const secret = 'GEHEIM-7f3a';
    final logged = <String>[];
    final oldDebugPrint = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => logged.add('$m');
    addTearDown(() => debugPrint = oldDebugPrint);
    // Ohne id ist der Datensatz ungültig; die neuen Felder tragen das Geheimnis.
    final bad = {
      ...exerciseMap(
        rpe: 7.25,
        segments: [
          [t0, t0 + 1000, 51, 12, 0, 77.125, 9.0],
        ],
      ),
      'title': 'Titel $secret',
      'notes': 'Notiz $secret',
    }..remove('id');
    Object? error;
    await runZoned(
      () async {
        try {
          await readExercise(bad);
        } on Object catch (e) {
          error = e;
        }
        // Ein gültiger Datensatz mit denselben Feldern loggt ebenfalls nichts.
        await readExercise({...bad, 'id': 'e9'});
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => logged.add(line),
      ),
    );
    expect(
      error,
      isA<HealthReadException>().having(
        (e) => e.error,
        'error',
        HealthReadError.other,
      ),
    );
    final text = '$error';
    for (final v in [secret, '7.25', '77.125', 'Titel', 'Notiz']) {
      expect(text, isNot(contains(v)));
    }
    expect(logged, isEmpty);
  });
}
