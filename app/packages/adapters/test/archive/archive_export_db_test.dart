import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';

import 'archive_fixture.dart';

const String _password = 'synthetisches Testpasswort';
Future<List<Map<String, Object?>>> _decode(File f) async {
  final b = BytesBuilder(copy: false);
  await for (final c in createArchiveCipher(
    offload: inlineOffloadAsync,
  ).decrypt(_password, Stream.value(f.readAsBytesSync()))) {
    b.add(c);
  }
  final text = utf8.decode(gzip.decode(b.takeBytes()));
  return [
    for (final l in text.trimRight().split('\n'))
      jsonDecode(l) as Map<String, Object?>,
  ];
}

List<Map<String, Object?>> _rows(List<Map<String, Object?>> lines, String n) {
  final out = <Map<String, Object?>>[];
  String? cur;
  for (final l in lines) {
    if (l['type'] == 'section') cur = l['name'] as String;
    if (l['type'] == 'row' && cur == n) {
      out.add((l['data']! as Map).cast<String, Object?>());
    }
  }
  return out;
}

bool _hasBytes(Uint8List data, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= data.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (data[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// Alle Dateien unter [dir], die nach [since] geändert wurden; nicht lesbare
/// Ordner (fremde Systemordner im Temp-Verzeichnis) werden übergangen.
Iterable<File> _filesSince(Directory dir, DateTime since) sync* {
  List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } on FileSystemException {
    return;
  }
  for (final e in entries) {
    if (e is Directory) {
      yield* _filesSince(e, since);
    } else if (e is File) {
      try {
        if (e.lastModifiedSync().isAfter(since)) yield e;
      } on FileSystemException {
        continue;
      }
    }
  }
}

/// Findet seit [since] geänderte Dateien unter [roots] (außer unter [skip])
/// mit der Marke im Klartext oder mit gzip-Magie `1f 8b 08` am Dateianfang.
List<String> _leaks(List<Directory> roots, Directory skip, DateTime since) {
  final bad = <String>[];
  for (final root in roots) {
    if (!root.existsSync()) continue;
    for (final e in _filesSince(root, since)) {
      if (e.path.startsWith(skip.path)) continue;
      try {
        if (e.lengthSync() > 200 * 1024 * 1024) continue;
        final data = e.readAsBytesSync();
        if (_hasBytes(data, utf8.encode(fixtureMarker))) {
          bad.add('Marke: ${e.path}');
        }
        if (data.length >= 3 &&
            data[0] == 0x1f &&
            data[1] == 0x8b &&
            data[2] == 8) {
          bad.add('gzip: ${e.path}');
        }
      } on FileSystemException {
        continue;
      }
    }
  }
  return bad;
}

/// Test-Chiffre: beendet den Arbeits-Isolate hart nach dem Kopf, ohne dass
/// dessen catch/finally läuft.
class _DyingCipher implements ArchiveCipher {
  @override
  Stream<Uint8List> encrypt(
    String password,
    Stream<List<int>> plaintext,
  ) async* {
    var n = 0;
    await for (final c in createArchiveCipherInWorker().encrypt(
      password,
      plaintext,
    )) {
      if (n++ >= 1) Isolate.exit();
      yield c;
    }
  }

  @override
  Stream<Uint8List> decrypt(String password, Stream<List<int>> archive) =>
      throw UnimplementedError();
}

ArchiveCipher _dyingCipher() => _DyingCipher();

void main() {
  late Directory work;
  late Directory exportDir;
  late AppDatabase db;
  late FakeFileHandoff handoff;

  setUp(() async {
    work = Directory.systemTemp.createTempSync('wp12b1_db_');
    exportDir = Directory('${work.path}/exports')..createSync();
    handoff = FakeFileHandoff()..directory = exportDir.path;
    db = openPlain('${work.path}/plain.db');
  });
  tearDown(() async {
    await db.close();
    work.deleteSync(recursive: true);
  });

  ArchiveExporter exporter({
    ArchiveCipherFactory cipher = createArchiveCipherInWorker,
  }) => ArchiveExporter(
    source: DriftArchiveSource(db),
    handoff: handoff,
    clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
    cipherFactory: cipher,
    pageSize: 2,
  );

  test('Abschnitte entsprechen den Tabellen der Datenbank (Spalten, Reihenfolge, NOT NULL)', () async {
    final tables =
        (await db
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
                )
                .get())
            .map((r) => r.data['name']! as String)
            .toSet();
    final specTables = {
      for (final s in archiveSections)
        if (!s.isReserved) s.name,
    };
    // Nicht im Archiv: technische Tabelle und Einwilligungen (SEC-0011).
    expect(tables.difference(specTables), {'storage_meta', 'consents'});
    expect(specTables.difference(tables), isEmpty);
    for (final s in archiveSections.where((s) => !s.isReserved)) {
      final info = await db.customSelect('PRAGMA table_info(${s.name})').get();
      expect(
        [for (final r in info) r.data['name']],
        [for (final c in s.columns) c.name],
        reason: s.name,
      );
      for (var i = 0; i < info.length; i++) {
        final notNull = info[i].data['notnull'] == 1 || info[i].data['pk'] == 1;
        expect(
          s.columns[i].nullable,
          !notNull,
          reason: '${s.name}.${s.columns[i].name}',
        );
      }
    }
  });

  test('Rundgang mit echter Kryptografie: alle Tabellen, Einwilligung und Merker fehlen', () async {
    await fillAllTables(db);
    final f = await exporter().export(password: _password);
    expect(exportDir.listSync(), hasLength(1));
    final lines = await _decode(File(f.path!));
    for (final s in archiveSections.where(
      (s) => !s.isReserved && s.name != 'settings',
    )) {
      expect(_rows(lines, s.name), isNotEmpty, reason: s.name);
    }
    expect(_rows(lines, 'reference_performances'), [
      {
        'id': 1,
        'kind': 'race',
        'distance_m': 10000.0,
        'time_s': 3012.5,
        'performed_on': '2026-10-01',
        'created_at_us': 7,
        'run_id': null,
      },
      {
        'id': 2,
        'kind': 'confirmedRun',
        'distance_m': 5000.0,
        'time_s': 1490.0,
        'performed_on': '2026-11-02',
        'created_at_us': 8,
        'run_id': 1,
      },
    ]);
    expect(_rows(lines, 'rejected_suggestions'), [
      {'id': 1, 'run_id': 1},
    ]);
    expect(_rows(lines, 'goals'), [
      {
        'id': 1,
        'type': 'time',
        'distance': 'tenKilometers',
        'target_s': 3000.0,
        'target_date': '2027-03-20',
        'run_days': 21,
        'max_session_s': 3600.0,
        'weekly_cap_s': 14400.0,
        'current_weekly_s': 7200.0,
        'can_run_30': 'yes',
        'hard_session': 1,
        'created_at_us': 9,
      },
    ]);
    expect(_rows(lines, 'plans'), [
      {
        'id': 1,
        'goal_id': 1,
        'created_at_us': 10,
        'valid_from': '2026-11-02',
        'trigger': 'create',
        'reason': 'goalCreated',
        'method': 'plan-rules',
        'method_version': 1,
        'parameter_version': 1,
        'inputs': '{"inputsVersion":1,"anchor":"2026-11-02","startWeeklyMinutes":120,"walkRunWeeks":0,"easyPaceSecondsPerKm":null,"easyRunCount":0,"lastWeekMinutes":null,"achievedShare":null,"walkRunStart":null,"walkRunFrom":null,"intensity":null,"today":"2026-11-02"}',
        'summary': '{"weeks":12,"estimated":true}',
      },
    ]);
    final units = _rows(lines, 'plan_units');
    expect(units, hasLength(3));
    expect(units[0]['run_id'], 1);
    expect(units[0]['pinned'], 1);
    expect(units[0]['kind'], 'walkRun');
    expect(units[1]['run_id'], isNull);
    expect(units[1]['structure'], '[]');
    // Schema 8: Festlegung des Nutzers (Ruhetag) geht mit ins Archiv.
    expect(units[0]['fixed'], 'none');
    expect(units[1]['fixed'], 'day');
    expect(units[1]['pinned'], 1);
    expect(units[2]['kind'], 'easy');
    expect(units[2]['fixed'], 'easyForHard');
    // Warnsignal (Schema 11): die eine Zeile, `run_id` ohne Fremdschlüssel.
    expect(_rows(lines, 'active_warning'), [
      {
        'id': 1,
        'reported_on': '2026-11-18',
        'source': 'run_feedback',
        'run_id': 1,
      },
    ]);
    // Werte bleiben exakt (Typen, NULL, Kennungen).
    expect(_rows(lines, 'runs').single, {
      'id': 1,
      'state': 'finished',
      'started_at_us': 1000,
      'ended_at_us': 2000000000,
      'ended_utc_offset_s': 3600,
      'mode': 'treadmill',
      // Schema 18: Sportart nur bei mode 'sport'.
      'sport': null,
    });
    // Laufbandeinstellungen (WP25, Abschnitt 26): Werte exakt, Steigung unbekannt
    // bleibt null, Stillstand 0.
    expect(_rows(lines, 'treadmill_settings'), [
      {
        'id': 1,
        'run_id': 1,
        'offset_us': 0,
        'speed_mps': 2.5,
        'incline_percent': 1.5,
      },
      {
        'id': 2,
        'run_id': 1,
        'offset_us': 300000000,
        'speed_mps': 3.0,
        'incline_percent': null,
      },
      {
        'id': 3,
        'run_id': 1,
        'offset_us': 600000000,
        'speed_mps': 0.0,
        'incline_percent': 0.0,
      },
    ]);
    // Health Connect (WP32, Abschnitte 27 bis 31): Werte exakt, Zonenversatz
    // mit und ohne (null), ID und Quell-App je Zeile; hc_id des Nachtrags.
    expect(_rows(lines, 'health_sleep_sessions'), [
      {
        'id': 1,
        'hc_id': 'hc-sl-1',
        'origin': 'com.example.sleep',
        'start_us': 1000000,
        'end_us': 28800000000,
        'offset_s': 3600,
      },
      {
        'id': 2,
        'hc_id': 'hc-sl-2',
        'origin': 'com.example.other',
        'start_us': 30000000000,
        'end_us': 31000000000,
        'offset_s': null,
      },
    ]);
    expect(_rows(lines, 'health_sleep_stages'), [
      {
        'id': 1,
        'session_id': 1,
        'start_us': 1000000,
        'end_us': 5000000,
        'stage': 4,
      },
      {
        'id': 2,
        'session_id': 1,
        'start_us': 5000000,
        'end_us': 9000000,
        'stage': 5,
      },
    ]);
    final hv = _rows(lines, 'health_values');
    expect(
      hv.map(
        (r) => [
          r['hc_id'],
          r['origin'],
          r['kind'],
          r['value'],
          r['unit'],
          r['offset_s'],
        ],
      ),
      [
        ['hc-v-1', 'com.example.hrv', 'hrv_rmssd', 42.5, 'ms', 0],
        ['hc-v-2', 'com.example.rhr', 'resting_heart_rate', 55.0, 'bpm', null],
        ['hc-v-3', 'com.example.vo2', 'vo2_max', 48.25, 'ml/min/kg', 7200],
      ],
    );
    expect(_rows(lines, 'health_exercises'), [
      {
        'id': 1,
        'hc_id': 'hc-ex-1',
        'origin': 'com.example.sport',
        'exercise_type': 56,
        'start_us': 1000,
        'end_us': 2000000,
        'offset_s': 3600,
        // Schema 22: Kraftangaben und Stand der Übernahme.
        'rpe': 6.5,
        'strength_area': 'legs',
        'leg_level': 'moderate',
        'auto_state': 'adopted_unseen',
        'auto_day': '2026-11-20',
      },
    ]);
    // Geplante Einheiten (Abschnitt 36, Schema 22): Werte exakt, Boolesches
    // als 0/1, Leeres bleibt null.
    expect(_rows(lines, 'health_planned_exercises'), [
      {
        'id': 1,
        'hc_id': 'hc-plan-1',
        'origin': 'com.example.plan',
        'day': '2026-11-21',
        'start_us': 5000,
        'end_us': 6000,
        'offset_s': 3600,
        'has_explicit_time': 1,
        'exercise_type': 70,
        'strength_area': 'legs',
        'leg_level': 'hard',
        'completed_hc_id': null,
      },
      {
        'id': 2,
        'hc_id': 'hc-plan-2',
        'origin': 'com.example.plan',
        'day': '2026-11-19',
        'start_us': 7000,
        'end_us': 7000,
        'offset_s': null,
        'has_explicit_time': 0,
        'exercise_type': 56,
        'strength_area': null,
        'leg_level': null,
        'completed_hc_id': 'hc-ex-1',
      },
    ]);
    expect(_rows(lines, 'health_exercise_heart_rates'), [
      {'id': 1, 'exercise_id': 1, 'time_us': 1000, 'bpm': 120},
      {'id': 2, 'exercise_id': 1, 'time_us': 61000000, 'bpm': 150},
    ]);
    expect(
      [
        for (final r in _rows(lines, 'manual_trainings'))
          '${r['hc_id']}:${r['hc_auto']}',
      ],
      ['null:0', 'hc-ex-1:1'],
    );
    // Morgenmessungen (WP33, Abschnitte 32 und 33): Werte exakt, BLOB als
    // Hex-Text, Unbekanntes bleibt null, Merkmale als 0/1.
    expect(_rows(lines, 'morning_measurements'), [
      {
        'id': 1,
        'measured_at_us': 5000,
        'utc_offset_s': 3600,
        'posture': 'lying',
        'device_manufacturer': 'Testhersteller',
        'device_model': 'Testmodell',
        'method': 'camera-ppg',
        'method_version': 2,
        'quality': 'good',
        'resting_hr_bpm': 52.3,
        'rmssd_ms': 41.5,
        'timing_noise_ms': 12.25,
        'sleep_band': 'from6to7',
        'before_validation': 1,
        'outside_window': 0,
        'camera_ibi': '00608944',
        'window_start_s': 5.0,
        'window_end_s': 65.0,
        'rest_skipped_after_s': 37.5,
        'unusable_reason': null,
        'chosen': 1,
      },
      {
        'id': 2,
        'measured_at_us': 6000,
        'utc_offset_s': -12600,
        'posture': 'sitting',
        'device_manufacturer': 'Testhersteller',
        'device_model': 'Testmodell',
        'method': 'camera-ppg',
        'method_version': 1,
        'quality': 'limited',
        'resting_hr_bpm': 60.1,
        'rmssd_ms': null,
        'timing_noise_ms': null,
        'sleep_band': null,
        'before_validation': 0,
        'outside_window': 1,
        'camera_ibi': '',
        'window_start_s': null,
        'window_end_s': null,
        'rest_skipped_after_s': null,
        'unusable_reason': null,
        'chosen': 0,
      },
      {
        'id': 3,
        'measured_at_us': 7000,
        'utc_offset_s': 0,
        'posture': 'lying',
        'device_manufacturer': 'Testhersteller',
        'device_model': 'Testmodell',
        'method': 'camera-ppg',
        'method_version': 2,
        'quality': 'unusable',
        'resting_hr_bpm': null,
        'rmssd_ms': null,
        'timing_noise_ms': null,
        'sleep_band': null,
        'before_validation': 0,
        'outside_window': 0,
        'camera_ibi': '',
        'window_start_s': null,
        'window_end_s': null,
        'rest_skipped_after_s': null,
        'unusable_reason': 'noFinger',
        'chosen': 0,
      },
    ]);
    // Rohsignal (WP37, Abschnitt 34): Schlüssel measurement_id, BLOB als Hex
    // (ein Bild = 280 Byte = 560 Hex-Zeichen), Unbekanntes null.
    expect(_rows(lines, 'morning_raw_signals'), [
      {
        'measurement_id': 1,
        'frame_count': 1,
        'frames': '00' * 280,
        'exposure_time_ns': 16666666,
        'iso': 100,
        'timestamp_source': 'realtime',
        'rolling_shutter_skew_ns': null,
        'torch_strength': 1,
        'frame_gap_count': 0,
        'frame_gap_total_s': 0.0,
        'saturated_fraction': null,
        'camera_id': '0',
        'physical_camera_id': '2',
        'focal_length_mm': 2.2,
        // Schema 17: ISP-Werte (ein Bild = 152 Byte) und gesetzte Schalter.
        'isp_frames': '00' * 152,
        'diag_noise_reduction_off': 0,
        'diag_edge_off': 1,
        'diag_awb_fixed': 1,
        'diag_tonemap_linear': 0,
        'diag_shading_off': 0,
        'diag_awb_variant': 'lock',
      },
    ]);
    expect(
      [for (final r in _rows(lines, 'known_devices')) r['last_used_at_us']],
      [7],
    );
    expect(_rows(lines, 'morning_rr_packets'), [
      {
        'id': 1,
        'measurement_id': 1,
        'time_us': 5001,
        'source': 'strap',
        'rr': '0004ffff0000',
      },
      {
        'id': 2,
        'measurement_id': 1,
        'time_us': 5002,
        'source': 'strap2',
        'rr': '0004',
      },
    ]);
    final cv = _rows(lines, 'computed_values');
    expect(cv.map((r) => r['role']), ['original', 'current', 'original']);
    expect(cv[0]['value_real'], isNull);
    expect(cv[0]['unavailable_reason'], 'insufficientData');
    expect(cv[0]['hr_rest_bpm'], isNull);
    expect(cv[0]['hr_max_bpm'], 190);
    expect(cv[1]['hr_max_is_estimated'], 0);
    expect(cv[0]['value_key'], 'zone_time.unbekannt');
    expect(cv[2]['day'], '2026-11-07');
    expect(cv[2]['run_id'], isNull);
    expect(_rows(lines, 'value_sections').single['computed_value_id'], 1);
    expect(
      _rows(lines, 'rated_sections').single['meets_heart_rate_gap_rule'],
      1,
    );
    expect(_rows(lines, 'rated_sections').single['gps_gaps'], '[]');
    // Archiviert: die vier load.*-Einstellungen; die technischen Merker
    // (unbestätigte Wahl, Faktor-Angebot, abgelehnter Faktor) fehlen.
    expect(
      [for (final r in _rows(lines, 'settings')) r['key']],
      [
        'load.all_recorded',
        'load.coefficients',
        'load.factor',
        'load.profile',
        // Ruhepuls-Herkunft (FR-0214): Haltung, Zeitpunkt, Quelle.
        'resting_hr.measured_at',
        'resting_hr.posture',
        'resting_hr.source',
        'unit.pace',
      ],
    );
    for (final merker in const [
      'load.profile_pending',
      'load.coefficients_pending',
      'load.factor_pending',
      'load.factor_declined',
    ]) {
      expect(jsonEncode(lines), isNot(contains(merker)));
    }
    final all = jsonEncode(lines);
    expect(all, isNot(contains(fixtureConsentMarker)));
    expect(all, isNot(contains('consents')));
    expect(all, isNot(contains('technisch')));
    expect(lines.last['type'], 'end');
  });

  test(
    'keine Marke im Klartext und keine gzip-Datei in Export- und Temp-Ordner',
    () async {
      final started = DateTime.now().subtract(const Duration(seconds: 2));
      await fillAllTables(db);
      await sql(
        db,
        "INSERT INTO settings VALUES ('marke', '$fixtureMarker', 1)",
      );
      await sql(db, "UPDATE known_devices SET display_name = '$fixtureMarker'");
      final f = await exporter().export(password: _password);
      final head = File(f.path!).openSync();
      final magic = head.readSync(8);
      head.closeSync();
      expect(utf8.decode(magic), 'RUNARCHV');
      // Regel für alle Testdateien des Pakets: Keine legt Dateien mit
      // fixtureMarker oder fixtureConsentMarker im Klartext unter systemTemp
      // ab (sondern unter .dart_tool), denn die Dateien laufen gleichzeitig
      // und diese Prüfung durchsucht ganz systemTemp.
      // Nur die Test-Datenbank ist ausgenommen (unverschlüsselt; der Präfix
      // deckt -wal/-shm/-journal). Exportordner und .part werden mitgeprüft.
      expect(
        _leaks(
          [exportDir, Directory.systemTemp],
          Directory('${work.path}/plain.db'),
          started,
        ),
        isEmpty,
      );
      // Selbstprüfung: Die Suche findet die Marke im Klartext der Datenbank.
      expect(_leaks([work], Directory('/nonexistent'), started), isNotEmpty);
    },
  );

  test('Arbeits-Isolate stirbt: keine .part, Fehler ohne Inhalte', () async {
    await fillAllTables(db);
    await sql(db, "UPDATE known_devices SET display_name = '$fixtureMarker'");
    Object? error;
    try {
      await exporter(cipher: _dyingCipher).export(password: _password);
    } catch (e) {
      error = e;
    }
    expect(error, isA<ArchiveExportException>());
    expect(
      (error! as ArchiveExportException).failure,
      ArchiveExportFailure.writeFailed,
    );
    expect(error.toString(), isNot(contains(fixtureMarker)));
    expect(error.toString(), isNot(contains(_password)));
    expect(exportDir.listSync(), isEmpty);
  });

  test('Fehler mitten im Strom: keine Datei im Exportordner', () async {
    await fillAllTables(db);
    await db.close();
    db = openPlain('${work.path}/plain.db');
    final src = _FailingSource(DriftArchiveSource(db), failAt: 6);
    await expectLater(
      ArchiveExporter(
        source: src,
        handoff: handoff,
        clock: FakeClock(DateTime.utc(2026, 11, 7)),
        cipherFactory: createArchiveCipherInWorker,
        pageSize: 2,
      ).export(password: _password),
      throwsA(isA<ArchiveExportException>()),
    );
    expect(exportDir.listSync(), isEmpty);
  });

  test('Kennungen und Grenze: später hinzugekommene Zeilen fehlen', () async {
    await fillAllTables(db);
    final src = _LateInsertSource(DriftArchiveSource(db), db);
    final f = await ArchiveExporter(
      source: src,
      handoff: handoff,
      clock: FakeClock(DateTime.utc(2026, 11, 7)),
      cipherFactory: createArchiveCipherInWorker,
      pageSize: 2,
    ).export(password: _password);
    final lines = await _decode(File(f.path!));
    expect(_rows(lines, 'laps'), hasLength(1));
    expect(_rows(lines, 'runs'), hasLength(1));
  });

  test(
    'Messung: 50 synthetische Läufe (nur mit WP12_MEASURE=1)',
    () async {
      final sw = Stopwatch()..start();
      await db.transaction(() async {
        for (var r = 1; r <= 50; r++) {
          await sql(
            db,
            "INSERT INTO runs (state, started_at_us, ended_at_us, ended_utc_offset_s) VALUES ('finished', ${r * 10000000000}, ${r * 10000000000 + 1800000000}, 3600)",
          );
          String cte(int n) =>
              'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<$n) ';
          final base = r * 10000000000;
          await sql(
            db,
            '${cte(1800)}INSERT INTO raw_positions (run_id, time_us, source, state, latitude_deg, longitude_deg, accuracy_m, speed_mps, speed_accuracy_mps, vertical_accuracy_m) SELECT $r, $base + i*1000000, \'gps\', \'present\', 52.0 + abs(random()) % 100000 / 1e6, 13.0 + abs(random()) % 100000 / 1e6, 3.5 + abs(random()) % 100 / 10.0, 2.5 + abs(random()) % 100 / 100.0, 0.5, 2.0 FROM n',
          );
          await sql(
            db,
            '${cte(1800)}INSERT INTO raw_heart_rates (run_id, time_us, source, state, bpm, contact) SELECT $r, $base + i*1000000, \'strap\', \'present\', 120 + abs(random()) % 60, \'good\' FROM n',
          );
          await sql(
            db,
            '${cte(1800)}INSERT INTO raw_altitudes (run_id, time_us, source, state, altitude_m, vertical_accuracy_m) SELECT $r, $base + i*1000000, \'gps\', \'present\', 30.0 + abs(random()) % 5000 / 100.0, 3.0 FROM n',
          );
          await sql(
            db,
            '${cte(600)}INSERT INTO raw_steps (run_id, time_us, source, state, step_count) SELECT $r, $base + i*3000000, \'phone\', \'present\', i FROM n',
          );
          await sql(
            db,
            '${cte(1800)}INSERT INTO preprocessed_samples (run_id, channel, raw_id, time_us, state) SELECT $r, \'position\', i, $base + i*1000000, \'present\' FROM n',
          );
          await sql(
            db,
            '${cte(1800)}INSERT INTO preprocessed_samples (run_id, channel, raw_id, time_us, state) SELECT $r, \'heart_rate\', i, $base + i*1000000, \'present\' FROM n',
          );
          await sql(
            db,
            '${cte(6)}INSERT INTO laps (run_id, lap_index, marked_at_us, lap_time_s) SELECT $r, i, $base + i*300000000, 300.0 + i FROM n',
          );
        }
      });
      final built = sw.elapsed;
      final rowsN =
          (await db
                  .customSelect(
                    'SELECT (SELECT count(*) FROM raw_positions) + (SELECT count(*) FROM raw_heart_rates) + (SELECT count(*) FROM raw_altitudes) + (SELECT count(*) FROM raw_steps) + (SELECT count(*) FROM preprocessed_samples) AS c',
                  )
                  .get())
              .single
              .data['c'];
      sw.reset();
      final f = await exporter().export(password: _password);
      final took = sw.elapsed;
      // ignore: avoid_print
      print(
        'MESSUNG 50 Läufe: Aufbau ${built.inMilliseconds} ms, $rowsN Zeilen, '
        'Export ${took.inMilliseconds} ms, Datei ${File(f.path!).lengthSync()} Byte',
      );
      final end = (await _decode(File(f.path!))).last['rows']! as Map;
      expect(end['runs'], 50);
      expect(end['raw_positions'], 90000);
      expect(end['preprocessed_samples'], 180000);
    },
    skip: Platform.environment['WP12_MEASURE'] == null
        ? 'nur auf Anforderung'
        : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

class _FailingSource implements ArchiveSource {
  _FailingSource(this._inner, {required this.failAt});
  final ArchiveSource _inner;
  final int failAt;

  @override
  Future<ArchiveSnapshot> open() async =>
      _FailingSnapshot(await _inner.open(), failAt);
}

class _FailingSnapshot implements ArchiveSnapshot {
  _FailingSnapshot(this._inner, this.failAt);
  final ArchiveSnapshot _inner;
  final int failAt;
  int _n = 0;

  @override
  Future<List<Map<String, Object?>>> readPage(
    ArchiveSectionSpec section, {
    Object? after,
    required int limit,
  }) {
    if (++_n == failAt) throw StateError('Lesefehler (Test)');
    return _inner.readPage(section, after: after, limit: limit);
  }
}

/// Fügt nach dem Öffnen des Stands eine Runde hinzu (Aufnahme läuft weiter).
class _LateInsertSource implements ArchiveSource {
  _LateInsertSource(this._inner, this._db);
  final ArchiveSource _inner;
  final AppDatabase _db;

  @override
  Future<ArchiveSnapshot> open() async {
    final s = await _inner.open();
    await sql(
      _db,
      'INSERT INTO laps (run_id, lap_index, marked_at_us, lap_time_s) VALUES (1, 2, 11, 301.0)',
    );
    await sql(
      _db,
      "INSERT INTO runs VALUES (2, 'active', 5000, NULL, NULL, 'gps', NULL)",
    );
    return s;
  }
}
