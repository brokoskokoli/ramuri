// SPDX-License-Identifier: GPL-3.0-only
// Archiv: Arten des Nachtrags und Stufe beim Beintraining
// (`manual_trainings.kind` und `leg_level`, docs/contracts/archive.md,
// Abschnitt 18, seit Schema 20; FR-0199, PAR-238). Nachträge jeder Art, bei
// „Kraft Beine/Hüfte“ mit jeder Stufe, über die Ports angelegt, mit echter
// Kryptografie exportiert und in eine leere App wiederhergestellt: (a) alle
// Zeilen sind gleich, (b) dasselbe Archiv als Schema 19 ohne die Spalte liest
// sich ein, `leg_level` ist NULL. Alle Daten sind synthetisch.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import '../storage/support.dart' show testKey;

const String _password = 'synthetisches Testpasswort';

final _clock = FakeClock(DateTime.utc(2030, 1, 20, 12));

ManualTraining _t(
  int day,
  ManualTrainingKind kind, {
  LegTrainingLevel? level,
  String? hcId,
}) => ManualTraining(
  day: DateTime.utc(2030, 1, day),
  kind: kind,
  duration: Duration(minutes: 30 + day),
  rpe: 3 + day % 7,
  legLevel: level,
  hcId: hcId,
);

final _all = [
  _t(1, ManualTrainingKind.run),
  _t(2, ManualTrainingKind.other, hcId: 'hc-synth-1'),
  _t(3, ManualTrainingKind.strengthUpper),
  _t(4, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.light),
  _t(5, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.moderate),
  _t(6, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.hard),
];

Future<Uint8List> _collect(Stream<List<int>> s) async {
  final b = BytesBuilder(copy: false);
  await for (final c in s) {
    b.add(c);
  }
  return b.takeBytes();
}

/// Schreibt das Archiv [path] als Schema 19 um: Manifest mit Schema 19, an
/// `manual_trainings` ohne `leg_level` (Form vor Schema 20); ohne die Teile von
/// Schema 22 (`hc_auto`, Kraftangaben, Abschnitt 36).
Future<String> _asSchema19(String path, String out) async {
  final cipher = createArchiveCipher();
  final plain = await _collect(
    cipher.decrypt(_password, File(path).openRead()),
  );
  String? section;
  var seen = 0;
  final lines = <String>[];
  for (final l in const LineSplitter().convert(
    utf8.decode(gzip.decode(plain)),
  )) {
    final m = jsonDecode(l) as Map<String, dynamic>;
    if (m['type'] == 'manifest') {
      expect(m['schema_version'], 22);
      m['schema_version'] = 19;
    } else if (m['type'] == 'section') {
      section = m['name'] as String;
      // Abschnitt 35 (`morning_legs`) gibt es erst ab Schema 21, Abschnitt
      // 36 (`health_planned_exercises`) erst ab Schema 22.
      if (section == 'morning_legs' || section == 'health_planned_exercises') {
        continue;
      }
    } else if (m['type'] == 'end') {
      expect((m['rows'] as Map).remove('morning_legs'), 0);
      expect((m['rows'] as Map).remove('health_planned_exercises'), 0);
    } else if (m['type'] == 'row' && section == 'health_exercises') {
      // Kraftangaben gibt es erst ab Schema 22.
      final data = m['data'] as Map<String, dynamic>;
      for (final c in const [
        'rpe',
        'strength_area',
        'leg_level',
        'auto_state',
        'auto_day',
      ]) {
        expect(data.remove(c), isNull);
      }
    } else if (m['type'] == 'row' && section == 'manual_trainings') {
      final data = m['data'] as Map<String, dynamic>;
      expect(data.containsKey('leg_level'), isTrue);
      expect(data.remove('leg_level'), isNull);
      // Den Merker `hc_auto` gibt es erst ab Schema 22.
      expect(data.remove('hc_auto'), 0);
      seen++;
    }
    lines.add(jsonEncode(m));
  }
  expect(seen, 2);
  final bytes = await _collect(
    cipher.encrypt(
      _password,
      Stream.value(gzip.encode(utf8.encode('${lines.join('\n')}\n'))),
    ),
  );
  File(out).writeAsBytesSync(bytes);
  return out;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory work;
  late Uint8List key;

  setUp(() {
    work = Directory.systemTemp.createTempSync('kraftarchiv_');
    key = testKey(13);
  });
  tearDown(() => work.deleteSync(recursive: true));

  Future<String> export(List<ManualTraining> trainings) async {
    final source = await EncryptedStorage('${work.path}/source.db').open(key);
    addTearDown(() async {
      try {
        await source.close();
      } catch (_) {}
    });
    for (final t in trainings) {
      await source.manualTrainings.add(t);
    }
    final exportDir = Directory('${work.path}/exports')..createSync();
    final f = await ArchiveExporter(
      source: DriftArchiveSource((source as EncryptedStorageSession).database),
      handoff: FakeFileHandoff()..directory = exportDir.path,
      clock: _clock,
      cipherFactory: createArchiveCipherInWorker,
    ).export(password: _password);
    await source.close();
    return f.path!;
  }

  Future<StorageSession> restore(String path) async {
    final activePath = '${work.path}/app/running_app.db';
    Directory('${work.path}/app').createSync();
    var target = await EncryptedStorage(activePath).open(key);
    addTearDown(() async {
      try {
        await target.close();
      } catch (_) {}
    });
    final files = FileDatabaseFiles(activePath);
    target = await ArchiveRestoreService(
      session: target,
      sink: DriftArchiveSink(
        storage: EncryptedStorage(files.importPath),
        key: () => Uint8List.fromList(key),
        files: files,
      ),
      files: files,
      cipherFactory: createArchiveCipherInWorker,
      clock: _clock,
      reopen: () async => target = await EncryptedStorage(activePath).open(key),
      serialize: <T>(Future<T> Function() a) => a(),
    ).restore(path: path, password: _password);
    return target;
  }

  test(
    'Export und Reimport: jede Art und jede Stufe kommt gleich an',
    () async {
      final target = await restore(await export(_all));
      final got = await target.manualTrainings.list();
      expect(
        [for (final s in got) s.training]
          ..sort((a, b) => a.day.compareTo(b.day)),
        _all,
      );
      expect(
        {for (final s in got) (s.training.kind, s.training.legLevel)},
        {
          (ManualTrainingKind.run, null),
          (ManualTrainingKind.other, null),
          (ManualTrainingKind.strengthUpper, null),
          (ManualTrainingKind.strengthLegs, LegTrainingLevel.light),
          (ManualTrainingKind.strengthLegs, LegTrainingLevel.moderate),
          (ManualTrainingKind.strengthLegs, LegTrainingLevel.hard),
        },
      );
    },
  );

  test('Archiv der Vorversion (Schema 19, ohne leg_level) liest sich ein; '
      'die Stufe ist NULL', () async {
    final old = [
      _t(1, ManualTrainingKind.run),
      _t(2, ManualTrainingKind.other, hcId: 'hc-synth-1'),
    ];
    final path = await _asSchema19(
      await export(old),
      '${work.path}/schema19.ramuri',
    );
    final target = await restore(path);
    final got = await target.manualTrainings.list();
    expect(
      [for (final s in got) s.training]..sort((a, b) => a.day.compareTo(b.day)),
      old,
    );
    expect([for (final s in got) s.training.legLevel], [null, null]);
  });
}
