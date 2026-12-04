// Wiederherstellung aus dem Archiv mit echter verschlüsselter Datenbank
// (sqlite3mc), echter Kryptografie und echten Dateien (WP12 Teil C2): Rundgang,
// Ablehnung bei nicht leerer App, jeder Fehlerfall lässt die aktive Datenbank
// unverändert, Fehlerinjektion an jedem Schritt des Tauschs, kein Klartext.
// Alle Daten sind synthetisch.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import 'package:adapters/src/storage/prediction_access.dart';

import '../storage/support.dart' show testKey;
import 'archive_fixture.dart';

const String _password = 'synthetisches Testpasswort';
const String _vectors = 'test/archive/vectors';
final String _smallPassword =
    ((jsonDecode(File('$_vectors/vectors.json').readAsStringSync())
                    as Map)['vectors']
                as List)
            .cast<Map>()
            .firstWhere((v) => v['name'] == 'archive_small')['password']
        as String;

typedef _Dump = Map<String, List<Map<String, Object?>>>;

/// Alle Tabellen außer `storage_meta`, `consents` und den technischen Merkern.
Future<_Dump> _dump(AppDatabase db) async {
  final names = [
    for (final r
        in await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' "
              "AND name NOT LIKE 'sqlite_%' ORDER BY name",
            )
            .get())
      r.data['name']! as String,
  ];
  final out = <String, List<Map<String, Object?>>>{};
  for (final n in names) {
    if (n == 'storage_meta' || n == 'consents') continue;
    final rows = await db.customSelect('SELECT * FROM $n ORDER BY rowid').get();
    out[n] = [
      for (final r in rows)
        if (n != 'settings' ||
            !archiveExcludedSettingKeys.contains(r.data['key']))
          Map<String, Object?>.of(r.data),
    ];
  }
  return out;
}

AppDatabase _dbOf(StorageSession s) => (s as EncryptedStorageSession).database;

Future<void> _extra(AppDatabase db) async {
  // Zweiter Lauf: Original mit zwei Abschnitten, current mit einem.
  await sql(
    db,
    "INSERT INTO runs VALUES (2, 'finished', 5000, 9000, NULL, 'gps', NULL)",
  );
  const cv =
      'INSERT INTO computed_values (run_id, value_key, role, value_real, unit, computed_at_us, measurement_count, sources, method, method_version, parameter_version, quality) ';
  const vs =
      'INSERT INTO value_sections (computed_value_id, position, start_us, end_us, weight, late_factor, status, reasons) ';
  await sql(
    db,
    "$cv VALUES (2, 'vo2.neu', 'original', 41.5, 'x', 9, 3, '[]', 'm', 1, 1, 'good')",
  );
  final o =
      (await db
                  .customSelect('SELECT MAX(id) AS m FROM computed_values')
                  .getSingle())
              .data['m']!
          as int;
  await sql(db, "$vs VALUES ($o, 0, 1, 2, 1.0, 1.0, 'eligible', '[]')");
  // Grund nach PAR-247: Name der SectionRule, beim Reimport lesbar.
  await sql(
    db,
    "$vs VALUES ($o, 1, 2, 3, 0.5, 1.0, 'provisional', '[\"heartRatePaceMismatch\"]')",
  );
  await sql(
    db,
    "$cv VALUES (2, 'vo2.neu', 'current', 42.5, 'x', 10, 3, '[]', 'm', 1, 1, 'good')",
  );
  final c = o + 1;
  await sql(db, "$vs VALUES ($c, 0, 1, 2, 1.0, 1.0, 'eligible', '[]')");
}

/// Abgeleitete Schlüssel je Passwort, Salz und Parameter. Jeder Eintrag ist
/// einmal echt mit Argon2id und den Parametern des Kopfes (64 MiB, 3
/// Durchgänge) abgeleitet; gleiche Eingaben ergeben denselben Schlüssel. Die
/// Ableitung kostet je Aufruf rund eine Sekunde und fast jeder Test liest
/// dasselbe Archiv: ohne Zwischenspeicher bestimmt sie die Laufzeit der Datei.
final Map<String, Uint8List> _keys = {};

/// Schlüsselableitung mit Zwischenspeicher [keys]; ein Fehltreffer leitet
/// echt ab (`CryptographyArchiveKdf`) und merkt sich das Ergebnis. Läuft auch
/// im Arbeits-Isolate des Imports, dort mit einer Kopie von [_keys].
class _CachedKdf implements ArchiveKdf {
  _CachedKdf(this.keys);

  final Map<String, Uint8List> keys;

  static final ArchiveKdf _real = CryptographyArchiveKdf(
    offload: inlineOffloadAsync,
  );

  static String _id(List<int> password, List<int> salt, ArchiveKdfParams p) =>
      '${base64Encode(password)}|${base64Encode(salt)}|'
      '${p.memoryKib},${p.iterations},${p.parallelism},${p.keyLength}';

  @override
  Future<Uint8List> deriveKey({
    required Uint8List password,
    required Uint8List salt,
    required ArchiveKdfParams params,
  }) async {
    final id = _id(password, salt, params);
    final known = keys[id] ??= Uint8List.fromList(
      await _real.deriveKey(password: password, salt: salt, params: params),
    );
    // Kopie: Der Rahmen überschreibt den Schlüssel nach Gebrauch mit Nullen.
    return Uint8List.fromList(known);
  }
}

/// Cipher wie [createArchiveCipherInWorker], aber mit [_CachedKdf] über
/// einer Kopie von [_keys] (die Fabrik läuft im Arbeits-Isolate). Mit [salt]
/// schreibt sie dieses Salz statt eines zufälligen, damit der Schlüssel eines
/// neu verschlüsselten Archivs schon bekannt ist.
ArchiveCipherFactory _cachedCipher({Uint8List? salt}) {
  final keys = Map.of(_keys);
  return () => FramedArchiveCipher(
    kdf: _CachedKdf(keys),
    aead: CryptographyChunkAead(),
    randomBytes: salt == null
        ? secureRandomBytes
        : (n) => Uint8List.fromList(salt),
  );
}

/// Verschlüsselt [lines] mit [_password] und [salt] (Schlüssel aus [_keys]).
Future<Uint8List> _encrypt(
  List<Map<String, Object?>> lines,
  Uint8List salt,
) async {
  final text = '${lines.map(jsonEncode).join('\n')}\n';
  final b = BytesBuilder(copy: false);
  await for (final c in _cachedCipher(
    salt: salt,
  )().encrypt(_password, Stream.value(gzip.encode(utf8.encode(text))))) {
    b.add(c);
  }
  return b.takeBytes();
}

Future<List<Map<String, Object?>>> _decode(Uint8List archive) async {
  final b = BytesBuilder(copy: false);
  await for (final c in _cachedCipher()().decrypt(
    _password,
    Stream.value(archive),
  )) {
    b.add(c);
  }
  return [
    for (final l
        in utf8.decode(gzip.decode(b.takeBytes())).trimRight().split('\n'))
      jsonDecode(l) as Map<String, Object?>,
  ];
}

/// Ändert die Zeile [index] (nullbasiert) des Abschnitts [section].
List<Map<String, Object?>> _mutate(
  List<Map<String, Object?>> lines,
  String section,
  void Function(Map<String, Object?> data) change, {
  int index = 0,
}) {
  final out = [
    for (final l in lines)
      Map<String, Object?>.of(l)..addAll({
        if (l['data'] != null)
          'data': Map<String, Object?>.of((l['data']! as Map).cast()),
      }),
  ];
  String? cur;
  var n = 0;
  for (final l in out) {
    if (l['type'] == 'section') {
      cur = l['name'] as String;
      n = 0;
    }
    if (l['type'] == 'row' && cur == section && n++ == index) {
      change(l['data']! as Map<String, Object?>);
      return out;
    }
  }
  throw StateError('Zeile fehlt');
}

/// Reicht an den echten Sink durch und lässt an zwei Stellen eingreifen.
class _SpySink implements ArchiveSink {
  _SpySink(this.inner);
  final ArchiveSink inner;
  Future<void> Function()? beforeCommit;
  int? crashAtInsert; // Prozessende: Ausnahme, abort räumt NICHT auf.
  int _n = 0;
  bool crashed = false;

  @override
  Future<void> begin() => inner.begin();

  @override
  Future<void> insert(ArchiveSectionSpec s, List<Map<String, Object?>> r) {
    if (crashAtInsert != null && ++_n == crashAtInsert) {
      crashed = true;
      throw StateError('Prozess endet');
    }
    return inner.insert(s, r);
  }

  @override
  Future<void> commit() async {
    await beforeCommit?.call();
    await inner.commit();
  }

