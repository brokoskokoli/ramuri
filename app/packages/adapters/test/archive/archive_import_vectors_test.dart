// Prüft den Archiv-Leser (core) mit dem echten Kryptografie-Adapter gegen die
// Vektoren der unabhängigen Umsetzung und im Rundgang mit dem Export. Alle
// Daten sind synthetisch. Der Leser läuft wie in der App im Arbeits-Isolate.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';

const _dir = 'test/archive/vectors';

const _failures = {
  'wrong_password_or_start_damaged':
      ArchiveImportFailure.wrongPasswordOrDamaged,
  'corrupt': ArchiveImportFailure.damaged,
  'unknown_version': ArchiveImportFailure.unsupportedVersion,
  'unsupported_parameters': ArchiveImportFailure.unsupportedParameters,
  'not_an_archive': ArchiveImportFailure.notAnArchive,
};

/// [today]: Ortstag des Vektors (`today`, sonst 2026-11-20), 12:00, Versatz 0.
Future<void> _import(
  FakeArchiveSink sink,
  String path,
  String password, [
  String today = '2026-11-20',
]) => ArchiveImporter(
  sink: sink,
  cipherFactory: createArchiveCipherInWorker,
  clock: FakeClock(DateTime.parse('${today}T12:00:00Z')),
).import(path: path, password: password);

