import 'package:core/core.dart'
    show StorageFailure, legacyPreprocessingChainVersion;
import 'package:drift/drift.dart';

import 'connection_setup.dart' show ConnectionSetupFailure;

part 'app_database.g.dart';

/// Ein Migrationsschritt von Version `n` auf `n + 1`.
typedef MigrationStep = Future<void> Function(Migrator m);

/// Die Tabellen stehen in `schema.drift` (Schema Phase 1, ab Version 3 mit value_sections).
@DriftDatabase(include: {'schema.drift'})
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Version 1: Phase 1 (WP02 Teil B). Version 2: Tempo, Tempo- und
  /// Vertikalgenauigkeit je Rohposition (WP06 Teil C, K12). Version 3: value_sections
  /// und Grund-, Basis- und Versatzspalten (WP09 D1/D2a). Version 4: Bestpace, Rundenzahl und Zeit mit Puls in
  /// `preprocessing_results` (WP10). Version 5: Angaben zum Lauf
  /// (`run_feedback`) und nachgetragene Trainings (`manual_trainings`, WP18).
  /// Version 6: Referenzleistungen und abgelehnte Vorschläge der
  /// Leistungsprognose (WP20). Version 7: Trainingsziel (`goals`,
  /// WP21 Teil B) und Plan (`plans`, `plan_units`, WP21 Teil C).
  /// Version 8: Festlegung des Nutzers je Einheit (`plan_units.fixed`, WP22:
  /// Art ersetzt, harte Einheit locker ersetzt, Ruhetag). Version 9:
  /// RR-Intervalle je BLE-Paket (`raw_rr_packets`, WP26). Version 10: Laufart
  /// (`runs.mode`) und Laufbandeinstellungen (`treadmill_settings`, WP25).
  /// Version 11: aktives Warnsignal (`active_warning`, WP23). Version 12:
  /// Health-Connect-Import (`health_*`, `manual_trainings.hc_id`, WP32). Version 13:
  /// Morgenmessungen und ihre Gurt-RR (`morning_measurements`,
  /// `morning_rr_packets`, WP33). Version 14: Morgenmessung mit Fenster, Stufe
  /// unbrauchbar und übersprungener Ruhephase, Kamera-Rohsignal
  /// (`morning_raw_signals`) und `known_devices.last_used_at_us` (WP37).
  /// Version 15: verwendete Kamera im Rohsignal (`morning_raw_signals.camera_id`,
  /// `physical_camera_id`, `focal_length_mm`, FR-0220).
  /// Version 16: gewählte Morgenmessung des Tages (`morning_measurements.chosen`,
  /// PAR-160K). Version 17: Diagnose der Bildverarbeitung im Rohsignal
  /// (`morning_raw_signals.isp_frames`, `diag_*`, FR-0217). Version 18: andere
  /// Sportart (`runs.mode` 'sport', `runs.sport`, FR-0221). Version 19:
  /// Kettenversion der Vorverarbeitung an berechneten Werten
  /// (`computed_values.preprocessing_version`, ADR-0004). Version 20:
  /// Kraftarten und Stufe beim Beintraining an nachgetragenen Trainings
  /// (`manual_trainings.kind`, `leg_level`, DEC-0077, PAR-238). Version 21:
  /// Morgenfrage „Beine“ (`morning_legs`, FR-0225). Version 22: Kraftangaben
  /// und Stand der automatischen Übernahme an importierten Einheiten
  /// (`health_exercises.rpe`, `strength_area`, `leg_level`, `auto_state`,
  /// `auto_day`), Merker `manual_trainings.hc_auto` und geplante Einheiten
  /// (`health_planned_exercises`, FR-0023, FR-0199). Jede spätere Änderung erhöht die
  /// Zahl (Literal, damit `drift_dev schema dump` sie lesen kann), ergänzt
  /// einen Eintrag in [migrationSteps] und einen neuen Dump in `drift_schemas/`.
  @override
  int get schemaVersion => 22;

  /// Schritt `n` überführt Version `n` in `n + 1`. Tests hängen für die
  /// nächste Version einen synthetischen Schritt an.
  Map<int, MigrationStep> get migrationSteps => {
    1: (m) async {
      // Bestehende Zeilen bekommen NULL (nicht geliefert), nie 0.
      await m.addColumn(rawPositions, rawPositions.speedMps);
      await m.addColumn(rawPositions, rawPositions.speedAccuracyMps);
      await m.addColumn(rawPositions, rawPositions.verticalAccuracyM);
    },
    // 2 -> 3 (WP09): neue Tabelle samt Triggern, Grund-, Basis- und Versatzspalten.
    2: (Migrator m) async {
      await m.create(valueSections);
      await m.create(valueSectionsOriginalImmutable);
      await m.create(valueSectionsOriginalNoLateInsert);
      await m.addColumn(computedValues, computedValues.unavailableReason);
      // Alte Zeilen ohne Wert hatten keinen Grund; sie bekommen den
      // allgemeinen (insufficientData), damit die Regel für alle Zeilen gilt.
      // Das Original ist per Trigger unveränderlich: nur hierfür ausnehmen.
      await m.drop(computedValuesOriginalImmutable);
      await customStatement(
        "UPDATE computed_values SET unavailable_reason = 'insufficientData' "
        'WHERE value_real IS NULL',
      );
      await m.create(computedValuesOriginalImmutable);
      await m.create(computedValuesReasonInsert);
      await m.create(computedValuesReasonUpdate);
      // D2a: Basis-Schnappschuss (alte Zeilen: unbekannt = NULL) und UTC-Versatz
      // des Laufendes (alte Läufe: unbekannt = NULL).
      await m.addColumn(computedValues, computedValues.hrMaxBpm);
      await m.addColumn(computedValues, computedValues.hrRestBpm);
      await m.addColumn(computedValues, computedValues.hrMaxIsEstimated);
      await m.create(computedValuesBasisInsert);
      await m.create(computedValuesBasisUpdate);
      await m.addColumn(runs, runs.endedUtcOffsetS);
      await m.create(runsOffsetInsert);
      await m.create(runsOffsetUpdate);
    },
    // 3 -> 4 (WP10): Bestpace, Rundenzahl und Zeit mit Puls in der Kurzfassung.
    // Alte Zeilen bekommen NULL (nicht bekannt, nie 0); sie tragen noch die
    // alte methodVersion und werden beim Lesen neu gerechnet.
    3: (Migrator m) async {
      await m.addColumn(
        preprocessingResults,
        preprocessingResults.bestPaceSPerKm,
      );
      await m.addColumn(preprocessingResults, preprocessingResults.lapCount);
      await m.addColumn(
        preprocessingResults,
        preprocessingResults.heartRateTimeS,
      );
    },
    // 4 -> 5 (WP18): zwei neue Tabellen, kein Eingriff in bestehende Daten.
    4: (Migrator m) async {
      await m.create(runFeedback);
      await m.create(manualTrainings);
      await m.create(manualTrainingsDay);
    },
    // 5 -> 6 (WP20): zwei neue Tabellen, bestehende Zeilen bleiben unberührt.
    5: (Migrator m) async {
      await m.create(referencePerformances);
      await m.create(referencePerformancesRun);
      await m.create(rejectedSuggestions);
    },
    // 6 -> 7 (WP21): Trainingsziel, Plan-Fassungen und -Einheiten;
    // bestehende Zeilen bleiben unberührt.
    6: (Migrator m) async {
      await m.create(goals);
      await m.create(plans);
      await m.create(plansGoal);
      await m.create(planUnits);
      await m.create(planUnitsDay);
      await m.create(planUnitsPlan);
      await m.create(planUnitsRun);
    },
    // 7 -> 8 (WP22): Spalte `fixed`; bestehende Einheiten bekommen 'none'
    // (Standardwert der Spalte), Termine (`pinned`) bleiben.
    // Kommt die Datei von Version 6 oder älter, hat Schritt 6 `plan_units`
    // schon mit der aktuellen Definition (samt `fixed`) angelegt: `m.create`
    // nutzt immer den Stand der App. Dann fehlt nichts mehr.
    7: (Migrator m) async {
      final columns = await m.database
          .customSelect("SELECT name FROM pragma_table_info('plan_units')")
          .get();
      if (columns.any((r) => r.data['name'] == 'fixed')) return;
      await m.addColumn(planUnits, planUnits.fixed);
    },
    // 8 -> 9 (WP26): neue Tabelle samt Index und Triggern; bestehende Läufe
    // haben keine RR-Pakete (leer, nie erfunden).
    8: (Migrator m) async {
      await m.create(rawRrPackets);
      await m.create(rawRrPacketsRunTime);
      await m.create(rawRrPacketsNoUpdate);
      await m.create(rawRrPacketsNoDirectDelete);
    },
    // 9 -> 10 (WP25): Spalte `mode` (bestehende Läufe sind GPS-Läufe, Vorgabe
    // der Spalte) und die Tabelle der Laufbandeinstellungen samt Index und
    // Triggern (leer, nie erfunden).
    9: (Migrator m) async {
      await m.addColumn(runs, runs.mode);
      await m.create(treadmillSettings);
      await m.create(treadmillSettingsRunTime);
      await m.create(treadmillSettingsNoUpdate);
      await m.create(treadmillSettingsNoDirectDelete);
    },
    // 10 -> 11 (WP23): neue Tabelle `active_warning`, leer (nie ein Warnsignal
    // erfunden).
    10: (Migrator m) async {
      await m.create(activeWarning);
    },
    // 11 -> 12 (WP32): Health-Connect-Tabellen (leer) und die nullbare
    // Spalte `hc_id` samt eindeutigem Index an den nachgetragenen Trainings
    // (bestehende Zeilen bekommen NULL, nie einen erfundenen Wert).
    11: (Migrator m) async {
      await m.create(healthSleepSessions);
      await m.create(healthSleepStages);
      await m.create(healthSleepStagesSession);
      await m.create(healthValues);
      await m.create(healthValuesKindTime);
      await m.create(healthExercises);
      await m.create(healthExercisesStart);
      await m.create(healthExerciseHeartRates);
      await m.create(healthExerciseHeartRatesExercise);
      // Kommt die Datei von Version 4 oder älter, hat Schritt 4 `manual_trainings`
      // schon mit der aktuellen Definition (samt `hc_id`) angelegt (`m.create`
      // nutzt immer den Stand der App); der Index fehlt dann trotzdem.
      final columns = await m.database
          .customSelect(
            "SELECT name FROM pragma_table_info('manual_trainings')",
          )
          .get();
      if (!columns.any((r) => r.data['name'] == 'hc_id')) {
        await m.addColumn(manualTrainings, manualTrainings.hcId);
      }
      await m.create(manualTrainingsHcId);
    },
    // 12 -> 13 (WP33): Morgenmessungen samt Gurt-RR, leer (nie eine Messung
    // erfunden).
    12: (Migrator m) async {
      await m.create(morningMeasurements);
      await m.create(morningMeasurementsTime);
      await m.create(morningRrPackets);
      await m.create(morningRrPacketsMeasurement);
    },
    // 13 -> 14 (WP37): Morgenmessung um Fenster, Ruhe-Übersprung und Grund
    // erweitert, Stufe 'unusable' und Ruhepuls NULL erlaubt (Tabelle wird
    // umgebaut, SQLite kann CHECKs nicht ändern); Rohsignal neu; letzte
    // Nutzung je bekanntem Gerät. Bestehende Messungen bleiben mit Id.
    13: (Migrator m) async {
      await m.addColumn(knownDevices, knownDevices.lastUsedAtUs);
      // Die Gurt-RR hängt per ON DELETE CASCADE an der Messung: Mit
      // foreign_keys=ON löschte das Ersetzen der Elterntabelle sie mit.
      // Daher zuerst sichern und die Kindtabelle entfernen.
      final rrSeq = await _sequenceOf('morning_rr_packets');
      await customStatement(
        'CREATE TABLE morning_rr_packets_save AS '
        'SELECT id, measurement_id, time_us, source, rr FROM morning_rr_packets',
      );
      await m.drop(morningRrPacketsMeasurement);
      await m.drop(morningRrPackets);
      await m.drop(morningMeasurementsTime);
      await customStatement(
        'ALTER TABLE morning_measurements RENAME TO morning_measurements_old',
      );
      await m.create(morningMeasurements);
      await m.create(morningMeasurementsTime);
      await customStatement(
        'INSERT INTO morning_measurements (id, measured_at_us, utc_offset_s, '
        'posture, device_manufacturer, device_model, method, method_version, '
        'quality, resting_hr_bpm, rmssd_ms, timing_noise_ms, sleep_band, '
        'before_validation, outside_window, camera_ibi) '
        'SELECT id, measured_at_us, utc_offset_s, posture, '
        'device_manufacturer, device_model, method, method_version, quality, '
        'resting_hr_bpm, rmssd_ms, timing_noise_ms, sleep_band, '
        'before_validation, outside_window, camera_ibi '
        'FROM morning_measurements_old ORDER BY id',
      );
      // AUTOINCREMENT-Zähler behalten (Ids einer gelöschten Messung nicht
      // wiederverwenden): Zeile der alten Tabelle (nach dem Umbenennen unter
      // dem alten Namen) ersetzt die neue.
      await customStatement(
        "DELETE FROM sqlite_sequence WHERE name = 'morning_measurements'",
      );
      await customStatement(
        "UPDATE sqlite_sequence SET name = 'morning_measurements' "
        "WHERE name = 'morning_measurements_old'",
      );
      await customStatement('DROP TABLE morning_measurements_old');
      await m.create(morningRrPackets);
      await m.create(morningRrPacketsMeasurement);
      await customStatement(
        'INSERT INTO morning_rr_packets (id, measurement_id, time_us, source, '
        'rr) SELECT id, measurement_id, time_us, source, rr '
        'FROM morning_rr_packets_save ORDER BY id',
      );
      await customStatement('DROP TABLE morning_rr_packets_save');
      if (rrSeq != null) {
        await customStatement(
          "DELETE FROM sqlite_sequence WHERE name = 'morning_rr_packets'",
        );
        await customStatement(
          "INSERT INTO sqlite_sequence (name, seq) "
          "VALUES ('morning_rr_packets', $rrSeq)",
        );
      }
      await m.create(morningRawSignals);
    },
    // 14 -> 15: verwendete Kamera im Rohsignal (FR-0220); bestehende Zeilen
    // bekommen NULL (nicht bekannt), das Rohsignal selbst bleibt unverändert.
    14: (Migrator m) async {
      // Kommt die Datei von Version 13 oder älter, hat Schritt 13 die Tabelle
      // schon mit der aktuellen Definition (samt der neuen Spalten) angelegt.
      final columns = await m.database
          .customSelect(
            "SELECT name FROM pragma_table_info('morning_raw_signals')",
          )
          .get();
      if (columns.any((r) => r.data['name'] == 'camera_id')) return;
      await m.addColumn(morningRawSignals, morningRawSignals.cameraId);
      await m.addColumn(morningRawSignals, morningRawSignals.physicalCameraId);
      await m.addColumn(morningRawSignals, morningRawSignals.focalLengthMm);
    },
    // 15 -> 16: gewählte Morgenmessung (PAR-160K); bestehende Zeilen bekommen
    // 0 (nicht gewählt), es zählt dieselbe Messung wie vorher.
    15: (Migrator m) async {
      // Kommt die Datei von Version 12 oder älter, hat Schritt 12 die Tabelle
      // schon mit der aktuellen Definition (samt `chosen`) angelegt.
      final columns = await m.database
          .customSelect(
            "SELECT name FROM pragma_table_info('morning_measurements')",
          )
          .get();
      if (columns.any((r) => r.data['name'] == 'chosen')) return;
      await m.addColumn(morningMeasurements, morningMeasurements.chosen);
    },
    // 16 -> 17: Diagnose der Bildverarbeitung (FR-0217); bestehende Rohsignale
    // bekommen isp_frames NULL (nicht aufgezeichnet) und alle Schalter 0.
    16: (Migrator m) async {
      // Kommt die Datei von Version 13 oder älter, hat Schritt 13 die Tabelle
      // schon mit der aktuellen Definition (samt der neuen Spalten) angelegt.
      final columns = await m.database
          .customSelect(
            "SELECT name FROM pragma_table_info('morning_raw_signals')",
          )
          .get();
      if (columns.any((r) => r.data['name'] == 'isp_frames')) return;
      final t = morningRawSignals;
      await m.addColumn(t, t.ispFrames);
      await m.addColumn(t, t.diagNoiseReductionOff);
      await m.addColumn(t, t.diagEdgeOff);
      await m.addColumn(t, t.diagAwbFixed);
      await m.addColumn(t, t.diagTonemapLinear);
      await m.addColumn(t, t.diagShadingOff);
      await m.addColumn(t, t.diagAwbVariant);
    },
    // 17 -> 18: andere Sportart (FR-0221). `runs.mode` erlaubt 'sport', neue
    // Spalte `runs.sport` (NULL für alle bestehenden Läufe). SQLite kann den
    // CHECK nicht ändern: Die Tabelle wird umgebaut, Ids, Werte und der
    // AUTOINCREMENT-Zähler bleiben. Die Fremdschlüssel sind dabei aus
    // ([_withoutForeignKeys]); ohne das löschte das Entfernen der alten Tabelle
    // alle Kindzeilen (ON DELETE CASCADE) mit.
    17: (Migrator m) async {
      await m.drop(runsOffsetInsert);
      await m.drop(runsOffsetUpdate);
      // Altes Verhalten von RENAME: Verweise in Kindtabellen und Triggern
      // anderer Tabellen bleiben auf `runs` und zeigen danach auf die neue
      // Tabelle.
      await customStatement('PRAGMA legacy_alter_table = ON');
      await customStatement('ALTER TABLE runs RENAME TO runs_old');
      await customStatement('PRAGMA legacy_alter_table = OFF');
      await m.create(runs);
      await customStatement(
        'INSERT INTO runs (id, state, started_at_us, ended_at_us, '
        'ended_utc_offset_s, mode, sport) '
        'SELECT id, state, started_at_us, ended_at_us, ended_utc_offset_s, '
        'mode, NULL FROM runs_old ORDER BY id',
      );
      await customStatement("DELETE FROM sqlite_sequence WHERE name = 'runs'");
      await customStatement(
        "UPDATE sqlite_sequence SET name = 'runs' WHERE name = 'runs_old'",
      );
      await customStatement('DROP TABLE runs_old');
      await m.create(runsOffsetInsert);
      await m.create(runsOffsetUpdate);
    },
    // 18 -> 19 (ADR-0004): Kettenversion der Vorverarbeitung am Wert. Alle
    // bestehenden Laufwerte (original und current) sind mit der Kette von
    // damals gerechnet und bekommen sie, damit nach dem Update kein falsches
    // Angebot entsteht; Tageswerte bleiben NULL. Das Original ist per Trigger
    // unveränderlich: nur hierfür ausnehmen (wie Schritt 2 -> 3).
    18: (Migrator m) async {
      await m.addColumn(computedValues, computedValues.preprocessingVersion);
      await m.drop(computedValuesOriginalImmutable);
      await customStatement(
        'UPDATE computed_values SET preprocessing_version = ? '
        'WHERE run_id IS NOT NULL',
        [legacyPreprocessingChainVersion],
      );
      await m.create(computedValuesOriginalImmutable);
    },
    // 19 -> 20: Kraftarten im Nachtrag (DEC-0077) und Stufe beim Beintraining
    // (`manual_trainings.leg_level`, PAR-238). SQLite kann den CHECK von
    // `kind` nicht ändern: Die Tabelle wird umgebaut. Bestehende Zeilen
    // behalten Id und Werte, `leg_level` ist NULL; der AUTOINCREMENT-Zähler
    // bleibt. Keine Kindtabellen, daher ohne Abschalten der Fremdschlüssel.
    19: (Migrator m) async {
      // Kommt die Datei von Version 4 oder älter, hat Schritt 4 die Tabelle
      // schon mit der aktuellen Definition (samt `leg_level`) angelegt.
      final columns = await m.database
          .customSelect(
            "SELECT name FROM pragma_table_info('manual_trainings')",
          )
          .get();
      if (columns.any((r) => r.data['name'] == 'leg_level')) return;
      await customStatement(
        'ALTER TABLE manual_trainings RENAME TO manual_trainings_old',
      );
      // Die Indizes wandern beim Umbenennen mit; ihre Namen werden frei,
      // bevor die neuen entstehen.
      await m.drop(manualTrainingsDay);
      await m.drop(manualTrainingsHcId);
      await m.create(manualTrainings);
      await customStatement(
        'INSERT INTO manual_trainings (id, day, kind, duration_s, rpe, hc_id, '
        'leg_level) SELECT id, day, kind, duration_s, rpe, hc_id, NULL '
        'FROM manual_trainings_old ORDER BY id',
      );
      await customStatement(
        "DELETE FROM sqlite_sequence WHERE name = 'manual_trainings'",
      );
      await customStatement(
        "UPDATE sqlite_sequence SET name = 'manual_trainings' "
        "WHERE name = 'manual_trainings_old'",
      );
      await customStatement('DROP TABLE manual_trainings_old');
      await m.create(manualTrainingsDay);
      await m.create(manualTrainingsHcId);
    },
    // 20 -> 21: Morgenfrage „Beine“ (FR-0225), neue Tabelle, leer.
    20: (Migrator m) async {
      await m.create(morningLegs);
    },
    // 21 -> 22 (FR-0023, FR-0199): Kraftangaben und Stand der automatischen
    // Übernahme an importierten Einheiten, Merker am Nachtrag, geplante
    // Einheiten (leer). Bestehende Zeilen behalten Id und Werte, die neuen
    // Spalten sind NULL bzw. 0. Die Prüfungen über mehrere Spalten sind
    // Spaltenprüfungen: Anhängen genügt, kein Umbau (die Pulswerte hängen
    // per Fremdschlüssel an `health_exercises`).
    21: (Migrator m) async {
      Future<bool> has(String table, String column) async =>
          (await m.database
                  .customSelect("SELECT name FROM pragma_table_info('$table')")
                  .get())
              .any((r) => r.data['name'] == column);
      // Kommt die Datei von Version 11 oder älter, hat Schritt 11 die Tabelle
      // schon mit der aktuellen Definition angelegt; ebenso Schritt 4 bzw. 19
      // `manual_trainings` (`m.create` nutzt immer den Stand der App).
      if (!await has('health_exercises', 'rpe')) {
        final t = healthExercises;
        await m.addColumn(t, t.rpe);
        await m.addColumn(t, t.strengthArea);
        await m.addColumn(t, t.legLevel);
        await m.addColumn(t, t.autoState);
        await m.addColumn(t, t.autoDay);
      }
      if (!await has('manual_trainings', 'hc_auto')) {
        await m.addColumn(manualTrainings, manualTrainings.hcAuto);
      }
      final planned = await m.database
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name = 'health_planned_exercises'",
          )
          .get();
      if (planned.isNotEmpty) return;
      await m.create(healthPlannedExercises);
      await m.create(healthPlannedExercisesDay);
    },
  };

  /// Schritte, die eine Tabelle mit Kindzeilen umbauen und deshalb ohne
  /// Fremdschlüssel laufen müssen (`PRAGMA foreign_keys` wirkt nur außerhalb
  /// einer Transaktion).
  static const _rebuildsWithChildren = {17};

  static bool _rebuilds(int from, int to) =>
      _rebuildsWithChildren.any((v) => v >= from && v < to);

  /// Führt [body] mit ausgeschalteten Fremdschlüsseln aus, wenn ein Schritt
  /// zwischen [from] und [to] eine Elterntabelle umbaut. Vor dem Ende der
  /// Transaktion prüft `foreign_key_check` alle Verweise (Fehler bricht ab),
  /// danach sind die Fremdschlüssel in jedem Fall wieder an.
  Future<void> _withoutForeignKeys(
    int from,
    int to,
    Future<void> Function() body,
  ) async {
    if (!_rebuilds(from, to)) return body();
    await customStatement('PRAGMA foreign_keys = OFF');
    try {
      await body();
    } finally {
      await customStatement('PRAGMA foreign_keys = ON');
    }
  }

  Future<int?> _sequenceOf(String table) async {
    final rows = await customSelect(
      'SELECT seq FROM sqlite_sequence WHERE name = ?',
      variables: [Variable<String>(table)],
    ).get();
    return rows.isEmpty ? null : rows.first.read<int>('seq');
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      // onUpgrade gilt auch für Herabstufen (from > to): Eine neuere Datei
      // darf eine ältere App nicht öffnen. Fehlt ein Schritt, öffnet die
      // Datenbank ebenfalls nicht (fail-closed).
      if (to < from) {
        throw const ConnectionSetupFailure(StorageFailure.newerVersion);
      }
      try {
        // Alle Schritte in einer Transaktion: Scheitert einer, bleibt nichts
        // von den früheren zurück, und "Erneut versuchen" startet sauber.
        await _withoutForeignKeys(
          from,
          to,
          () => transaction(() async {
            for (var v = from; v < to; v++) {
              final step = migrationSteps[v];
              if (step == null) {
                throw const ConnectionSetupFailure(
                  StorageFailure.migrationFailed,
                );
              }
              await step(m);
            }
            // Ohne Fremdschlüssel umgebaut: Jeder Verweis muss noch stimmen.
            if (_rebuilds(from, to) &&
                (await customSelect(
                  'PRAGMA foreign_key_check',
                ).get()).isNotEmpty) {
              throw const ConnectionSetupFailure(
                StorageFailure.migrationFailed,
              );
            }
            // Die Version gehört in dieselbe Transaktion: drift schreibt sie
            // erst nach beforeOpen (drift 2.35.3 engines.dart), also nach dem
            // Commit. Ein Abbruch dazwischen würde die Schritte wiederholen
            // (etwa doppelte Spalte) und die Datei dauerhaft "migrationFailed"
            // machen. `to` ist eine Ganzzahl der App, kein Nutzerwert.
            await customStatement('PRAGMA user_version = $to');
          }),
        );
      } catch (_) {
        // Jeder Fehler eines Schritts ist ein Migrationsfehler, ohne Ursache:
        // Sie könnte Statement und Parameter tragen. Die Ausnahme verlässt den
        // Hintergrund-Isolate nur als Text; die Kennung bleibt erkennbar.
        throw const ConnectionSetupFailure(StorageFailure.migrationFailed);
      }
    },
  );
}