  @override
  Future<void> abort() async {
    if (crashed) return; // ein getöteter Prozess räumt nicht auf
    await inner.abort();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory work;
  late Directory appDir;
  late String activePath;
  late String archivePath;
  // Einmal je Datei (setUpAll): Quelle, Archiv, Salz und Zeilen des Archivs.
  late _Dump sourceDump;
  late Uint8List archiveBytes;
  late Uint8List archiveSalt;
  late List<Map<String, Object?>> archiveLines;
  late Uint8List key;
  late FileDatabaseFiles files;
  late StorageSession session;
  var serialized = 0;
  void Function(String)? hook;

  FileDatabaseFiles makeFiles() =>
      FileDatabaseFiles(activePath, beforeStep: (s) => hook?.call(s));

  Future<StorageSession> openActive() => EncryptedStorage(activePath).open(key);

  ArchiveRestoreService service({
    ArchiveSink? sink,
    FileDatabaseFiles? f,
    Future<T> Function<T>(Future<T> Function())? serialize,
    ArchiveCipherFactory? cipherFactory,
  }) {
    final fl = f ?? files;
    return ArchiveRestoreService(
      session: session,
      sink:
          sink ??
          DriftArchiveSink(
            storage: EncryptedStorage(fl.importPath),
            key: () => key,
            files: fl,
          ),
      files: fl,
      cipherFactory: cipherFactory ?? _cachedCipher(),
      clock: FakeClock(DateTime.utc(2026, 11, 20, 12)),
      reopen: () async => session = await openActive(),
      serialize:
          serialize ??
          <T>(Future<T> Function() a) {
            serialized++;
            return a();
          },
    );
  }

  Future<void> addOldData() async {
    await _dbOf(session).customStatement(
      "INSERT INTO runs VALUES (77, 'finished', 1, 2, NULL, 'gps', NULL)",
    );
    await _dbOf(session)
        .customStatement("INSERT INTO settings VALUES ('alt', 'bleibt', 1)");
  }

  List<String> appFiles() =>
      [for (final e in appDir.listSync()) e.path.split('/').last]..sort();

  setUpAll(() async {
    // Quelle: Klartext-Datenbank mit allem, einmal exportiert mit echter
    // Kryptografie (Zufallssalz, Argon2id mit den Parametern des Kopfes). Die
    // Tests lesen dieses Archiv nur; jeder bekommt eine eigene Kopie.
    // Nicht unter systemTemp: Der Marken-Test des Exports durchsucht ihn, und
    // die Testdateien laufen gleichzeitig. Die Klartext-
    // Quelle liegt im (nicht versionierten) .dart_tool des Pakets.
    Directory('.dart_tool').createSync();
    final src = Directory('.dart_tool').createTempSync('wp12c2src_');
    try {
      // Absolut: Der Exporter nimmt nur absolute Verzeichnisse an.
      final exportDir = Directory('${src.absolute.path}/exports')..createSync();
      final plain = openPlain('${src.path}/plain.db');
      await fillAllTables(plain);
      await _extra(plain);
      sourceDump = await _dump(plain);
      final f = await ArchiveExporter(
        source: DriftArchiveSource(plain),
        handoff: FakeFileHandoff()..directory = exportDir.path,
        clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
        cipherFactory: createArchiveCipherInWorker,
        pageSize: 2,
      ).export(password: _password);
      archiveBytes = File(f.path!).readAsBytesSync();
      await plain.close();
    } finally {
      src.deleteSync(recursive: true); // enthält die Marke im Klartext
    }
    // Schlüssel des Archivs einmal echt ableiten, danach aus [_keys].
    archiveSalt = ArchiveHeader.parse(archiveBytes).salt;
    await _CachedKdf(_keys).deriveKey(
      password: Uint8List.fromList(utf8.encode(_password)),
      salt: archiveSalt,
      params: ArchiveHeader.params,
    );
    archiveLines = await _decode(archiveBytes);
  });

  setUp(() async {
    serialized = 0;
    hook = null;
    key = testKey(3);
    // Wie die Quelle in setUpAll nicht unter systemTemp: Hier entstehen
    // Klartext-Datenbanken mit der Marke (fillAllTables), und der
    // Marken-Test des Exports durchsucht systemTemp, während die Testdateien
    // gleichzeitig laufen. Absolut, weil der Exporter absolute Ordner verlangt.
    Directory('.dart_tool').createSync();
    work = Directory('.dart_tool').createTempSync('wp12c2_').absolute;
    appDir = Directory('${work.path}/app')..createSync();
    activePath = '${appDir.path}/running_app.db';
    files = makeFiles();
    final exportDir = Directory('${work.path}/exports')..createSync();
    archivePath = (File(
      '${exportDir.path}/archiv.runarchv',
    )..writeAsBytesSync(archiveBytes, flush: true)).path;
    session = await openActive();
  });

  tearDown(() async {
    try {
      await session.close();
    } catch (_) {}
    if (work.existsSync()) work.deleteSync(recursive: true);
  });

  test(
    'Rundgang: Export -> Import auf leerer App, alle Tabellen zeilengleich',
    () async {
      // Einwilligung und Merker in der leeren App: kein Hindernis, danach weg.
      await session.consents.set(
        'quelle',
        ConsentState.granted,
        at: DateTime.utc(2026),
      );
      await session.settings.set(
        'values.refreshPending',
        '1',
        at: DateTime.utc(2026),
      );
      expect(await ArchiveRestoreService.isEmpty(session), isTrue);

      session = await service(cipherFactory: createArchiveCipherInWorker)
          .restore(path: archivePath, password: _password);

      final got = await _dump(_dbOf(session));
      expect(got.keys, sourceDump.keys);
      for (final t in sourceDump.keys) {
        expect(got[t], sourceDump[t], reason: t);
        if (t != 'settings') {
          expect(got[t], isNotEmpty, reason: t);
        }
      }
      // Ruhepuls-Herkunft kommt mit dem Reimport zurück (FR-0214).
      final origin = (await RestingHrOrigin.read(session.settings))!;
      expect(origin.posture, RestingPosture.lying);
      expect(origin.measuredAt, DateTime.utc(2026, 11, 10, 7, 12));
      expect(origin.source, RestingHrSource.camera);
      // computed_values original + current, unbekannter Schlüssel, Abschnitte.
      final cv = got['computed_values']!;
      expect(cv.map((r) => r['role']).toSet(), {'original', 'current'});
      expect(cv.map((r) => r['value_key']), contains('zone_time.unbekannt'));
      expect(got['value_sections'], hasLength(4));
      // Abschnittsgrund nach PAR-247 übersteht den Rundgang und ist als
      // SectionRule lesbar.
      final run2 = await session.values.read(const ValueOwner.run(2));
      final reasons = [
        for (final p in run2)
          for (final sec in p.original.sections) ...sec.reasons,
      ];
      expect(reasons, ['heartRatePaceMismatch']);
      expect(
        SectionRule.values.byName(reasons.single),
        SectionRule.heartRatePaceMismatch,
      );
      // Einwilligungen nicht erteilt, Merker weg.
      expect(await session.consents.all(), isEmpty);
      expect(await session.settings.get('values.refreshPending'), isNull);
      // Belastungsprofil: Einstellungen kommen mit, die offene Wahl nicht.
      expect(
        await LoadSettings.activeProfile(session.settings),
        LoadProfile.banister,
      );
      expect(
        await LoadSettings.coefficients(session.settings),
        LoadCoefficients.female,
      );
      expect(await LoadSettings.allRecorded(session.settings), isTrue);
      expect(await LoadSettings.pendingProfile(session.settings), isNull);
      // Danach nur die aktive Datenbank, keine Zwischendatenbank.
      expect(await files.importExists(), isFalse);
      expect(appFiles().where((n) => n.contains('.import')), isEmpty);
      expect(serialized, 1);
      // Neu geöffnete Datenbank ist benutzbar (Schema 4, Schreiben geht).
      await _dbOf(session).customStatement(
        "INSERT INTO runs VALUES (99, 'active', 1, NULL, NULL, 'gps', NULL)",
      );
    },
  );

  test(
    'Karteneinwilligung kommt mit dem Reimport nicht zurück (K30)',
    () async {
      await session.consents.set(
        mapProviderSourceKey,
        ConsentState.granted,
        at: DateTime.utc(2026),
      );
      expect(
        await session.consents.get(mapProviderSourceKey),
        ConsentState.granted,
      );
      session = await service().restore(path: archivePath, password: _password);
      // Nicht erteilt und nie gefragt: Die Oberfläche fragt beim nächsten Öffnen einer Karte neu.
      expect(await session.consents.get(mapProviderSourceKey), isNull);
    },
  );

  test('Einwilligung aus der Quellinstallation kommt nicht mit', () async {
    session = await service().restore(path: archivePath, password: _password);
    expect(await session.consents.get(fixtureConsentMarker), isNull);
    expect(await session.consents.all(), isEmpty);
  });

  test(
    'Alles löschen, dann Profil und Einstellungen der Ersteinrichtung: '
    'gilt als leer, Import ohne Zurücksetzen, Profil aus dem Archiv',
    () async {
      await addOldData();
      expect(await ArchiveRestoreService.isEmpty(session), isFalse);
      await session.deleteAll();
      // Was die Ersteinrichtung schreibt: Profil, Einstellungen, setup.done.
      final at = DateTime.utc(2026, 11, 15);
      await session.profile.save(
        const ProfileRecord(birthYear: 1985, maxHeartRateBpm: 181),
      );
      await session.settings.set(SettingKeys.setupDone, '1', at: at);
      await session.settings.set(
        SettingKeys.distanceUnit,
        DistanceUnit.miles.storageValue,
        at: at,
      );
      expect(await ArchiveRestoreService.isEmpty(session), isTrue);

      session = await service().restore(path: archivePath, password: _password);

      expect(await _dump(_dbOf(session)), sourceDump);
      final p = await session.profile.read();
      expect(
        p.birthYear,
        1990,
        reason: 'Profil des Archivs ersetzt das eigene',
      );
      expect(p.maxHeartRateBpm, 190);
    },
  );

  group('nicht leere App', () {
    final cases = <String, Future<void> Function(StorageSession)>{
      'Lauf': (s) async => _dbOf(s).customStatement(
        "INSERT INTO runs VALUES (77, 'finished', 1, 2, NULL, 'gps', NULL)",
      ),
      'Morgenmessung': (s) async => (s as MorningStorage).morning.add(
        MorningMeasurement(
          measuredAt: DateTime.utc(2026, 11, 1, 6),
          utcOffset: Duration.zero,
          posture: RestingPosture.lying,
          deviceManufacturer: 'Hersteller',
          deviceModel: 'Modell',
          method: ppgMethod,
          methodVersion: ppgMethodVersion,
          quality: PpgQuality.good,
          restingHrBpm: 52.3,
          cameraIntervalsMs: const [1100.5],
          beforeValidation: false,
          outsideWindow: false,
        ),
      ),
      'Gerät': (s) => s.devices.upsert(
        'AA:BB',
        displayName: 'Gurt',
        at: DateTime.utc(2026),
      ),
    };
    for (final e in cases.entries) {
      test(
        '${e.key}: abgelehnt ohne Zurücksetzen, Datenbank unverändert',
        () async {
          await e.value(session);
          final before = await _dump(_dbOf(session));
          await expectLater(
            service().restore(path: archivePath, password: _password),
            throwsA(
              isA<ArchiveRestoreException>().having(
                (x) => x.failure,
                'failure',
                ArchiveRestoreFailure.notEmpty,
              ),
            ),
          );
          expect(await _dump(_dbOf(session)), before);
          expect(
            await files.importExists(),
            isFalse,
            reason: 'nichts angelegt',
          );
          expect(appFiles().any((n) => n.contains('.import')), isFalse);
        },
      );
    }

    test(
      'mit ausdrücklichem Zurücksetzen: alte Daten weg, Archiv da',
      () async {
        await addOldData();
        session = await service().restore(
          path: archivePath,
          password: _password,
          resetConfirmed: true,
        );
        final got = await _dump(_dbOf(session));
        expect(got, sourceDump);
        expect(got['runs']!.map((r) => r['id']), isNot(contains(77)));
      },
    );
  });

  test('Referenzleistung zählt als Daten: App ist nicht leer', () async {
    final p = (session as PredictionStorage).prediction;
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await p.addReference(
      today: DateTime.utc(2030),
      ReferencePerformance(
        kind: ReferenceKind.race,
        distanceMeters: 10000,
        seconds: 3000,
        date: DateTime.utc(2026, 10, 1),
        createdAt: DateTime.utc(2026, 11, 1),
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
    await expectLater(
      service().restore(path: archivePath, password: _password),
      throwsA(
        isA<ArchiveRestoreException>().having(
          (e) => e.failure,
          'failure',
          ArchiveRestoreFailure.notEmpty,
        ),
      ),
    );
  });

  test('Rundgang: Referenzen und Ablehnungen kommen mit dem Archiv zurück, '
      'eine vorhandene Referenz wird beim Ersetzen ersetzt', () async {
    final p = (session as PredictionStorage).prediction;
    await addOldData();
    await p.addReference(
      today: DateTime.utc(2030),
      ReferencePerformance(
        kind: ReferenceKind.race,
        distanceMeters: 21097.5,
        seconds: 6000,
        date: DateTime.utc(2026, 9, 1),
        createdAt: DateTime.utc(2026, 11, 1),
      ),
    );
    session = await service().restore(
      path: archivePath,
      password: _password,
      resetConfirmed: true,
    );
    final q = (session as PredictionStorage).prediction;
    final refs = await q.references();
    // Jüngste zuerst: der bestätigte Lauf (2026-11-02) vor der Wettkampfzeit.
    expect(refs.map((r) => r.reference.kind), [
      ReferenceKind.confirmedRun,
      ReferenceKind.race,
    ]);
    expect(refs.first.reference.runId, '1');
    expect(refs.last.reference.seconds, 3012.5);
    expect(await q.rejectedSuggestions(), {1});
  });

  test('Referenz außerhalb der Tempospanne: Import nimmt sie an, sie bleibt '
      'sichtbar, gilt aber nicht (Festlegung WP22, E2E API 36)', () async {
    final plain = openPlain('${work.path}/slow_plain.db');
    await fillAllTables(plain);
    // 5 km in 999 h, jünger als alle Fixture-Referenzen; die App weist so
    // etwas ab, ein Archiv kann es trotzdem enthalten.
    await sql(
      plain,
      "INSERT INTO reference_performances (kind, distance_m, time_s, "
      "performed_on, created_at_us, run_id) VALUES "
      "('race', 5000, 3596400, '2026-11-05', 1762300800000000, NULL)",
    );
    final dir = Directory('${work.path}/slow_exports')..createSync();
    final f = await ArchiveExporter(
      source: DriftArchiveSource(plain),
      handoff: FakeFileHandoff()..directory = dir.path,
      clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
      cipherFactory: _cachedCipher(salt: archiveSalt),
      pageSize: 2,
    ).export(password: _password);
    await plain.close();
    session = await service().restore(
      path: f.path!,
      password: _password,
      resetConfirmed: true,
    );
    final q = (session as PredictionStorage).prediction;
    final refs = await q.references();
    // Kein Datenverlust: die Zeile ist da und steht als jüngste vorn.
    expect(refs.length, 3);
    expect(refs.first.reference.seconds, 3596400);
    expect(isUsableReference(refs.first.reference), isFalse);
    // Geltend ist die jüngste brauchbare.
    final active = await q.activeReference();
    expect(active, isNotNull);
    expect(active!.seconds, isNot(3596400));
    expect(active.kind, ReferenceKind.confirmedRun);
  });

  test('Archiv mit dem früheren Eintrag morning.window lässt sich importieren; '
      'der Eintrag bleibt ohne Wirkung, Messung außerhalb zählt', () async {
    final plain = openPlain('${work.path}/window_plain.db');
    await fillAllTables(plain);
    // Früherer Schlüssel des Morgenfensters (synthetisch), wie ihn eine ältere
    // Installation geschrieben hat.
    await sql(
      plain,
      "INSERT INTO settings VALUES ('morning.window', '6-9', 1)",
    );
    final dir = Directory('${work.path}/window_exports')..createSync();
    final f = await ArchiveExporter(
      source: DriftArchiveSource(plain),
      handoff: FakeFileHandoff()..directory = dir.path,
      clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
      cipherFactory: _cachedCipher(salt: archiveSalt),
      pageSize: 2,
    ).export(password: _password);
    await plain.close();
    session = await service().restore(
      path: f.path!,
      password: _password,
      resetConfirmed: true,
    );
    // Übernommen, aber von keinem Leser mehr ausgewertet.
    expect(await session.settings.get('morning.window'), '6-9');
    final store = (session as MorningStorage).morning;
    final all = await store.list();
    final outside = all.singleWhere((m) => m.value.outsideWindow);
    // Das Merkmal läuft unverändert durch; die Messung ist wählbar und zählt.
    expect(outside.value.isChoosable, isTrue);
    expect(
      countingMorningMeasurements([for (final m in all) m.value]),
      contains(outside.value),
    );
    await store.choose(outside.id);
    final after = await store.list();
    expect(after.singleWhere((m) => m.id == outside.id).value.chosen, isTrue);
  });

  test('Referenz aus bestätigtem Lauf gelöscht: Ablehnung übersteht Export '
      'und Reimport', () async {
    final plain = openPlain('${work.path}/del_plain.db');
    await fillAllTables(plain);
    // Die Fixture-Ablehnung weg: nur das Löschen soll sie anlegen.
    await sql(plain, 'DELETE FROM rejected_suggestions');
    final store = DriftPredictionStore(plain);
    expect(await store.rejectedSuggestions(), isEmpty);
    final confirmed = (await store.references()).firstWhere(
      (r) => r.reference.kind == ReferenceKind.confirmedRun,
    );
    await store.deleteReference(confirmed.id);
    expect(await store.rejectedSuggestions(), {1});
    final dir = Directory('${work.path}/del_exports')..createSync();
    final f = await ArchiveExporter(
      source: DriftArchiveSource(plain),
      handoff: FakeFileHandoff()..directory = dir.path,
      clock: FakeClock(DateTime.utc(2026, 11, 7, 12)),
      cipherFactory: _cachedCipher(salt: archiveSalt),
      pageSize: 2,
    ).export(password: _password);
    await plain.close();
    session = await service().restore(
      path: f.path!,
      password: _password,
      resetConfirmed: true,
    );
    final q = (session as PredictionStorage).prediction;
    expect(await q.rejectedSuggestions(), {1});
    expect(
      (await q.references()).where(
        (r) => r.reference.kind == ReferenceKind.confirmedRun,
      ),
      isEmpty,
    );
  });

  test('Warnsignal zählt als Daten: App ist nicht leer', () async {
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await (session as WarningStorage).warning.set(
      WarningSignal(
        reportedOn: DateTime.utc(2026, 11, 1),
        source: WarningSource.manual,
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
    await (session as WarningStorage).warning.lift();
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
  });

  test('Morgenmessung zählt als Daten: App ist nicht leer', () async {
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await (session as MorningStorage).morning.add(
      MorningMeasurement(
        measuredAt: DateTime.utc(2026, 11, 1, 6),
        utcOffset: Duration.zero,
        posture: RestingPosture.lying,
        deviceManufacturer: 'Hersteller',
        deviceModel: 'Modell',
        method: ppgMethod,
        methodVersion: ppgMethodVersion,
        quality: PpgQuality.good,
        restingHrBpm: 52.3,
        cameraIntervalsMs: const [1100.5],
        beforeValidation: false,
        outsideWindow: false,
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
  });

  test('unbrauchbare Morgenmessung mit Rohsignal zählt als Daten: App ist nicht leer', () async {
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await (session as MorningStorage).morning.add(
      MorningMeasurement(
        measuredAt: DateTime.utc(2026, 11, 1, 6),
        utcOffset: Duration.zero,
        posture: RestingPosture.lying,
        deviceManufacturer: 'Hersteller',
        deviceModel: 'Modell',
        method: ppgMethod,
        methodVersion: ppgMethodVersion,
        quality: PpgQuality.unusable,
        unusableReason: MorningUnusableReason.noFinger,
        cameraIntervalsMs: const [],
        beforeValidation: false,
        outsideWindow: false,
      ),
      rawSignal: const MorningRawSignal(
        frames: [],
        frameGapCount: 0,
        frameGapTotalS: 0,
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
  });

  test('Ziel zählt als Daten: App ist nicht leer', () async {
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await (session as GoalStorage).goals.save(
      TrainingGoal(
        type: GoalType.open,
        runDays: const {1, 3},
        maxSessionSeconds: 3600,
        weeklyCapSeconds: 7200,
        hardSessionEnabled: false,
        createdAt: DateTime.utc(2026, 11, 1),
      ),
      today: DateTime.utc(2026, 11, 1),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
    await expectLater(
      service().restore(path: archivePath, password: _password),
      throwsA(
        isA<ArchiveRestoreException>().having(
          (e) => e.failure,
          'failure',
          ArchiveRestoreFailure.notEmpty,
        ),
      ),
    );
  });

  test('Rundgang: das Ziel kommt mit dem Archiv zurück, ein vorhandenes wird '
      'beim Ersetzen ersetzt', () async {
    await addOldData();
    await (session as GoalStorage).goals.save(
      TrainingGoal(
        type: GoalType.open,
        runDays: const {1, 3},
        maxSessionSeconds: 3600,
        weeklyCapSeconds: 7200,
        hardSessionEnabled: false,
        createdAt: DateTime.utc(2026, 11, 1),
      ),
      today: DateTime.utc(2026, 11, 1),
    );
    session = await service().restore(
      path: archivePath,
      password: _password,
      resetConfirmed: true,
    );
    final g = (await (session as GoalStorage).goals.goal())!;
    expect(g.type, GoalType.time);
    expect(g.distance, GoalDistance.tenKilometers);
    expect(g.targetSeconds, 3000.0);
    expect(g.runDays, {1, 3, 5});
    expect(g.hardSessionEnabled, isTrue);
    expect((await _dump(_dbOf(session)))['goals'], sourceDump['goals']);
  });

  test('Rundgang: Plan und Einheiten kommen über den Port zurück, '
      'Lauf-Zuordnung und Sekunden bleiben', () async {
    session = await service().restore(path: archivePath, password: _password);
    final repo = (session as PlanStorage).plans;
    final history = await repo.history();
    expect(history, hasLength(1));
    expect(history.single.trigger, PlanTrigger.create);
    expect(history.single.inputsJson, contains('"startWeeklyMinutes":120'));
    final u = (await repo.unitOn(DateTime.utc(2026, 11, 2)))!;
    expect(u.kind, PlanUnitKind.walkRun);
    expect(u.runId, 1);
    expect(u.pinned, isTrue);
    expect(u.segments.map((x) => x.kind), [
      PlanSegmentKind.walk,
      PlanSegmentKind.run,
    ]);
    expect(u.segments.map((x) => x.seconds), [300, 90]);
    expect(u.segments.last.intensity!.paceFastSecondsPerKm, 360.0);
    final rest = (await repo.unitOn(DateTime.utc(2026, 11, 3)))!;
    expect(rest.kind, PlanUnitKind.rest);
    expect(rest.runId, isNull);
    expect(rest.fixed, PlanUnitFixed.day);
    expect(rest.isRestDay, isTrue);
    expect(u.fixed, PlanUnitFixed.none);
    // Harte Einheit locker ersetzt: das Merkmal kommt über den Port zurück.
    final easy = (await repo.unitOn(DateTime.utc(2026, 11, 4)))!;
    expect(easy.kind, PlanUnitKind.easy);
    expect(easy.fixed, PlanUnitFixed.easyForHard);
    expect(easy.pinned, isTrue);
  });

  // Archive bleiben lesbar (Format 2 mit Schema 5 bis 18 und 20; 19 hat
  // keinen eigenen Vektor). Format 1
  // mit Schema 4 deckt archive_small ab. Die Abschnitte, die ein Schema nicht
  // kennt, sind danach leer.
  for (final (name, schema) in [
    ('archive_v2', 5),
    ('archive_v2_s6', 6),
    ('archive_v2_s7', 7),
    ('archive_v2_s8', 8),
    ('archive_v2_s9', 9),
    ('archive_v2_s10', 10),
    ('archive_v2_s11', 11),
    ('archive_v2_s12', 12),
    ('archive_v2_s13', 13),
    ('archive_v2_s14', 14),
    ('archive_v2_s15', 15),
    ('archive_v2_s16', 16),
    ('archive_v2_s17', 17),
    ('archive_v2_s18', 18),
    ('archive_v2_s20', 20),
    ('archive_v2_s21', 21),
    ('archive_v2_s22', 22),
  ]) {
    test('$name (Format 2, Schema $schema, unabhängige Umsetzung) lässt sich '
        'importieren', () async {
      final v =
          ((jsonDecode(File('$_vectors/vectors.json').readAsStringSync())
                      as Map)['vectors']
                  as List)
              .cast<Map>()
              .firstWhere((v) => v['name'] == name);
      session = await service(cipherFactory: createArchiveCipherInWorker)
          .restore(
            path: '$_vectors/$name.runarchv',
            password: v['password'] as String,
          );
      final lines = [
        for (final l in File('$_vectors/$name.jsonl').readAsLinesSync())
          jsonDecode(l) as Map<String, dynamic>,
      ];
      expect(lines.first['format'], 2);
      expect(lines.first['schema_version'], schema);
      String? cur;
      final expected = <String, List<Map<String, Object?>>>{};
      for (final l in lines) {
        if (l['type'] == 'section') cur = l['name'] as String;
        if (l['type'] == 'row') {
          final row = {...(l['data'] as Map).cast<String, Object?>()};
          // Archive bis Schema 21 haben die Spalten von Schema 22 nicht, der
          // Leser setzt `hc_auto` 0 und die Kraftangaben null.
          if (cur == 'manual_trainings') row.putIfAbsent('hc_auto', () => 0);
          if (cur == 'health_exercises') {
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
          (expected[cur!] ??= []).add(row);
        }
      }
      final got = await _dump(_dbOf(session));
      for (final e in expected.entries) {
        expect(got[e.key]!.length, e.value.length, reason: e.key);
      }
      // Schema 18: vier Sporteinheiten (Läufe 20 bis 23) dazu.
      expect(got['runs'], hasLength(schema >= 18 ? 6 : 2));
      final goal = await (session as GoalStorage).goals.goal();
      if (schema >= 7) {
        expect(got['goals'], hasLength(1));
        expect(got['goals']!.single['run_days'], 21);
        expect(got['goals']!.single['target_s'], 3000.0);
        expect(goal!.distance, GoalDistance.tenKilometers);
        expect(got['plans'], hasLength(1));
        expect(got['plans']!.single['goal_id'], 1);
        expect(got['plan_units'], hasLength(schema >= 8 ? 4 : 2));
        expect(got['plan_units']![0]['run_id'], 1);
        expect(got['plan_units']![0]['structure'], contains('"seconds":300'));
        expect(got['plan_units']![1]['run_id'], isNull);
        // Schema 7 kennt `fixed` nicht: jede Einheit liest sich mit 'none'
        // (auch der gepinnte Ruhetag); Schema 8 trägt die Festlegung.
        expect(
          [for (final u in got['plan_units']!) u['fixed']],
          schema >= 8
              ? ['none', 'day', 'kind', 'easyForHard']
              : ['none', 'none'],
        );
        if (schema >= 8) {
          final replaced = (await (session as PlanStorage).plans.unitOn(
            DateTime.utc(2026, 11, 11),
          ))!;
          expect(replaced.kind, PlanUnitKind.tempo);
          expect(replaced.fixed, PlanUnitFixed.kind);
          expect(replaced.pinned, isTrue);
          final easy = (await (session as PlanStorage).plans.unitOn(
            DateTime.utc(2026, 11, 12),
          ))!;
          expect(easy.kind, PlanUnitKind.easy);
          expect(easy.fixed, PlanUnitFixed.easyForHard);
        }
      } else {
        expect(got['plans'], isEmpty);
        expect(got['plan_units'], isEmpty);
        expect(got['goals'], isEmpty);
        expect(goal, isNull);
      }
      // RR-Pakete (WP26): ab Schema 9, BLOBs bitgleich zum Vektor (Hex, Python).
      final rr = got['raw_rr_packets']!;
      if (schema >= 9) {
        final want = expected['raw_rr_packets']!;
        expect(rr, hasLength(3));
        for (var i = 0; i < want.length; i++) {
          final hex = want[i]['rr']! as String;
          expect(rr[i]['rr'], [
            for (var k = 0; k < hex.length; k += 2)
              int.parse(hex.substring(k, k + 2), radix: 16),
          ]);
          expect(rr[i]['id'], want[i]['id']);
          expect(rr[i]['run_id'], want[i]['run_id']);
          expect(rr[i]['source'], want[i]['source']);
        }
        // Randwerte 0 und 65535 (uint16 LE) sind darin enthalten.
        expect(decodeRrIntervals(rr[0]['rr']! as Uint8List), [
          1024,
          0,
          65535,
          512,
        ]);
        expect(decodeRrIntervals(rr[2]['rr']! as Uint8List).first, 0);
      } else {
        expect(rr, isEmpty);
      }
      // Laufart und Laufbandeinstellungen (WP25): bis Schema 9 sind alle Läufe
      // gps; Schema 10 trägt mode (Lauf 7 treadmill) und Abschnitt 26.
      expect(
        {for (final r in got['runs']!) r['id']: r['mode']},
        {
          1: 'gps',
          7: schema >= 10 ? 'treadmill' : 'gps',
          if (schema >= 18) ...{
            20: 'sport',
            21: 'sport',
            22: 'sport',
            23: 'sport',
          },
        },
      );
      // Sportart (Schema 18): genau bei mode 'sport' gesetzt; ältere Archive
      // lesen null.
      expect(
        {for (final r in got['runs']!) r['id']: r['sport']},
        {
          1: null,
          7: null,
          if (schema >= 18) ...{
            20: 'rope',
            21: 'cycling',
            22: 'rowing',
            23: 'other',
          },
        },
      );
      final tm = got['treadmill_settings']!;
      if (schema >= 10) {
        expect(
          [
            for (final t in tm)
              [
                t['run_id'],
                t['offset_us'],
                t['speed_mps'],
                t['incline_percent'],
              ],
          ],
          [
            [7, 0, 2.5, 1.5],
            [7, 300000000, 3.0, null],
            [7, 600000000, 0.0, 0.0],
          ],
        );
        expect((await session.runs.get(7))!.mode, RunMode.treadmill);
        final settings = (await session.rawData.read(7)).beltSettings;
        expect(settings.map((s) => s.value.inclinePercent), [1.5, null, 0.0]);
        expect(settings[2].value.speedMetersPerSecond, 0.0);
      } else {
        expect(tm, isEmpty);
        expect((await session.runs.get(7))!.mode, RunMode.gps);
      }
      expect(got['reference_performances'], hasLength(schema >= 6 ? 3 : 0));
      expect(got['run_feedback'], hasLength(2));
      // Warnsignal (WP23): Abschnitt 21 trägt ab Schema 11 eine Zeile.
      expect(got['active_warning'], hasLength(schema >= 11 ? 1 : 0));
      final warning = await (session as WarningStorage).warning.read();
      if (schema >= 11) {
        expect(warning!.source, WarningSource.runFeedback);
        expect(warning.runId, 7);
        expect(warning.reportedOn, DateTime.utc(2026, 11, 18));
      } else {
        expect(warning, isNull);
      }
      // Health Connect (WP32): Abschnitte 27 bis 31 und manual_trainings.hc_id
      // ab Schema 12, Zeilen wertgleich zum Vektor; davor leer, hc_id leer.
      for (final n in [
        'health_sleep_sessions',
        'health_sleep_stages',
        'health_values',
        'health_exercises',
        'health_exercise_heart_rates',
      ]) {
        if (schema >= 12) {
          expect(got[n], isNotEmpty, reason: n);
          expect(got[n], expected[n], reason: n);
        } else {
          expect(got[n], isEmpty, reason: n);
        }
      }
      // Schema 20: vier Kraft-Nachträge dazu, Stufe genau bei strength_legs;
      // ältere Archive lesen leg_level null (FR-0199, PAR-238).
      expect(
        [
          for (final r in got['manual_trainings']!)
            '${r['id']}:${r['kind']}:${r['leg_level']}:${r['hc_id']}',
        ],
        [
          '1:other:null:null',
          '2:run:null:${schema >= 12 ? 'hc-ex-1' : null}',
          if (schema >= 20) ...[
            '3:strength_upper:null:null',
            '4:strength_legs:light:null',
            '5:strength_legs:moderate:null',
            '6:strength_legs:hard:null',
          ],
        ],
      );
      if (schema >= 20) {
        final kinds = {
          for (final t in await session.manualTrainings.list())
            t.id: (t.training.kind, t.training.legLevel),
        };
        expect(kinds[6], (
          ManualTrainingKind.strengthLegs,
          LegTrainingLevel.hard,
        ));
        expect(kinds[3], (ManualTrainingKind.strengthUpper, null));
      }
      // Schema 22 (FR-0023, FR-0199): Merker, Kraftangaben und geplante
      // Einheiten wertgleich; ältere Archive: 0, null, Tabelle leer.
      expect(
        [for (final r in got['manual_trainings']!) r['hc_auto']],
        [
          0,
          if (schema >= 22) 1 else 0,
          if (schema >= 20) ...[0, 0, 0, 0],
        ],
      );
      expect(got['health_planned_exercises'], hasLength(schema >= 22 ? 1 : 0));
      if (schema >= 22) {
        expect(
          got['health_planned_exercises'],
          expected['health_planned_exercises'],
        );
        final ex = got['health_exercises']!.single;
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
      }
      // Morgenmessungen (WP33): Abschnitte 32 und 33 ab Schema 13, Werte exakt,
      // BLOB als Bytes; ältere Archive lassen die Tabellen leer.
      final morning = await (session as MorningStorage).morning.list();
      expect(
        got['morning_measurements'],
        hasLength(schema >= 14 ? 3 : (schema >= 13 ? 2 : 0)),
      );
      expect(got['morning_rr_packets'], hasLength(schema >= 13 ? 2 : 0));
      if (schema >= 13) {
        final a = morning[0].value;
        final b = morning[1].value;
        expect(a.posture, RestingPosture.lying);
        expect(a.quality, PpgQuality.good);
        expect(a.restingHrBpm, 52.3);
        expect(a.rmssdMs, 41.5);
        expect(a.timingNoiseMs, 12.25);
        expect(a.sleepBand, SleepBand.from6to7);
        expect(a.beforeValidation, isTrue);
        expect(a.outsideWindow, isFalse);
        expect(a.utcOffset, const Duration(hours: 1));
        expect(a.cameraIntervalsMs, [1100.5, 1180.25, 1150.0]);
        expect(b.posture, RestingPosture.sitting);
        expect(b.quality, PpgQuality.limited);
        expect(b.rmssdMs, isNull);
        expect(b.timingNoiseMs, isNull);
        expect(b.sleepBand, isNull);
        expect(b.beforeValidation, isFalse);
        expect(b.outsideWindow, isTrue);
        expect(b.utcOffset, const Duration(hours: -3, minutes: -30));
        expect(b.cameraIntervalsMs, isEmpty);
        // Schema 16: gewählte Messung des Tages; ältere Archive lesen 0.
        expect(
          [for (final m in morning) m.value.chosen],
          [schema >= 16, for (var i = 1; i < morning.length; i++) false],
        );
        // Schema 14 (WP37): neue Spalten; ältere Archive lesen sie als null.
        expect(b.windowStartS, isNull);
        expect(b.restSkippedAfterS, isNull);
        expect(a.unusableReason, isNull);
        final raw = await (session as MorningStorage).morning.rawSignal(
          morning[0].id,
        );
        final devices = await session.devices.list();
        if (schema >= 14) {
          expect(a.windowStartS, 5.0);
          expect(a.windowEndS, 65.0);
          expect(a.restSkippedAfterS, 37.5);
          expect(a.methodVersion, 2);
          final c = morning[2].value;
          expect(c.quality, PpgQuality.unusable);
          expect(c.restingHrBpm, isNull);
          expect(c.unusableReason, MorningUnusableReason.noFinger);
          expect(c.isUsable, isFalse);
          expect(raw!.frames, hasLength(3));
          expect(raw.frames[1].t, 0.033);
          expect(raw.frames[2].r16.last, 207.0);
          expect(raw.frames[0].g16[1], 38.5);
          expect(raw.exposureTimeNs, 16666666);
          expect(raw.iso, 100);
          expect(raw.timestampSource, CameraTimestampSource.realtime);
          expect(raw.rollingShutterSkewNs, isNull);
          expect(raw.torchStrength, 1);
          expect(raw.frameGapCount, 1);
          expect(raw.frameGapTotalS, 0.125);
          expect(raw.saturatedFraction, isNull);
          final raw2 = await (session as MorningStorage).morning.rawSignal(
            morning[1].id,
          );
          if (schema >= 15) {
            // Schema 15: verwendete Kamera im Rohsignal.
            expect(raw.cameraId, '0');
            expect(raw.physicalCameraId, '2');
            expect(raw.focalLengthMm, 2.2);
            expect(raw2!.frames, hasLength(1));
            expect(raw2.cameraId, '1');
            expect(raw2.physicalCameraId, isNull);
            expect(raw2.focalLengthMm, isNull);
            if (schema >= 17) {
              // Schema 17: ISP-Werte je Bild (NaN = nicht gemeldet) und
              // gesetzte Schalter.
              final isp = raw.ispFrames!;
              expect(isp, hasLength(3));
              expect(isp[0][0], 1.5);
              expect(isp[0][11], 33333333);
              expect(isp[1][0].isNaN, isTrue);
              expect(isp[1][16].isNaN, isTrue);
              expect(isp[1][12], 401);
              expect(isp[2].every((v) => v.isNaN), isTrue);
              expect(raw.diagnostics, {
                PpgCameraDiagnostic.noiseReductionOff,
                PpgCameraDiagnostic.awbFixed,
              });
              expect(raw.awbVariant, PpgAwbVariant.matrix);
            } else {
              // Archive bis Schema 16: nicht aufgezeichnet, keine Schalter.
              expect(raw.ispFrames, isNull);
              expect(raw.diagnostics, isEmpty);
              expect(raw.awbVariant, isNull);
            }
            expect(raw2.ispFrames, isNull);
            expect(raw2.diagnostics, isEmpty);
            expect(raw2.awbVariant, isNull);
          } else {
            // Archive bis Schema 14 lesen die Kamera-Angaben als null.
            expect(raw.cameraId, isNull);
            expect(raw.physicalCameraId, isNull);
            expect(raw.focalLengthMm, isNull);
            expect(raw2, isNull);
          }
          expect(devices.map((d) => d.lastUsedAt), [
            DateTime.fromMicrosecondsSinceEpoch(1792003600000000, isUtc: true),
            null,
          ]);
        } else {
          expect(raw, isNull);
          expect(devices.map((d) => d.lastUsedAt), everyElement(isNull));
        }
        final rr = await (session as MorningStorage).morning.beltPackets(
          morning[0].id,
        );
        expect(rr.map((p) => p.value.intervals), [
          [1024, 0, 65535, 512],
          [1000],
        ]);
        expect(rr.map((p) => p.value.source), ['ble', 'ble2']);
        expect(
          await (session as MorningStorage).morning.beltPackets(morning[1].id),
          isEmpty,
        );
      } else {
        expect(morning, isEmpty);
      }
    });
  }

  test('neg_s22_auto_state_unknown (Stand adopted) auf leerer App: '
      'beschädigt, keine Zeile, App bleibt leer', () async {
    final v =
        ((jsonDecode(File('$_vectors/vectors.json').readAsStringSync())
                    as Map)['vectors']
                as List)
            .cast<Map>()
            .firstWhere((v) => v['name'] == 'neg_s22_auto_state_unknown');
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await expectLater(
      service(cipherFactory: createArchiveCipherInWorker).restore(
        path: '$_vectors/${v['file']}',
        password: v['password'] as String,
      ),
      throwsA(
        isA<ArchiveImportException>().having(
          (e) => e.failure,
          'failure',
          ArchiveImportFailure.damaged,
        ),
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    final got = await _dump(_dbOf(session));
    expect(got['health_exercises'], isEmpty);
    expect(got['health_planned_exercises'], isEmpty);
    expect(got['manual_trainings'], isEmpty);
    expect(await files.importExists(), isFalse);
  });

  test('neg_s21_legs_level_6 (Stufe 6) auf leerer App: beschädigt, keine '
      'Angabe, App bleibt leer', () async {
    final v =
        ((jsonDecode(File('$_vectors/vectors.json').readAsStringSync())
                    as Map)['vectors']
                as List)
            .cast<Map>()
            .firstWhere((v) => v['name'] == 'neg_s21_legs_level_6');
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await expectLater(
      service(cipherFactory: createArchiveCipherInWorker).restore(
        path: '$_vectors/${v['file']}',
        password: v['password'] as String,
      ),
      throwsA(
        isA<ArchiveImportException>().having(
          (e) => e.failure,
          'failure',
          ArchiveImportFailure.damaged,
        ),
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    final got = await _dump(_dbOf(session));
    expect(got['morning_legs'], isEmpty);
    expect(got['runs'], isEmpty);
    expect(await files.importExists(), isFalse);
  });

  test('archive_small (Vektor der unabhängigen Umsetzung) lässt sich importieren, Zeilen gleich', () async {
    session = await service(cipherFactory: createArchiveCipherInWorker).restore(
      path: '$_vectors/archive_small.runarchv',
      password: _smallPassword,
    );
    final lines = [
      for (final l in File('$_vectors/archive_small.jsonl').readAsLinesSync())
        jsonDecode(l) as Map<String, dynamic>,
    ];
    String? cur;
    final expected = <String, List<Map<String, Object?>>>{};
    for (final l in lines) {
      if (l['type'] == 'section') cur = l['name'] as String;
      if (l['type'] == 'row') {
        (expected[cur!] ??= []).add((l['data'] as Map).cast<String, Object?>());
      }
    }
    // Echter Schema-4-Inhalt (unabhängige Umsetzung): ohne die Abschnitte aus
    // Schema 5, die neuen Tabellen sind danach leer.
    expect(lines.first['schema_version'], 4);
    expect(expected.keys, isNot(contains('reference_performances')));
    final got = await _dump(_dbOf(session));
    expect(got['reference_performances'], isEmpty);
    expect(got['rejected_suggestions'], isEmpty);
    expect(
      await (session as PredictionStorage).prediction.references(),
      isEmpty,
    );
    for (final e in expected.entries) {
      expect(got[e.key]!.length, e.value.length, reason: e.key);
      // Nur Ganzzahl-/Textspalten vergleichbar ohne Gleitkomma-Normalisierung.
      expect(
        [for (final r in got[e.key]!) r['id'] ?? r['key']],
        [for (final r in e.value) r['id'] ?? r['key']],
        reason: e.key,
      );
    }
    expect(await session.consents.all(), isEmpty);
    // Format 1 (Schema 4) kennt die Angaben und Trainings nicht: leer.
    expect(got['run_feedback'], isEmpty);
    expect(got['manual_trainings'], isEmpty);
    expect(await session.manualTrainings.list(), isEmpty);
    expect(await session.subjective.readAll(), isEmpty);
  });

  test(
    'Alles löschen, dann Reimport: Angaben, sRPE und Trainings sind wieder da',
    () async {
      final before = await _dump(_dbOf(session));
      expect(before['run_feedback'], isEmpty); // leere App
      session = await service().restore(path: archivePath, password: _password);
      final restored = await _dump(_dbOf(session));
      expect(restored['run_feedback'], sourceDump['run_feedback']);
      expect(restored['manual_trainings'], sourceDump['manual_trainings']);
      await session.deleteAll();
      final empty = await _dump(_dbOf(session));
      expect(empty['run_feedback'], isEmpty);
      expect(empty['manual_trainings'], isEmpty);
      expect(await ArchiveRestoreService.isEmpty(session), isTrue);
      session = await service().restore(path: archivePath, password: _password);
      final again = await _dump(_dbOf(session));
      expect(again['run_feedback'], sourceDump['run_feedback']);
      expect(again['manual_trainings'], sourceDump['manual_trainings']);
      final fb = (await session.subjective.read(1))!;
      expect(fb.subjective.rpe, 5);
      expect(fb.srpe!.points, 225.0);
      final trainings = await session.manualTrainings.list();
      expect(trainings, hasLength(2));
      // Datum in der Zukunft wurde angenommen.
      expect(trainings.map((t) => t.training.isoDay), contains('2026-11-20'));
    },
  );

  test('nachgetragene Trainings machen die App nicht leer', () async {
    expect(await ArchiveRestoreService.isEmpty(session), isTrue);
    await session.manualTrainings.add(
      ManualTraining(
        day: DateTime.utc(2026, 11, 1),
        kind: ManualTrainingKind.other,
        duration: const Duration(minutes: 45),
        rpe: 5,
      ),
    );
    expect(await ArchiveRestoreService.isEmpty(session), isFalse);
  });

  group('Fehler: aktive Datenbank unverändert, keine Zwischendatenbank', () {
    Future<void> expectUntouched(
      Future<Object?> Function() run,
      ArchiveImportFailure f,
    ) async {
      await addOldData();
      final before = await _dump(_dbOf(session));
      await expectLater(
        run(),
        throwsA(
          isA<ArchiveImportException>().having((e) => e.failure, 'failure', f),
        ),
      );
      expect(await _dump(_dbOf(session)), before);
      expect(await files.importExists(), isFalse);
      expect(appFiles().where((n) => n.contains('.import')), isEmpty);
    }

    final meta = jsonDecode(
      File('$_vectors/vectors.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    const failures = {
      'wrong_password_or_start_damaged':
          ArchiveImportFailure.wrongPasswordOrDamaged,
      'corrupt': ArchiveImportFailure.damaged,
      'unknown_version': ArchiveImportFailure.unsupportedVersion,
      'unsupported_parameters': ArchiveImportFailure.unsupportedParameters,
      'not_an_archive': ArchiveImportFailure.notAnArchive,
    };
    for (final v
        in (meta['vectors'] as List).cast<Map<String, dynamic>>().where(
          (v) => v['expect'] != 'ok',
        )) {
      test('Negativvektor ${v['name']}', () async {
        await expectUntouched(
          () => service(cipherFactory: createArchiveCipherInWorker).restore(
            path: '$_vectors/${v['file']}',
            password: v['password'] as String,
            resetConfirmed: true,
          ),
          failures[v['expect']]!,
        );
      });
    }

    final cases = <String, (String, void Function(Map<String, Object?>), int)>{
      'CHECK: runs.state unbekannt': ('runs', (d) => d['state'] = 'bogus', 0),
      'Fremdschlüssel: Rohposition ohne Lauf': (
        'raw_positions',
        (d) => d['run_id'] = 99,
        0,
      ),
      'Trigger: Wert ohne Grund': (
        'computed_values',
        (d) {
          d['value_real'] = null;
          d['unavailable_reason'] = null;
        },
        1,
      ),
      'Fremdschlüssel: Referenz verweist auf fehlenden Lauf': (
        'reference_performances',
        (d) => d['run_id'] = 99,
        1,
      ),
      'Fremdschlüssel: abgelehnter Vorschlag ohne Lauf': (
        'rejected_suggestions',
        (d) => d['run_id'] = 99,
        0,
      ),
      'CHECK: Referenz mit unbekannter Art': (
        'reference_performances',
        (d) => d['kind'] = 'marathon',
        0,
      ),
      'CHECK: bestätigter Lauf ohne Lauf-ID': (
        'reference_performances',
        (d) => d['run_id'] = null,
        1,
      ),
      'CHECK: Referenz mit ungültigem Datum': (
        'reference_performances',
        (d) => d['performed_on'] = '1.10.2026',
        0,
      ),
      // WP21 (Schema 7): das Ziel; Wertemengen und Zieltyp-Regeln der Datenbank.
      'Leser: Ziel mit Zeichenkette statt Lauftage-Maske': (
        'goals',
        (d) => d['run_days'] = '21',
        0,
      ),
      'CHECK: Ziel mit unbekanntem Typ': (
        'goals',
        (d) => d['type'] = 'marathon',
        0,
      ),
      'CHECK: Ziel ohne Lauftage': ('goals', (d) => d['run_days'] = 0, 0),
      'CHECK: Zeitziel ohne Zielzeit': (
        'goals',
        (d) => d['target_s'] = null,
        0,
      ),
      'CHECK: Ziel mit unbekannter Strecke': (
        'goals',
        (d) => d['distance'] = '42k',
        0,
      ),
      'CHECK: Ziel mit ungültigem Datum': (
        'goals',
        (d) => d['target_date'] = '2027-02-30',
        0,
      ),
      'CHECK: Ziel mit unbekanntem Stand zum 30-Minuten-Lauf': (
        'goals',
        (d) => d['can_run_30'] = 'maybe',
        0,
      ),
      'CHECK: Ziel mit Schalter 2': ('goals', (d) => d['hard_session'] = 2, 0),
      'CHECK: zweites Ziel (id 2)': ('goals', (d) => d['id'] = 2, 0),
      'Fremdschlüssel: Abschnitt ohne Wert': (
        'value_sections',
        (d) => d['computed_value_id'] = 999,
        0,
      ),
      'Eindeutigkeit: doppelter Wert je Lauf': (
        'computed_values',
        (d) {
          d['value_key'] = 'zone_time.unbekannt';
          d['run_id'] = 1;
        },
        3,
      ),
      // WP18 (Format 2): Angaben zum Lauf und nachgetragene Trainings.
      'Leser: RPE 11': ('run_feedback', (d) => d['rpe'] = 11, 0),
      'Leser: RPE 5.5': ('run_feedback', (d) => d['rpe'] = 5.5, 0),
      'Leser: Befinden 0': ('run_feedback', (d) => d['wellbeing'] = 0, 0),
      'Leser: sRPE-Wert passt nicht zu Dauer mal RPE': (
        'run_feedback',
        (d) => d['srpe_points'] = 226.0,
        0,
      ),
      'CHECK: sRPE-Spalten nicht alle gesetzt': (
        'run_feedback',
        (d) => d['srpe_method'] = null,
        0,
      ),
      'CHECK: Warnsignal-Antwort ohne Beschwerden': (
        'run_feedback',
        (d) => d['complaints'] = null,
        0,
      ),
      'CHECK: Warnsignal-Antwort unbekannt': (
        'run_feedback',
        (d) => d['warning_answer'] = 'vielleicht',
        0,
      ),
      'Fremdschlüssel: Plan ohne Ziel': ('plans', (d) => d['goal_id'] = 99, 0),
      'Fremdschlüssel: Einheit ohne Plan': (
        'plan_units',
        (d) => d['plan_id'] = 99,
        0,
      ),
      'Fremdschlüssel: Einheit ohne Lauf': (
        'plan_units',
        (d) => d['run_id'] = 99,
        0,
      ),
      'CHECK: Plan unbekannter Auslöser': (
        'plans',
        (d) => d['trigger'] = 'sometimes',
        0,
      ),
      'CHECK: Einheit unbekannte Festlegung': (
        'plan_units',
        (d) => d['fixed'] = 'other',
        0,
      ),
      'CHECK: Einheit easyForHard nicht locker': (
        'plan_units',
        (d) => d['kind'] = 'tempo',
        2,
      ),
      'CHECK: Einheit easyForHard ohne Termin': (
        'plan_units',
        (d) => d['pinned'] = 0,
        2,
      ),
      'CHECK: Einheit unbekannte Art': (
        'plan_units',
        (d) => d['kind'] = 'swim',
        0,
      ),
      'Leser: Plan-Eingaben kein JSON': (
        'plans',
        (d) => d['inputs'] = '{nope',
        0,
      ),
      'Leser: Einheit-Struktur kein JSON': (
        'plan_units',
        (d) => d['structure'] = '[1,',
        1,
      ),
      'Leser: Einheit mit ungültigem Tag': (
        'plan_units',
        (d) => d['day'] = '2026-02-30',
        0,
      ),
      'Fremdschlüssel: Angabe ohne Lauf': (
        'run_feedback',
        (d) => d['run_id'] = 99,
        0,
      ),
      'Leser: Training Dauer 0': (
        'manual_trainings',
        (d) => d['duration_s'] = 0,
        0,
      ),
      'Leser: Training RPE 11': ('manual_trainings', (d) => d['rpe'] = 11, 1),
      'CHECK: Training ungültiges Datum': (
        'manual_trainings',
        (d) => d['day'] = '2026-02-30',
        0,
      ),
      'CHECK: Training unbekannte Art': (
        'manual_trainings',
        (d) => d['kind'] = 'swim',
        0,
      ),
      'Leser: Kraft Beine ohne Stufe': (
        'manual_trainings',
        (d) => d['kind'] = 'strength_legs',
        0,
      ),
      'Leser: Sonstiges mit Stufe': (
        'manual_trainings',
        (d) => d['leg_level'] = 'light',
        0,
      ),
      'Leser: Kraft Beine mit unbekannter Stufe': (
        'manual_trainings',
        (d) => d
          ..['kind'] = 'strength_legs'
          ..['leg_level'] = 'heavy',
        0,
      ),
    };
    for (final c in cases.entries) {
      test(c.key, () async {
        final lines = _mutate(
          archiveLines,
          c.value.$1,
          c.value.$2,
          index: c.value.$3,
        );
        final f = File('${work.path}/bad.runarchv')
          ..writeAsBytesSync(await _encrypt(lines, archiveSalt));
        await expectUntouched(
          () => service().restore(
            path: f.path,
            password: _password,
            resetConfirmed: true,
          ),
          ArchiveImportFailure.damaged,
        );
      });

      // SEC-0009: Die Prüfung vor dem Löschen der alten Datei muss dieselben
      // Beschränkungen der Datenbank anwenden wie der Dienst.
      test('Vorprüfung (SEC-0009) lehnt ab: ${c.key}', () async {
        final lines = _mutate(
          archiveLines,
          c.value.$1,
          c.value.$2,
          index: c.value.$3,
        );
        final f = File('${work.path}/bad.runarchv')
          ..writeAsBytesSync(await _encrypt(lines, archiveSalt));
        await expectLater(
          verifyArchive(
            path: f.path,
            password: _password,
            files: files,
            cipherFactory: _cachedCipher(),
            clock: FakeClock(DateTime.utc(2026, 11, 20, 12)),
          ),
          throwsA(
            isA<ArchiveImportException>().having(
              (e) => e.failure,
              'failure',
              ArchiveImportFailure.damaged,
            ),
          ),
        );
        expect(appFiles().where((n) => n.contains('.import')), isEmpty);
      });
    }

    test(
      'Vorprüfung (SEC-0009): gültiges Archiv besteht, nichts bleibt',
      () async {
        await verifyArchive(
          path: archivePath,
          password: _password,
          files: files,
          cipherFactory: _cachedCipher(),
          clock: FakeClock(DateTime.utc(2026, 11, 20, 12)),
        );
        expect(appFiles().where((n) => n.contains('.import')), isEmpty);
      },
    );

    test('Fehler des Ziels (Zwischendatenbank nicht anlegbar): Zielfehler, unverändert', () async {
      final blocked = FileDatabaseFiles(
        activePath,
        importPath: (Directory(
          '${work.path}/verzeichnis.import',
        )..createSync()).path,
      );
      await expectUntouched(
        () => service(
          f: blocked,
        ).restore(path: archivePath, password: _password, resetConfirmed: true),
        ArchiveImportFailure.targetFailed,
      );
    });
  });

  group('Kein Klartext in der Zwischendatenbank', () {
    test(
      'Marke nirgends im Arbeitsverzeichnis, auch nicht kurz vor commit',
      () async {
        final spy = _SpySink(
          DriftArchiveSink(
            storage: EncryptedStorage(files.importPath),
            key: () => key,
            files: files,
          ),
        );
        var checked = false;
        spy.beforeCommit = () async {
          checked = true;
          // Die Zwischendatenbank existiert mit allen Zeilen, ist aber verschlüsselt.
          final imp = File(files.importPath);
          expect(imp.existsSync(), isTrue);
          expect(imp.lengthSync(), greaterThan(0));
          expect(defaultFileEncryptedProbe(files.importPath), isTrue);
          expect(_leaks(work), isEmpty);
        };
        session = await service(sink: spy)
            .restore(path: archivePath, password: _password);
        expect(checked, isTrue);
        expect(_leaks(work), isEmpty);
        // Positivkontrolle: Die Marke steht in den Daten (sonst wäre die Suche leer).
        final rows = await _dbOf(session)
            .customSelect('SELECT source FROM raw_positions')
            .get();
        expect(rows.single.data['source'], fixtureMarker);
      },
    );

    test('Positivkontrolle der Suche: Klartext-Datei wird gefunden', () {
      File('${work.path}/plain.txt').writeAsStringSync('x $fixtureMarker y');
      expect(_leaks(work), hasLength(1));
    });
  });

  group('Abbruch und Prozessende', () {
    test('Prozessende mitten im Einlesen: aktive unverändert, Rest wird beim Start gelöscht', () async {
      await addOldData();
      final before = await _dump(_dbOf(session));
      final spy = _SpySink(
        DriftArchiveSink(
          storage: EncryptedStorage(files.importPath),
          key: () => key,
          files: files,
        ),
      )..crashAtInsert = 3;
      await expectLater(
        service(
          sink: spy,
        ).restore(path: archivePath, password: _password, resetConfirmed: true),
        throwsA(isA<ArchiveImportException>()),
      );
      expect(await _dump(_dbOf(session)), before);
      expect(
        await files.importExists(),
        isTrue,
        reason: 'getöteter Prozess räumt nicht auf',
      );
      // Start-Ablauf: Rest löschen, Datenbank öffnen.
      await session.close();
      await makeFiles().deleteImport();
      expect(appFiles(), isNot(contains(contains('.import'))));
      session = await openActive();
      expect(await _dump(_dbOf(session)), before);
    });

    test('Prozessende vor commit (Zwischendatenbank voll, nicht festgeschrieben): nie getauscht', () async {
      await addOldData();
      final before = await _dump(_dbOf(session));
      final spy = _SpySink(
        DriftArchiveSink(
          storage: EncryptedStorage(files.importPath),
          key: () => key,
          files: files,
        ),
      );
      spy.beforeCommit = () async =>
          throw StateError('Prozess endet vor commit');
      await expectLater(
        service(
          sink: spy,
        ).restore(path: archivePath, password: _password, resetConfirmed: true),
        throwsA(isA<ArchiveImportException>()),
      );
      expect(await _dump(_dbOf(session)), before);
    });

    final steps = FileDatabaseFiles.replaceSteps;
    for (var n = 0; n < steps.length; n++) {
      test(
        'Prozessende vor/nach Tauschschritt ${steps[n]}: alter oder ganz neuer Stand',
        () async {
          await addOldData();
          final old = await _dump(_dbOf(session));
          hook = (s) {
            if (s == steps[n]) throw StateError('Prozess endet bei $s');
          };
          final f = makeFiles();
          await expectLater(
            service(f: f).restore(
              path: archivePath,
              password: _password,
              resetConfirmed: true,
            ),
            throwsA(isA<ArchiveRestoreException>()),
          );
          await session.close();
          // Neuer Start: Rest löschen, normal öffnen.
          hook = null;
          await makeFiles().deleteImport();
          session = await openActive();
          final now = await _dump(_dbOf(session));
          final expected = steps[n] == 'renamed' ? sourceDump : old;
          expect(now, expected, reason: 'Schritt ${steps[n]}');
          expect(now, anyOf(old, sourceDump));
          expect(appFiles().where((x) => x.contains('.import')), isEmpty);
          expect(now['runs'], isNotEmpty, reason: 'nie leer');
        },
      );
    }
  });

  test('swapFailed trägt die neu geöffnete Sitzung (alter Stand)', () async {
    await addOldData();
    hook = (s) {
      if (s == 'rename') throw StateError('Tausch scheitert');
    };
    final old = session;
    Object? error;
    try {
      await service().restore(
        path: archivePath,
        password: _password,
        resetConfirmed: true,
      );
    } catch (e) {
      error = e;
    }
    hook = null;
    expect(error, isA<ArchiveRestoreException>());
    final e = error! as ArchiveRestoreException;
    expect(e.failure, ArchiveRestoreFailure.swapFailed);
    expect(e.session, isNotNull);
    expect(e.session, isNot(same(old)));
    final rows = await _dbOf(e.session!)
        .customSelect('SELECT id FROM runs WHERE id = 77')
        .get();
    expect(rows, hasLength(1));
  });

  test('zweite Verbindung offen, kein Checkpoint beim close: swapFailed, alter Stand, Zwischendatei weg', () async {
    await addOldData();
    final other = await openActive();
    final gate = Completer<void>();
    final started = Completer<void>();
    final reading = _dbOf(other).transaction(() async {
      await _dbOf(other).customSelect('SELECT * FROM runs').get();
      started.complete();
      await gate.future;
    });
    await started.future;
    Object? error;
    try {
      await service().restore(
        path: archivePath,
        password: _password,
        resetConfirmed: true,
      );
    } catch (e) {
      error = e;
    }
    gate.complete();
    await reading;
    await other.close();
    expect(error, isA<ArchiveRestoreException>());
    expect(
      (error! as ArchiveRestoreException).failure,
      ArchiveRestoreFailure.swapFailed,
    );
    expect(await files.importExists(), isFalse);
  });

  group('FileDatabaseFiles', () {
    test(
      'replaceWithImport entfernt -wal/-shm/-journal beider Seiten',
      () async {
        await session.close();
        for (final s in ['', '-shm', '-journal']) {
          File('$activePath$s').writeAsBytesSync([1, 2, 3]);
        }
        File('$activePath-wal').writeAsBytesSync([]); // leer: eingecheckt
        for (final s in ['-wal', '-shm', '-journal']) {
          File('${files.importPath}$s').writeAsBytesSync([9]);
        }
        File(files.importPath).writeAsBytesSync([7, 7, 7, 7]);
        await files.replaceWithImport();
        expect(File(activePath).readAsBytesSync(), [7, 7, 7, 7]);
        expect(appFiles(), ['running_app.db']);
        session = await openActive().catchError((_) => session);
      },
    );

    test(
      'aktives -wal mit Inhalt (nicht eingecheckt): kein Tausch, Daten bleiben',
      () async {
        // Zustand nach einem Prozessende ohne Checkpoint: Hauptdatei alt, die
        // Läufe stehen nur im -wal.
        await addOldData();
        final snap = Directory('${work.path}/snap')..createSync();
        File(activePath).copySync('${snap.path}/db');
        File('$activePath-wal').copySync('${snap.path}/wal');
        File('$activePath-shm').copySync('${snap.path}/shm');
        await session.close();
        File('${snap.path}/db').copySync(activePath);
        File('${snap.path}/wal').copySync('$activePath-wal');
        File('${snap.path}/shm').copySync('$activePath-shm');
        expect(File('$activePath-wal').lengthSync(), greaterThan(0));
        File(files.importPath).writeAsBytesSync([7, 7, 7, 7]);
        final walBefore = File('$activePath-wal').readAsBytesSync();
        hook = (s) {
          if (s == 'rename') throw StateError('Prozess endet bei $s');
        };
        await expectLater(
          files.replaceWithImport(),
          throwsA(isA<FileSystemException>()),
        );
        expect(File('$activePath-wal').readAsBytesSync(), walBefore);
        hook = null;
        await files.deleteImport();
        session = await openActive();
        final runs = await _dbOf(session)
            .customSelect('SELECT id FROM runs WHERE id = 77')
            .get();
        expect(runs, hasLength(1), reason: 'Lauf 77 darf nicht verloren sein');
      },
    );

    test('deleteImport löscht alle vier Dateien und nur diese', () async {
      for (final s in ['', '-wal', '-shm', '-journal']) {
        File('${files.importPath}$s').writeAsBytesSync([1]);
      }
      expect(await files.importExists(), isTrue);
      expect(await files.exist(), isTrue, reason: 'aktive Datenbank');
      await files.deleteImport();
      expect(await files.importExists(), isFalse);
      expect(File(activePath).existsSync(), isTrue);
    });

    test('exist zählt die Zwischendatenbank nicht (kein Schlüssel-Neubeginn durch Reste)', () async {
      await session.close();
      await files.deleteAll();
      File(files.importPath).writeAsBytesSync([1]);
      expect(await files.exist(), isFalse);
      expect(await files.importExists(), isTrue);
      await files.deleteImport();
      session = await openActive();
    });

    test(
      'replaceWithImport ohne Zwischendatenbank wirft und ändert nichts',
      () async {
        await session.close();
        final before = File(activePath).readAsBytesSync();
        await expectLater(
          files.replaceWithImport(),
          throwsA(isA<FileSystemException>()),
        );
        expect(File(activePath).readAsBytesSync(), before);
        session = await openActive();
      },
    );
  });
}

/// Dateien unter [dir] mit der Marke im Klartext oder mit dem Klartext-
/// SQLite-Kopf.
List<String> _leaks(Directory dir) {
  final bad = <String>[];
  final needle = utf8.encode(fixtureMarker);
  for (final e in dir.listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final data = e.readAsBytesSync();
    var found = false;
    outer:
    for (var i = 0; i + needle.length <= data.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (data[i + j] != needle[j]) continue outer;
      }
      found = true;
      break;
    }
    final plainHead =
        data.length >= 16 &&
        List.generate(15, (i) => data[i]).toString() ==
            plainSqliteHeader.sublist(0, 15).toString();
    if (found || plainHead) bad.add(e.path);
  }
  return bad;
}