void main() {
  final meta = jsonDecode(
    File('$_dir/vectors.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final vectors = (meta['vectors'] as List).cast<Map<String, dynamic>>();
  final positive = vectors.where((v) => v['expect'] == 'ok').toList();
  final negative = vectors.where((v) => v['expect'] != 'ok').toList();

  // Format 1 (archive_small) und Format 2 (archive_v2, Schema 5 mit
  // run_feedback und manual_trainings): alle Zeilen kommen an, commit am Ende.
  for (final v in positive.where((v) => v['jsonl_file'] != null)) {
    test(
      '${v['name']}: alle Zeilen des Vektors kommen an, commit am Ende',
      () async {
        final sink = FakeArchiveSink();
        await _import(
          sink,
          '$_dir/${v['file']}',
          v['password'] as String,
          (v['today'] as String?) ?? '2026-11-20',
        );

        final expected = <String, List<Map<String, Object?>>>{};
        String? section;
        for (final line in File('$_dir/${v['jsonl_file']}').readAsLinesSync()) {
          final m = jsonDecode(line) as Map<String, dynamic>;
          if (m['type'] == 'section') {
            section = m['name'] as String;
          } else if (m['type'] == 'row') {
            final row = {
              ...(m['data'] as Map<String, dynamic>).cast<String, Object?>(),
            };
            // Vertrag archive.md 4.3: Zeilen aus Schema 7 haben kein `fixed`,
            // der Leser setzt 'none' (Schema 8 bringt die Spalte selbst mit).
            if (section == 'plan_units') row.putIfAbsent('fixed', () => 'none');
            // Vertrag archive.md 4.3: Läufe aus Schema 9 und früher haben kein
            // `mode`, der Leser setzt 'gps' (Schema 10 bringt die Spalte mit).
            if (section == 'runs') row.putIfAbsent('mode', () => 'gps');
            // Vertrag archive.md 4.3: Läufe bis Schema 17 haben kein `sport`,
            // der Leser setzt null (Schema 18 bringt die Spalte mit).
            if (section == 'runs') row.putIfAbsent('sport', () => null);
            // Vertrag archive.md 4.3: Werte bis Schema 18 haben keine
            // Kettenversion; der Leser setzt an Laufwerten die Kette von
            // damals, an Tageswerten null (wie die Migration 18 -> 19).
            if (section == 'computed_values') {
              row.putIfAbsent(
                'preprocessing_version',
                () => row['run_id'] == null
                    ? null
                    : legacyPreprocessingChainVersion,
              );
            }
            // Vertrag archive.md 4.3: Trainings aus Schema 11 und früher haben
            // kein `hc_id`, der Leser setzt null (Schema 12 bringt die Spalte mit).
            if (section == 'manual_trainings') {
              row.putIfAbsent('hc_id', () => null);
              // Archive bis Schema 19 haben keine Stufe (Schema 20), der
              // Leser setzt null.
              row.putIfAbsent('leg_level', () => null);
              // Archive bis Schema 21 haben den Merker (Schema 22) nicht,
              // der Leser setzt 0.
              row.putIfAbsent('hc_auto', () => 0);
            }
            // Archive bis Schema 21 haben die Kraftangaben (Schema 22) nicht,
            // der Leser setzt null.
            if (section == 'health_exercises') {
              for (final c in const [
                'rpe',
                'strength_area',
                'leg_level',
                'auto_state',
                'auto_day',
              ]) {
                row.putIfAbsent(c, () => null);
              }
            }
            // Vertrag archive.md 4.3: Archive bis Schema 13 haben die neuen
            // Spalten von Schema 14 nicht, der Leser setzt null.
            if (section == 'known_devices') {
              row.putIfAbsent('last_used_at_us', () => null);
            }
            if (section == 'morning_measurements') {
              for (final c in const [
                'window_start_s',
                'window_end_s',
                'rest_skipped_after_s',
                'unusable_reason',
              ]) {
                row.putIfAbsent(c, () => null);
              }
              // Archive bis Schema 15 haben `chosen` (Schema 16) nicht, der
              // Leser setzt 0 (nicht gewählt).
              row.putIfAbsent('chosen', () => 0);
            }
            // Vertrag archive.md 4.3: Archive bis Schema 14 haben die
            // Kamera-Angaben des Rohsignals (Schema 15) nicht, der Leser setzt null.
            if (section == 'morning_raw_signals') {
              for (final c in const [
                'camera_id',
                'physical_camera_id',
                'focal_length_mm',
                // Schema 17: ISP-Werte und Weißabgleich-Variante; ältere: null.
                'isp_frames',
                'diag_awb_variant',
              ]) {
                row.putIfAbsent(c, () => null);
              }
              // Archive bis Schema 16 haben die Schalter (Schema 17) nicht,
              // der Leser setzt 0 (nicht gesetzt).
              for (final c in const [
                'diag_noise_reduction_off',
                'diag_edge_off',
                'diag_awb_fixed',
                'diag_tonemap_linear',
                'diag_shading_off',
              ]) {
                row.putIfAbsent(c, () => 0);
              }
            }
            // BLOB (Schema 9): Hex-Text der Datei, im Ziel als Bytes.
            // Ebenso Gurt-RR (`rr`) und Kamera-Abstände (`camera_ibi`) der
            // Morgenmessung (Schema 13), Rohsignal `frames` (Schema 14).
            for (final c in const [
              ('raw_rr_packets', 'rr'),
              ('morning_rr_packets', 'rr'),
              ('morning_measurements', 'camera_ibi'),
              ('morning_raw_signals', 'frames'),
              // Schema 17: ISP-Werte je Bild (null = nicht aufgezeichnet).
              ('morning_raw_signals', 'isp_frames'),
            ]) {
              if (section != c.$1 || row[c.$2] == null) continue;
              final hex = row[c.$2]! as String;
              row[c.$2] = Uint8List.fromList([
                for (var k = 0; k < hex.length; k += 2)
                  int.parse(hex.substring(k, k + 2), radix: 16),
              ]);
            }
            (expected[section!] ??= []).add(row);
          }
        }
        expect(sink.rows, expected);
        expect(sink.calls.first, 'begin');
        expect(sink.calls.last, 'commit');
        expect(sink.commits, 1);
        expect(sink.aborts, 0);
      },
    );
  }

  test(
    'archive_v2: ein Tag früher als das Datum des letzten Trainings lehnt ab',
    () async {
      // Grenzfall im Vektor: das zweite Training liegt genau auf "heute".
      final v = positive.firstWhere((v) => v['name'] == 'archive_v2');
      final sink = FakeArchiveSink();
      await expectLater(
        _import(
          sink,
          '$_dir/${v['file']}',
          v['password'] as String,
          '2026-11-19',
        ),
        throwsA(
          isA<ArchiveImportException>().having(
            (e) => e.failure,
            'failure',
            ArchiveImportFailure.damaged,
          ),
        ),
      );
      expect(sink.commits, 0);
      expect(sink.aborts, 1);
    },
  );

  group('Negativvektoren: abort, nie commit, richtige Fehlerart', () {
    for (final v in negative) {
      test('${v['name']} (${v['note']})', () async {
        final sink = FakeArchiveSink();
        await expectLater(
          _import(
            sink,
            '$_dir/${v['file']}',
            v['password'] as String,
            (v['today'] as String?) ?? '2026-11-20',
          ),
          throwsA(
            isA<ArchiveImportException>().having(
              (e) => e.failure,
              'failure',
              _failures[v['expect']],
            ),
          ),
        );
        expect(sink.commits, 0);
        expect(sink.aborts, 1);
        expect(sink.calls.last, 'abort');
        // Inhaltsfehler zeigt sich erst beim Lesen der Zeile: frühere Stapel
        // sind schon im Ziel, der Abbruch verwirft sie (Vertrag 3.2).
        if (v['layer'] != 'content') expect(sink.rows, isEmpty);
      });
    }
  });

  group('gültiger Rahmen, aber kein Archivinhalt: beschädigt', () {
    for (final v in positive.where((v) => v['jsonl_file'] == null)) {
      test('${v['name']}', () async {
        final sink = FakeArchiveSink();
        await expectLater(
          _import(sink, '$_dir/${v['file']}', v['password'] as String),
          throwsA(
            isA<ArchiveImportException>().having(
              (e) => e.failure,
              'failure',
              ArchiveImportFailure.damaged,
            ),
          ),
        );
        expect(sink.commits, 0);
        expect(sink.calls.last, 'abort');
      });
    }
  });

  test('archive_small mit falschem Passwort: eine Meldung', () async {
    final v = positive.firstWhere((v) => v['name'] == 'archive_small');
    final sink = FakeArchiveSink();
    await expectLater(
      _import(sink, '$_dir/${v['file']}', 'falsches Passwort 123456'),
      throwsA(
        isA<ArchiveImportException>().having(
          (e) => e.failure,
          'failure',
          ArchiveImportFailure.wrongPasswordOrDamaged,
        ),
      ),
    );
    expect(sink.calls, ['begin', 'abort']);
  });

  test(
    'Rundgang mit echter Kryptografie: Export -> Leser, alle Zeilen gleich',
    () async {
      final dir = Directory.systemTemp.createTempSync('wp12c1_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final db = <String, List<Map<String, Object?>>>{
        for (final s in archiveSections)
          if (!s.isReserved)
            s.name: [
              for (var i = 1; i <= 3; i++)
                {
                  for (final c in s.columns)
                    c.name: s.name == 'morning_legs'
                        // Ortstag vor heute, Stufen 1, 3 und 5 (PAR-243).
                        ? (c.name == 'day' ? '2026-11-0$i' : 2 * i - 1)
                        : c.name == s.key && s.keyIsText
                        ? 'key$i'
                        : switch (c.type) {
                            ArchiveType.integer => i,
                            ArchiveType.real => i + 0.25,
                            // Plan: JSON-Texte und Ortstage prüft der Leser.
                            ArchiveType.text when c.name == 'inputs' =>
                              jsonEncode(
                                PlanInputs(
                                  anchor: DateTime.utc(2026, 11, 2),
                                  startWeeklyMinutes: 60 + i,
                                  today: DateTime.utc(2026, 11, 2),
                                ).toJson(),
                              ),
                            ArchiveType.text when c.name == 'summary' =>
                              '{"t":"ä$i\u{1F3C3}"}',
                            ArchiveType.text when c.name == 'structure' =>
                              '[{"kind":"easy","minutes":$i}]',
                            ArchiveType.text
                                when const {
                                  'valid_from',
                                  'day',
                                }.contains(c.name) =>
                              '2026-11-0$i',
                            ArchiveType.text => 'ä$i\u{1F3C3}',
                            ArchiveType.boolean => i % 2,
                            ArchiveType.blob => Uint8List.fromList([
                              i,
                              0,
                              255,
                              255,
                            ]),
                          },
                },
            ],
      };
      // Warnsignal (ab Schema 11): höchstens eine Zeile mit id 1, Ortstag.
      db['active_warning'] = [
        {
          'id': 1,
          'reported_on': '2026-11-05',
          'source': 'manual',
          'run_id': null,
        },
      ];
      // Nachträge (ab Schema 20): Art und Stufe prüft der Leser.
      for (final (i, r) in db['manual_trainings']!.indexed) {
        final (kind, level) = switch (i) {
          0 => ('strength_legs', 'hard'),
          1 => ('strength_upper', null),
          _ => ('other', null),
        };
        r['kind'] = kind;
        r['leg_level'] = level;
      }
      // Schema 22 (FR-0023, FR-0199): Merker 0/1 (1 nur mit hc_id), Bereich
      // und Stufe, Stand und Ortstag prüft der Leser.
      for (final (i, r) in db['manual_trainings']!.indexed) {
        r['hc_auto'] = i % 2;
      }
      for (final n in ['health_exercises', 'health_planned_exercises']) {
        for (final (i, r) in db[n]!.indexed) {
          r['strength_area'] = ['legs', 'upper', null][i];
          r['leg_level'] = ['light', null, null][i];
          if (n == 'health_exercises') {
            r['auto_state'] = ['adopted_unseen', 'declined', null][i];
            r['auto_day'] = ['2026-11-01', '2026-11-02', null][i];
          }
        }
      }
      final handoff = FakeFileHandoff()..directory = dir.path;
      const password = 'synthetisches Testpasswort';
      final file = await ArchiveExporter(
        source: FakeArchiveSource(db),
        handoff: handoff,
        clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
        cipherFactory: createArchiveCipherInWorker,
      ).export(password: password);

      final sink = FakeArchiveSink();
      await _import(sink, file.path!, password);
      expect(sink.rows, db);
      expect(sink.commits, 1);
      expect(sink.calls.last, 'commit');

      // Ein verändertes Byte im Chiffretext: nichts wird übernommen.
      final bytes = Uint8List.fromList(File(file.path!).readAsBytesSync());
      bytes[bytes.length - 1] ^= 1;
      final broken = File('${dir.path}/kaputt.runarch')
        ..writeAsBytesSync(bytes);
      final sink2 = FakeArchiveSink();
      await expectLater(
        _import(sink2, broken.path, password),
        throwsA(isA<ArchiveImportException>()),
      );
      expect(sink2.commits, 0);
      expect(sink2.calls.last, 'abort');
    },
  );
}
