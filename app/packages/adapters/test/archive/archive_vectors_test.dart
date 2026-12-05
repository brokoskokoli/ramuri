// Prüft den Archiv-Adapter gegen Vektoren einer unabhängigen Umsetzung in
// Python (`tool/archive_vectors/make_vectors.py`, nur aus
// `docs/contracts/archive.md` geschrieben). Alle Daten sind synthetisch.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:flutter_test/flutter_test.dart';

const _dir = 'test/archive/vectors';

Uint8List _hex(String h) => Uint8List.fromList([
  for (var i = 0; i < h.length; i += 2)
    int.parse(h.substring(i, i + 2), radix: 16),
]);

String _toHex(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Future<Uint8List> _collect(Stream<Uint8List> s) async {
  final b = BytesBuilder(copy: false);
  await for (final c in s) {
    b.add(c);
  }
  return b.takeBytes();
}

Uint8List _read(String name) => File('$_dir/$name').readAsBytesSync();

/// Zerlegt Bytes in ungleich große Teile (Stückgrenzen liegen nie auf Teilgrenzen).
Stream<List<int>> _pieces(Uint8List b, [int size = 7919]) async* {
  for (var i = 0; i < b.length; i += size) {
    yield b.sublist(i, i + size > b.length ? b.length : i + size);
  }
}

Future<String> _sha(List<int> b) async =>
    _toHex((await Sha256().hash(b)).bytes);

const _failures = {
  'wrong_password_or_start_damaged': ArchiveFailure.wrongPasswordOrDamaged,
  'corrupt': ArchiveFailure.damaged,
  'unknown_version': ArchiveFailure.unsupportedVersion,
  'unsupported_parameters': ArchiveFailure.unsupportedParameters,
  'not_an_archive': ArchiveFailure.notAnArchive,
};

void main() {
  final meta = jsonDecode(
    File('$_dir/vectors.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final vectors = (meta['vectors'] as List).cast<Map<String, dynamic>>();
  final positive = vectors.where((v) => v['expect'] == 'ok').toList();
  // `layer: content`: Rahmen und Kryptografie gültig, der Inhalt wird vom Leser
  // abgelehnt (archive_import_vectors_test.dart), nicht von der Verschlüsselung.
  final negative = vectors
      .where((v) => v['expect'] != 'ok' && v['layer'] != 'content')
      .toList();

  test('Fixture ist vollständig (Mindestumfang)', () {
    expect(
      positive.map((v) => v['name']),
      containsAll([
        'empty',
        'short',
        'exact_65536',
        'exact_65537',
        'multi_150k',
        'archive_small',
      ]),
    );
    expect(negative.length, greaterThanOrEqualTo(10));
  });

  group('Schlüsselableitung gegen Python', () {
    for (final v in positive) {
      test('${v['name']}: Argon2id-Schlüssel', () async {
        final key = await CryptographyArchiveKdf().deriveKey(
          password: _hex(v['password_utf8_hex'] as String),
          salt: _hex(v['salt_hex'] as String),
          params: ArchiveHeader.params,
        );
        expect(_toHex(key), v['key_hex']);
      });
    }
  });

  group('Dart entschlüsselt die Vektoren', () {
    for (final v in positive) {
      test('${v['name']}', () async {
        final file = _read(v['file'] as String);
        expect(file.length, v['file_len']);
        final cipher = createArchiveCipher();
        final plain = await _collect(
          cipher.decrypt(v['password'] as String, _pieces(file)),
        );
        expect(plain.length, v['plaintext_len']);
        expect(await _sha(plain), v['plaintext_sha256']);
        expect(plain, _read(v['plaintext_file'] as String));
      });
    }

    test('archive_small: gzip, JSON Lines, 19 Abschnitte', () async {
      final v = positive.firstWhere((v) => v['name'] == 'archive_small');
      final plain = await _collect(
        createArchiveCipher().decrypt(
          v['password'] as String,
          Stream.value(_read(v['file'] as String)),
        ),
      );
      final text = utf8.decode(gzip.decode(plain));
      expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
      final lines = const LineSplitter().convert(text);
      expect(text.endsWith('\n'), isTrue);
      final first = jsonDecode(lines.first) as Map<String, dynamic>;
      expect(first, {
        'type': 'manifest',
        'format': 1,
        'schema_version': 4,
        'created_at_us': 1793000000000000,
      });
      final sections = [
        for (final l in lines)
          if ((jsonDecode(l) as Map)['type'] == 'section')
            (jsonDecode(l) as Map)['name'],
      ];
      expect(sections.length, 19);
      final end = jsonDecode(lines.last) as Map<String, dynamic>;
      expect((end['rows'] as Map).keys.toList(), sections);
      expect(end['rows'], v['row_counts']);
      expect(text, contains('zukunft_kennzahl_'));
      expect(text, contains('"role":"original"'));
      expect(text, contains('"role":"current"'));
    });
  });

  test(
    'archive_v2: Format 2, Schema 5, 21 Abschnitte inkl. run_feedback',
    () async {
      final v = positive.firstWhere((v) => v['name'] == 'archive_v2');
      final plain = await _collect(
        createArchiveCipher().decrypt(
          v['password'] as String,
          Stream.value(_read(v['file'] as String)),
        ),
      );
      expect(_read(v['file'] as String)[9], 2);
      final text = utf8.decode(gzip.decode(plain));
      expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
      final lines = const LineSplitter().convert(text);
      expect(jsonDecode(lines.first), {
        'type': 'manifest',
        'format': 2,
        'schema_version': 5,
        'created_at_us': 1793000000000000,
      });
      final sections = [
        for (final l in lines)
          if ((jsonDecode(l) as Map)['type'] == 'section')
            (jsonDecode(l) as Map)['name'],
      ];
      expect(sections.length, 21);
      expect(sections.sublist(16, 18), ['run_feedback', 'manual_trainings']);
      final end = jsonDecode(lines.last) as Map<String, dynamic>;
      expect(end['rows'], v['row_counts']);
    },
  );

  test(
    'archive_v2_s6: Format 2, Schema 6, 23 Abschnitte inkl. Referenzleistungen',
    () async {
      final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s6');
      final plain = await _collect(
        createArchiveCipher().decrypt(
          v['password'] as String,
          Stream.value(_read(v['file'] as String)),
        ),
      );
      expect(_read(v['file'] as String)[9], 2);
      final text = utf8.decode(gzip.decode(plain));
      expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
      final lines = const LineSplitter().convert(text);
      expect(jsonDecode(lines.first), {
        'type': 'manifest',
        'format': 2,
        'schema_version': 6,
        'created_at_us': 1793000000000000,
      });
      final sections = [
        for (final l in lines)
          if ((jsonDecode(l) as Map)['type'] == 'section')
            (jsonDecode(l) as Map)['name'],
      ];
      expect(sections.length, 23);
      expect(sections.sublist(21), [
        'reference_performances',
        'rejected_suggestions',
      ]);
      final end = jsonDecode(lines.last) as Map<String, dynamic>;
      expect(end['rows'], v['row_counts']);
      expect(end['rows']['reference_performances'], 3);
    },
  );

  test('archive_v2_s7: Format 2, Schema 7, 24 Abschnitte, Ziel, Plan und Einheiten', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s7');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = const LineSplitter().convert(text);
    expect(jsonDecode(lines.first), {
      'type': 'manifest',
      'format': 2,
      'schema_version': 7,
      'created_at_us': 1793000000000000,
    });
    final sections = [
      for (final l in lines)
        if ((jsonDecode(l) as Map)['type'] == 'section')
          (jsonDecode(l) as Map)['name'],
    ];
    expect(sections.length, 24);
    expect(sections.sublist(18, 21), ['goals', 'plans', 'active_warning']);
    expect(sections.last, 'plan_units');
    final end = jsonDecode(lines.last) as Map<String, dynamic>;
    expect(end['rows'], v['row_counts']);
    expect(end['rows']['goals'], 1);
    expect(end['rows']['plans'], 1);
    expect(end['rows']['plan_units'], 2);
    expect(end['rows']['active_warning'], 0);
  });

  test('archive_v2_s8: Format 2, Schema 8, plan_units mit fixed', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s8');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 8);
    final units = [
      for (final l in lines)
        if (l['type'] == 'row' && (l['data'] as Map).containsKey('pinned'))
          l['data'] as Map,
    ];
    expect(
      [for (final u in units) u['fixed']],
      ['none', 'day', 'kind', 'easyForHard'],
    );
    expect(lines.last['rows'], v['row_counts']);
    expect(lines.last['rows']['plan_units'], 4);
  });

  test('archive_v2_s12: Format 2, Schema 12, health_* (Abschnitte 27 bis 31) und manual_trainings.hc_id', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s12');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 12);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 31);
    expect(sections.sublist(26), [
      'health_sleep_sessions',
      'health_sleep_stages',
      'health_values',
      'health_exercises',
      'health_exercise_heart_rates',
    ]);
    expect(lines.last['rows']['health_sleep_sessions'], 2);
    expect(lines.last['rows']['health_sleep_stages'], 2);
    expect(lines.last['rows']['health_values'], 3);
    expect(lines.last['rows']['health_exercises'], 1);
    expect(lines.last['rows']['health_exercise_heart_rates'], 2);
    final trainings = [
      for (final l in lines)
        if (l['type'] == 'row' &&
            (l['data'] as Map).containsKey('duration_s') &&
            (l['data'] as Map).containsKey('hc_id'))
          (l['data'] as Map)['hc_id'],
    ];
    expect(trainings, [null, 'hc-ex-1']);
  });

  test('archive_v2_s13: Format 2, Schema 13, morning_measurements und morning_rr_packets (Abschnitte 32 und 33)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s13');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 13);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 33);
    expect(sections.sublist(31), [
      'morning_measurements',
      'morning_rr_packets',
    ]);
    Iterable<Map> rowsOf(String name) sync* {
      String? cur;
      for (final l in lines) {
        if (l['type'] == 'section') cur = l['name'] as String;
        if (l['type'] == 'row' && cur == name) yield l['data'] as Map;
      }
    }

    final m = rowsOf('morning_measurements').toList();
    expect(m.length, 2);
    expect(m.first.keys.toList(), [
      'id',
      'measured_at_us',
      'utc_offset_s',
      'posture',
      'device_manufacturer',
      'device_model',
      'method',
      'method_version',
      'quality',
      'resting_hr_bpm',
      'rmssd_ms',
      'timing_noise_ms',
      'sleep_band',
      'before_validation',
      'outside_window',
      'camera_ibi',
    ]);
    expect(m.map((r) => r['posture']), ['lying', 'sitting']);
    expect(m.map((r) => r['rmssd_ms']), [41.5, null]);
    expect(m.map((r) => r['utc_offset_s']), [3600, -12600]);
    expect(m.map((r) => r['before_validation']), [1, 0]);
    // float32 LE: 1100.5, 1180.25, 1150.0 und leer.
    expect(m.map((r) => r['camera_ibi']), ['009089440088934400c08f44', '']);
    final rr = rowsOf('morning_rr_packets').toList();
    expect(rr.map((r) => r['rr']), ['00040000ffff0002', 'e803']);
    expect(rr.every((r) => r['measurement_id'] == 1), isTrue);
    expect(lines.last['rows'], v['row_counts']);
    expect(lines.last['rows']['morning_measurements'], 2);
    expect(lines.last['rows']['morning_rr_packets'], 2);
  });

  test('archive_v2_s14: Format 2, Schema 14, morning_raw_signals (Abschnitt 34) und die neuen Spalten', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s14');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 14);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 34);
    expect(sections.last, 'morning_raw_signals');
    Iterable<Map> rowsOf(String name) sync* {
      String? cur;
      for (final l in lines) {
        if (l['type'] == 'section') cur = l['name'] as String;
        if (l['type'] == 'row' && cur == name) yield l['data'] as Map;
      }
    }

    final m = rowsOf('morning_measurements').toList();
    expect(m.map((r) => r['quality']), ['good', 'limited', 'unusable']);
    expect(m.map((r) => r['resting_hr_bpm']), [52.3, 60.1, null]);
    expect(m.map((r) => r['window_start_s']), [5.0, null, null]);
    expect(m.map((r) => r['window_end_s']), [65.0, null, null]);
    expect(m.map((r) => r['rest_skipped_after_s']), [37.5, null, null]);
    expect(m.map((r) => r['unusable_reason']), [null, null, 'noFinger']);
    expect(m.first.keys.toList().sublist(16), [
      'window_start_s',
      'window_end_s',
      'rest_skipped_after_s',
      'unusable_reason',
    ]);
    final d = rowsOf('known_devices').toList();
    expect(d.map((r) => r['last_used_at_us']), [1792003600000000, null]);
    final raw = rowsOf('morning_raw_signals').toList();
    expect(raw.length, 1);
    expect(raw.single['measurement_id'], 1);
    expect(raw.single['frame_count'], 3);
    // 3 Bilder x 35 float64 = 840 Byte = 1680 Hex-Zeichen.
    expect((raw.single['frames'] as String).length, 1680);
    expect(raw.single['saturated_fraction'], null);
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s15: Format 2, Schema 15, verwendete Kamera im Rohsignal (Abschnitt 34)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s15');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 15);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 34);
    expect(sections.last, 'morning_raw_signals');
    final raw = [
      for (final (i, l) in lines.indexed)
        if (l['type'] == 'row' &&
            i > lines.lastIndexWhere((l) => l['type'] == 'section'))
          l['data'] as Map,
    ];
    expect(raw.map((r) => r['measurement_id']), [1, 2]);
    // Die neuen Spalten stehen am Zeilenende (Spalten 12 bis 14).
    expect(raw.first.keys.toList().sublist(11), [
      'camera_id',
      'physical_camera_id',
      'focal_length_mm',
    ]);
    expect(raw.map((r) => r['camera_id']), ['0', '1']);
    expect(raw.map((r) => r['physical_camera_id']), ['2', null]);
    expect(raw.map((r) => r['focal_length_mm']), [2.2, null]);
    // 1 Bild x 35 float64 = 280 Byte = 560 Hex-Zeichen.
    expect((raw.last['frames'] as String).length, 560);
    expect(lines.last['rows'], v['row_counts']);
    expect(lines.last['rows']['morning_raw_signals'], 2);
  });

  test('archive_v2_s16: Format 2, Schema 16, gewählte Morgenmessung (Abschnitt 32)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s16');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['format'], 2);
    expect(lines.first['schema_version'], 16);
    final start = lines.indexWhere(
      (l) => l['type'] == 'section' && l['name'] == 'morning_measurements',
    );
    final morning = [
      for (final l
          in lines.skip(start + 1).takeWhile((l) => l['type'] == 'row'))
        l['data'] as Map,
    ];
    expect(morning.map((r) => r['id']), [1, 2, 3]);
    // Die neue Spalte steht am Zeilenende.
    expect(morning.first.keys.last, 'chosen');
    expect(morning.map((r) => r['chosen']), [1, 0, 0]);
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s17: Format 2, Schema 17, ISP-Werte und Schalter (Abschnitt 34)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s17');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['format'], 2);
    expect(lines.first['schema_version'], 17);
    final start = lines.indexWhere(
      (l) => l['type'] == 'section' && l['name'] == 'morning_raw_signals',
    );
    final raw = [
      for (final l
          in lines.skip(start + 1).takeWhile((l) => l['type'] == 'row'))
        l['data'] as Map,
    ];
    expect(raw.map((r) => r['measurement_id']), [1, 2]);
    // Die neuen Spalten stehen am Zeilenende.
    expect(raw.first.keys.toList().sublist(14), [
      'isp_frames',
      'diag_noise_reduction_off',
      'diag_edge_off',
      'diag_awb_fixed',
      'diag_tonemap_linear',
      'diag_shading_off',
      'diag_awb_variant',
    ]);
    // Drei Bilder je 19 float64 = 456 Byte; Bild 3 ohne Ergebnis (NaN).
    final isp = raw.first['isp_frames'] as String;
    expect(isp.length, 3 * 152 * 2);
    final bytes = Uint8List.fromList([
      for (var k = 0; k < isp.length; k += 2)
        int.parse(isp.substring(k, k + 2), radix: 16),
    ]);
    final d = ByteData.sublistView(bytes);
    expect(d.getFloat64(0, Endian.little), 1.5);
    expect(d.getFloat64(152, Endian.little).isNaN, isTrue);
    for (var i = 0; i < 19; i++) {
      expect(d.getFloat64(304 + i * 8, Endian.little).isNaN, isTrue);
    }
    expect(raw.first['diag_noise_reduction_off'], 1);
    expect(raw.first['diag_awb_fixed'], 1);
    expect(raw.first['diag_awb_variant'], 'matrix');
    expect(raw[1]['isp_frames'], isNull);
    expect(raw[1]['diag_awb_fixed'], 0);
    expect(raw[1]['diag_awb_variant'], isNull);
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s18: Format 2, Schema 18, Sporteinheiten mit runs.sport (Abschnitt 1)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s18');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['format'], 2);
    expect(lines.first['schema_version'], 18);
    final start = lines.indexWhere(
      (l) => l['type'] == 'section' && l['name'] == 'runs',
    );
    final runs = [
      for (final l
          in lines.skip(start + 1).takeWhile((l) => l['type'] == 'row'))
        l['data'] as Map,
    ];
    // Die neue Spalte steht am Zeilenende.
    expect(runs.first.keys.last, 'sport');
    expect(
      [for (final r in runs) '${r['id']}:${r['mode']}:${r['sport']}'],
      [
        '1:gps:null',
        '7:treadmill:null',
        '20:sport:rope',
        '21:sport:cycling',
        '22:sport:rowing',
        '23:sport:other',
      ],
    );
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s22: Format 2, Schema 22, Merker, Kraftangaben und geplante Einheit (Abschnitt 36)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s22');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['format'], 2);
    expect(lines.first['schema_version'], 22);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections, hasLength(36));
    expect(sections.last, 'health_planned_exercises');
    List<Map> rows(String name) {
      final start = lines.indexWhere(
        (l) => l['type'] == 'section' && l['name'] == name,
      );
      return [
        for (final l
            in lines.skip(start + 1).takeWhile((l) => l['type'] == 'row'))
          l['data'] as Map,
      ];
    }

    expect(
      [
        for (final r in rows('manual_trainings'))
          '${r['hc_id']}:${r['hc_auto']}',
      ],
      ['null:0', 'hc-ex-1:1', 'null:0', 'null:0', 'null:0', 'null:0'],
    );
    final ex = rows('health_exercises').single;
    expect(
      [
        ex['rpe'],
        ex['strength_area'],
        ex['leg_level'],
        ex['auto_state'],
        ex['auto_day'],
      ],
      [6.5, 'legs', 'moderate', 'adopted_unseen', '2026-11-19'],
    );
    final plan = rows('health_planned_exercises').single;
    expect(plan['day'], '2026-11-21');
    expect(plan['has_explicit_time'], 1);
    expect(plan['strength_area'], 'upper');
    expect(plan['completed_hc_id'], isNull);
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s21: Format 2, Schema 21, morning_legs mit den Stufen 1, 3 und 5 (Abschnitt 35)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s21');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['format'], 2);
    expect(lines.first['schema_version'], 21);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections, hasLength(35));
    expect(sections.last, 'morning_legs');
    final start = lines.indexWhere(
      (l) => l['type'] == 'section' && l['name'] == 'morning_legs',
    );
    final legs = [
      for (final l
          in lines.skip(start + 1).takeWhile((l) => l['type'] == 'row'))
        l['data'] as Map,
    ];
    expect(
      [for (final r in legs) '${r['day']}:${r['level']}'],
      ['2026-11-01:1', '2026-11-12:3', '${v['today']}:5'],
    );
    expect(lines.last['rows'], v['row_counts']);
  });

  test('archive_v2_s11: Format 2, Schema 11, active_warning mit einer Zeile (Abschnitt 21)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s11');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 11);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 26);
    expect(sections[20], 'active_warning');
    final rows = [
      for (final l in lines)
        if (l['type'] == 'row' && (l['data'] as Map).containsKey('reported_on'))
          l['data'] as Map,
    ];
    expect(rows, [
      {
        'id': 1,
        'reported_on': '2026-11-18',
        'source': 'run_feedback',
        'run_id': 7,
      },
    ]);
    expect(lines.last['rows'], v['row_counts']);
    expect(lines.last['rows']['active_warning'], 1);
  });

  test(
    'archive_v2_s9: Format 2, Schema 9, raw_rr_packets (Abschnitt 25)',
    () async {
      final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s9');
      final plain = await _collect(
        createArchiveCipher().decrypt(
          v['password'] as String,
          Stream.value(_read(v['file'] as String)),
        ),
      );
      expect(_read(v['file'] as String)[9], 2);
      final text = utf8.decode(gzip.decode(plain));
      expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
      final lines = [
        for (final l in const LineSplitter().convert(text))
          jsonDecode(l) as Map<String, dynamic>,
      ];
      expect(lines.first['schema_version'], 9);
      final sections = [
        for (final l in lines)
          if (l['type'] == 'section') l['name'],
      ];
      expect(sections.length, 25);
      expect(sections.last, 'raw_rr_packets');
      final rr = [
        for (final l in lines)
          if (l['type'] == 'row' && (l['data'] as Map).containsKey('rr'))
            l['data'] as Map,
      ];
      expect(rr.length, 3);
      expect({for (final r in rr) r['source']}, {'ble', 'ble2'});
      expect(lines.last['rows'], v['row_counts']);
      expect(lines.last['rows']['raw_rr_packets'], 3);
    },
  );

  test('archive_v2_s10: Format 2, Schema 10, runs.mode und treadmill_settings (Abschnitt 26)', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_v2_s10');
    final plain = await _collect(
      createArchiveCipher().decrypt(
        v['password'] as String,
        Stream.value(_read(v['file'] as String)),
      ),
    );
    expect(_read(v['file'] as String)[9], 2);
    final text = utf8.decode(gzip.decode(plain));
    expect(await _sha(utf8.encode(text)), v['jsonl_sha256']);
    final lines = [
      for (final l in const LineSplitter().convert(text))
        jsonDecode(l) as Map<String, dynamic>,
    ];
    expect(lines.first['schema_version'], 10);
    final sections = [
      for (final l in lines)
        if (l['type'] == 'section') l['name'],
    ];
    expect(sections.length, 26);
    expect(sections.last, 'treadmill_settings');
    Iterable<Map> rowsOf(String name) sync* {
      String? cur;
      for (final l in lines) {
        if (l['type'] == 'section') cur = l['name'] as String;
        if (l['type'] == 'row' && cur == name) yield l['data'] as Map;
      }
    }

    // `runs.mode` steht am Ende der Spalten (Lauf 1 gps, Lauf 7 treadmill).
    expect(
      [for (final r in rowsOf('runs')) '${r['id']}:${r['mode']}'],
      ['1:gps', '7:treadmill'],
    );
    expect(rowsOf('runs').first.keys.last, 'mode');
    final tm = rowsOf('treadmill_settings').toList();
    expect(tm.length, 3);
    expect(tm.map((r) => r['incline_percent']), [1.5, null, 0.0]);
    expect(tm.map((r) => r['speed_mps']), [2.5, 3.0, 0.0]);
    expect(tm.every((r) => r['run_id'] == 7), isTrue);
    expect(lines.last['rows'], v['row_counts']);
    expect(lines.last['rows']['treadmill_settings'], 3);
  });

  group('Dart verschlüsselt byte-gleich mit festem Salz', () {
    // Hook: createArchiveCipher(randomBytes:) liefert das feste Salz; das
    // Salz ist der einzige Zufall des Formats.
    for (final v in positive) {
      test('${v['name']}', () async {
        final salt = _hex(v['salt_hex'] as String);
        var calls = 0;
        // Format 1 ist der Standard der Vektoren (Feld `format` fehlt oder 1);
        // `archive_v2` trägt Format 2.
        final cipher = FramedArchiveCipher(
          kdf: CryptographyArchiveKdf(),
          aead: CryptographyChunkAead(),
          randomBytes: (len) {
            calls++;
            expect(len, 16);
            return salt;
          },
          headerFormat: (v['format'] as int?) ?? 1,
        );
        final plain = _read(v['plaintext_file'] as String);
        final out = await _collect(
          cipher.encrypt(v['password'] as String, _pieces(plain, 10007)),
        );
        expect(calls, 1);
        expect(out.length, v['file_len']);
        expect(_toHex(out.sublist(0, 36)), v['header_hex']);
        expect(out, _read(v['file'] as String));
      });
    }
  });

  group('Fehlerklassen der Negativvektoren', () {
    for (final v in negative) {
      test('${v['name']} (${v['note']})', () async {
        final file = _read(v['file'] as String);
        await expectLater(
          _collect(
            createArchiveCipher().decrypt(
              v['password'] as String,
              _pieces(file),
            ),
          ),
          throwsA(
            isA<ArchiveException>().having(
              (e) => e.failure,
              'failure',
              _failures[v['expect']],
            ),
          ),
        );
      });
    }
  });
}
