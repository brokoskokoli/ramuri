/// Abschnitte und Spalten des Archivs (`docs/contracts/archive.md` 4.3,
/// Schema 21, Formatversion 2). Ein Test gleicht sie mit der Tabelle im Vertrag ab, ein
/// Adapter-Test mit der Datenbank.
library;

import '../preprocessing/preprocessing_chain.dart'
    show legacyPreprocessingChainVersion;

/// Typ einer Spalte: I = INTEGER, R = REAL, T = TEXT, B = BOOLEAN (0/1),
/// X = BLOB (im Speicher `Uint8List`, in der Datei Hex-Text).
enum ArchiveType { integer, real, text, boolean, blob }

class ArchiveColumn {
  const ArchiveColumn(
    this.name,
    this.type, {
    this.nullable = false,
    this.sinceSchema,
    this.olderValue,
  });

  final String name;
  final ArchiveType type;
  final bool nullable;

  /// Erstes Schema, in dem die Spalte im Archiv steht, wenn sie nach dem
  /// Abschnitt dazukam (`plan_units.fixed` ab 8); sonst `null`.
  final int? sinceSchema;

  /// Wert der Spalte für Zeilen aus einem Archiv vor [sinceSchema]. Ist es
  /// eine [ArchiveRowValue], hängt der Wert von der übrigen Zeile ab
  /// (`computed_values.preprocessing_version`: nur an Laufwerten).
  final Object? olderValue;

  /// Wert für eine Zeile aus einem Archiv vor [sinceSchema]; [row] trägt die
  /// gelesenen Spalten dieser Zeile.
  Object? olderValueFor(Map<String, Object?> row) {
    final v = olderValue;
    return v is ArchiveRowValue ? v(row) : v;
  }
}

/// Wert einer später hinzugekommenen Spalte, abhängig von den übrigen
/// Spalten der Zeile eines älteren Archivs.
typedef ArchiveRowValue = Object? Function(Map<String, Object?> row);

/// Kettenversion der Vorverarbeitung für Werte aus einem Archiv vor Schema
/// 19: an Laufwerten die Kette von damals, an Tageswerten `null` (wie die
/// Migration 18 -> 19).
Object? _legacyChainOf(Map<String, Object?> row) =>
    row['run_id'] == null ? null : legacyPreprocessingChainVersion;

/// Ein Abschnitt des Archivs. [key] ist die Spalte der Reihenfolge und des
/// seitenweisen Lesens (Primärschlüssel); [keyIsText] bei `settings` und `morning_legs`.
/// Reservierte Abschnitte (Warnmeldung) haben keine Spalten. Ein
/// Abschnitt mit [columnsSinceSchema] (Ziele und Pläne, seit Schema 7) ist in älteren
/// Schemas reserviert: [forSchema] gibt dann die Form ohne Spalten.
class ArchiveSectionSpec {
  const ArchiveSectionSpec._(
    this.name,
    this.columns,
    this.key,
    this.sinceSchema,
    this.columnsSinceSchema,
  );

  factory ArchiveSectionSpec(
    String name,
    String columns, {
    String? key,
    int sinceSchema = 4,
    int? columnsSinceSchema,
    Map<String, (int, Object?)> addedColumns = const {},
  }) {
    final cols = <ArchiveColumn>[];
    if (columns.isNotEmpty) {
      for (final part in columns.split(', ')) {
        final bits = part.split(' ');
        final nullable = bits[1].endsWith('?');
        final t = switch (bits[1].replaceAll('?', '')) {
          'I' => ArchiveType.integer,
          'R' => ArchiveType.real,
          'T' => ArchiveType.text,
          'B' => ArchiveType.boolean,
          'X' => ArchiveType.blob,
          _ => throw ArgumentError.value(part),
        };
        final added = addedColumns[bits[0]];
        cols.add(
          ArchiveColumn(
            bits[0],
            t,
            nullable: nullable,
            sinceSchema: added?.$1,
            olderValue: added?.$2,
          ),
        );
      }
    }
    return ArchiveSectionSpec._(
      name,
      List.unmodifiable(cols),
      cols.isEmpty ? null : key ?? 'id',
      sinceSchema,
      columnsSinceSchema,
    );
  }

  final String name;
  final List<ArchiveColumn> columns;
  final String? key;

  /// Erstes Datenbankschema, in dem der Abschnitt steht (4 bis 12).
  final int sinceSchema;

  /// Erstes Schema, in dem der Abschnitt Zeilen trägt, wenn er schon früher
  /// als leerer Platzhalter im Archiv stand (`goals`, `plans` ab 7, `active_warning` ab 11); sonst `null`.
  final int? columnsSinceSchema;

  /// Der Abschnitt, wie ihn ein Archiv mit [schema] führt: vor
  /// [columnsSinceSchema] reserviert (keine Spalten, immer leer); Spalten mit
  /// späterem [ArchiveColumn.sinceSchema] fehlen (der Leser setzt dafür
  /// [ArchiveColumn.olderValue]).
  ArchiveSectionSpec forSchema(int schema) {
    final c = columnsSinceSchema;
    if (c != null && schema < c) {
      return ArchiveSectionSpec._(name, const [], null, sinceSchema, c);
    }
    if (!columns.any((col) => (col.sinceSchema ?? 0) > schema)) return this;
    return ArchiveSectionSpec._(
      name,
      List.unmodifiable([
        for (final col in columns)
          if ((col.sinceSchema ?? 0) <= schema) col,
      ]),
      key,
      sinceSchema,
      columnsSinceSchema,
    );
  }

  /// Schlüsselspalte ist Text (`settings`, `morning_legs`).
  bool get keyIsText =>
      key != null &&
      columns.firstWhere((c) => c.name == key).type == ArchiveType.text;

  /// Abschnitt ohne Tabelle (immer leer).
  bool get isReserved => columns.isEmpty;
}

/// Die 36 Abschnitte des Schemas 22 (35 bis Schema 21, 34 bis Schema 20, 26 bis Schema 11, 31 bis 12, 33 bis 13) in der Reihenfolge des Vertrags;
/// ältere Schemas haben weniger ([archiveSectionsFor]): Schema 4 die 19 mit
/// `sinceSchema == 4`, Schema 5 dazu die zwei von WP18.
final List<ArchiveSectionSpec> archiveSections = List.unmodifiable([
  ArchiveSectionSpec(
    'runs',
    'id I, state T, started_at_us I, ended_at_us I?, ended_utc_offset_s I?, '
        'mode T, sport T?',
    // WP25, Schema 10: Laufart; Archive bis Schema 9 lesen sich mit 'gps'.
    // Schema 18: Sportart einer anderen Sportart (FR-0221), nur bei
    // mode = 'sport'; ältere Archive: null.
    addedColumns: {'mode': (10, 'gps'), 'sport': (18, null)},
  ),
  ArchiveSectionSpec(
    'laps',
    'id I, run_id I, lap_index I, marked_at_us I, lap_time_s R',
  ),
  ArchiveSectionSpec(
    'run_gaps',
    'id I, run_id I, kind T, start_us I, end_us I?',
  ),
  ArchiveSectionSpec(
    'raw_positions',
    'id I, run_id I, time_us I, source T, state T, latitude_deg R?, '
        'longitude_deg R?, accuracy_m R?, speed_mps R?, speed_accuracy_mps R?, '
        'vertical_accuracy_m R?',
  ),
  ArchiveSectionSpec(
    'raw_heart_rates',
    'id I, run_id I, time_us I, source T, state T, bpm I?, contact T',
  ),
  ArchiveSectionSpec(
    'raw_altitudes',
    'id I, run_id I, time_us I, source T, state T, altitude_m R?, '
        'vertical_accuracy_m R?',
  ),
  ArchiveSectionSpec(
    'raw_steps',
    'id I, run_id I, time_us I, source T, state T, step_count I?',
  ),
  ArchiveSectionSpec(
    'preprocessing_results',
    'id I, run_id I, method T, method_version I, parameter_version I, '
        'computed_at_us I, total_time_s R?, moving_time_s R?, distance_m R?, '
        'bridged_distance_m R?, average_bpm R?, max_bpm I?, median_bpm R?, '
        'best_pace_s_per_km R?, lap_count I?, heart_rate_time_s R?',
  ),
  ArchiveSectionSpec(
    'preprocessed_samples',
    'id I, run_id I, channel T, raw_id I, time_us I, state T, discard_reason T?',
  ),
  ArchiveSectionSpec(
    'preprocessed_spans',
    'id I, run_id I, kind T, start_us I, end_us I?',
  ),
  ArchiveSectionSpec(
    'rated_sections',
    'id I, run_id I, start_us I, end_us I, method T, method_version I, '
        'parameter_version I, assessed_at_us I, heart_rate_present I, '
        'heart_rate_estimated I, heart_rate_unavailable I, '
        'heart_rate_discarded I, position_present I, position_estimated I, '
        'position_unavailable I, position_discarded I, '
        'missing_heart_rate_share R, longest_heart_rate_gap_s R, '
        'meets_heart_rate_gap_rule B, settling_overlap_s R, settling_share R, '
        'gps_gaps T',
  ),
  ArchiveSectionSpec(
    'computed_values',
    'id I, run_id I?, day T?, value_key T, role T, value_real R?, unit T, '
        'computed_at_us I, data_from_us I?, data_to_us I?, measurement_count I, '
        'sources T, method T, method_version I, parameter_version I, quality T, '
        'unavailable_reason T?, hr_max_bpm I?, hr_rest_bpm I?, '
        'hr_max_is_estimated B?, preprocessing_version T?',
    // Schema 19 (ADR-0004): Kettenversion der Vorverarbeitung; ältere
    // Archive: an Laufwerten die Kette von damals, an Tageswerten null.
    addedColumns: {'preprocessing_version': (19, _legacyChainOf)},
  ),
  ArchiveSectionSpec(
    'value_sections',
    'id I, computed_value_id I, position I, start_us I, end_us I, '
        'gps_median_accuracy_m R?, weight R, late_factor R, status T, '
        'discard T?, reasons T, oxygen_demand R?, estimate R?',
  ),
  ArchiveSectionSpec(
    'profile',
    'id I, birth_year I?, body_weight_kg R?, body_height_m R?, '
        'resting_heart_rate_bpm I?, max_heart_rate_bpm I?, '
        'weekly_run_minutes I?, training_days_mask I?, usual_training_minutes I?',
  ),
  ArchiveSectionSpec('settings', 'key T, value T, updated_at_us I', key: 'key'),
  ArchiveSectionSpec(
    'known_devices',
    'id I, device_id T, display_name T?, is_preferred B, added_at_us I, '
        'last_used_at_us I?',
    // WP37, Schema 14: letzte Nutzung (Autoverbindung); ältere Archive: null.
    addedColumns: {'last_used_at_us': (14, null)},
  ),
  // WP18, seit Schema 5 (Formatversion 2).
  ArchiveSectionSpec(
    'run_feedback',
    'run_id I, rpe I?, wellbeing I?, complaints T?, warning_answer T?, '
        'note T?, srpe_points R?, srpe_duration_s R?, srpe_method T?, '
        'srpe_method_version I?',
    key: 'run_id',
    sinceSchema: 5,
  ),
  ArchiveSectionSpec(
    'manual_trainings',
    'id I, day T, kind T, duration_s I, rpe I, hc_id T?, leg_level T?, '
        'hc_auto I',
    sinceSchema: 5,
    // Schema 20: Stufe beim Beintraining (PAR-238), nur bei 'strength_legs';
    // ältere Archive: null. Schema 22: Merker „automatisch übernommen“
    // (FR-0199), 0 oder 1, 1 nur mit `hc_id`; ältere Archive: 0.
    addedColumns: {
      'hc_id': (12, null),
      'leg_level': (20, null),
      'hc_auto': (22, 0),
    },
  ),
  // WP21, Nummer 19: bis Schema 6 reservierter Platzhalter (0 Zeilen), ab
  // Schema 7 das Ziel.
  ArchiveSectionSpec(
    'goals',
    'id I, type T, distance T?, target_s R?, target_date T?, run_days I, '
        'max_session_s R, weekly_cap_s R, current_weekly_s R?, can_run_30 T, '
        'hard_session B, created_at_us I',
    columnsSinceSchema: 7,
  ),
  // WP21, Nummer 20: ebenso bis Schema 6 reserviert, ab Schema 7 die
  // Plan-Fassungen (`inputs`, `summary` sind JSON-Text).
  ArchiveSectionSpec(
    'plans',
    'id I, goal_id I, created_at_us I, valid_from T, trigger T, reason T, '
        'method T, method_version I, parameter_version I, inputs T, summary T',
    columnsSinceSchema: 7,
  ),
  // WP23, Nummer 21: bis Schema 10 reservierter Platzhalter (0 Zeilen), ab
  // Schema 11 das Warnsignal (höchstens eine Zeile, `id` = 1).
  ArchiveSectionSpec(
    'active_warning',
    'id I, reported_on T, source T, run_id I?',
    columnsSinceSchema: 11,
  ),
  // WP20, seit Schema 6 (Nummern 22 und 23; 19 bis 21 sind reserviert).
  // Archive mit Schema 4 oder 5 haben diese Abschnitte nicht.
  ArchiveSectionSpec(
    'reference_performances',
    'id I, kind T, distance_m R, time_s R, performed_on T, created_at_us I, '
        'run_id I?',
    sinceSchema: 6,
  ),
  ArchiveSectionSpec('rejected_suggestions', 'id I, run_id I', sinceSchema: 6),
  // WP21, Nummer 24, ab Schema 7: Einheiten der Plan-Fassungen
  // (`structure` ist JSON-Text, `run_id` ordnet einen Lauf zu). WP22,
  // Schema 8: Spalte `fixed`; Archive mit Schema 7 lesen sich mit 'none'.
  ArchiveSectionSpec(
    'plan_units',
    'id I, plan_id I, day T, week I, phase T, kind T, minutes I, '
        'structure T, run_id I?, pinned B, fixed T',
    sinceSchema: 7,
    addedColumns: {'fixed': (8, 'none')},
  ),
  // WP26, Nummer 25, ab Schema 9: RR-Pakete (`rr` ist BLOB, uint16 LE).
  ArchiveSectionSpec(
    'raw_rr_packets',
    'id I, run_id I, time_us I, source T, rr X',
    sinceSchema: 9,
  ),
  // WP25, Nummer 26, ab Schema 10: Einstellungen des Laufbands (nur anhängen).
  ArchiveSectionSpec(
    'treadmill_settings',
    'id I, run_id I, offset_us I, speed_mps R, incline_percent R?',
    sinceSchema: 10,
  ),
  // WP32, Nummern 27 bis 31, ab Schema 12: importierte Daten aus Health
  // Connect (nur anhängen). Eltern vor Kindern.
  ArchiveSectionSpec(
    'health_sleep_sessions',
    'id I, hc_id T, origin T, start_us I, end_us I, offset_s I?',
    sinceSchema: 12,
  ),
  ArchiveSectionSpec(
    'health_sleep_stages',
    'id I, session_id I, start_us I, end_us I, stage I',
    sinceSchema: 12,
  ),
  ArchiveSectionSpec(
    'health_values',
    'id I, hc_id T, origin T, kind T, time_us I, offset_s I?, value R, unit T',
    sinceSchema: 12,
  ),
  ArchiveSectionSpec(
    'health_exercises',
    'id I, hc_id T, origin T, exercise_type I, start_us I, end_us I, '
        'offset_s I?, rpe R?, strength_area T?, leg_level T?, auto_state T?, '
        'auto_day T?',
    sinceSchema: 12,
    // Schema 22 (FR-0023, FR-0199): RPE der Einheit, Bereich und Stufe,
    // Stand und Ortstag der automatischen Übernahme; ältere Archive: null.
    addedColumns: {
      'rpe': (22, null),
      'strength_area': (22, null),
      'leg_level': (22, null),
      'auto_state': (22, null),
      'auto_day': (22, null),
    },
  ),
  ArchiveSectionSpec(
    'health_exercise_heart_rates',
    'id I, exercise_id I, time_us I, bpm I',
    sinceSchema: 12,
  ),
  // WP33, Nummern 32 und 33, ab Schema 13: Kamera-Morgenmessungen (`camera_ibi`
  // ist BLOB, float32 LE in ms; `before_validation`, `outside_window` sind 0/1,
  // `outside_window` ist ein früheres Merkmal ohne Wirkung) und Gurt-RR je Morgenmessung (`rr` wie in `raw_rr_packets`).
  ArchiveSectionSpec(
    'morning_measurements',
    'id I, measured_at_us I, utc_offset_s I, posture T, device_manufacturer T, '
        'device_model T, method T, method_version I, quality T, '
        'resting_hr_bpm R?, rmssd_ms R?, timing_noise_ms R?, sleep_band T?, '
        'before_validation B, outside_window B, camera_ibi X, '
        'window_start_s R?, window_end_s R?, rest_skipped_after_s R?, '
        'unusable_reason T?, chosen B',
    sinceSchema: 13,
    // WP37, Schema 14: `resting_hr_bpm` ist bei Stufe `unusable` (K68) leer;
    // Fenster, Ruhe-Übersprung und Grund fehlen in älteren Archiven (null).
    addedColumns: {
      'window_start_s': (14, null),
      'window_end_s': (14, null),
      'rest_skipped_after_s': (14, null),
      'unusable_reason': (14, null),
      // Schema 16: vom Nutzer gewählte gültige Messung des Tages (PAR-160K);
      // ältere Archive: nicht gewählt.
      'chosen': (16, 0),
    },
  ),
  ArchiveSectionSpec(
    'morning_rr_packets',
    'id I, measurement_id I, time_us I, source T, rr X',
    sinceSchema: 13,
  ),
  // WP37, Nummer 34, ab Schema 14: Kamera-Rohsignal je Morgenmessung (nur
  // Entwicklermodus, K70). `frames` ist BLOB: je Bild 35 float64 little endian
  // (t, r, g, r16[0..15], g16[0..15]), `frame_count` Bilder; Schlüssel ist
  // `measurement_id` (höchstens eine Zeile je Messung).
  ArchiveSectionSpec(
    'morning_raw_signals',
    'measurement_id I, frame_count I, frames X, exposure_time_ns I?, iso I?, '
        'timestamp_source T?, rolling_shutter_skew_ns I?, torch_strength I?, '
        'frame_gap_count I, frame_gap_total_s R, saturated_fraction R?, '
        'camera_id T?, physical_camera_id T?, focal_length_mm R?, '
        'isp_frames X?, diag_noise_reduction_off B, diag_edge_off B, '
        'diag_awb_fixed B, diag_tonemap_linear B, diag_shading_off B, '
        'diag_awb_variant T?',
    key: 'measurement_id',
    sinceSchema: 14,
    // Schema 15: verwendete Kamera (FR-0220); ältere Archive: null.
    // Schema 17: Werte der Bildverarbeitung je Bild (`isp_frames`, je Bild 19
    // float64 little endian, null = nicht aufgezeichnet) und gesetzte
    // Diagnose-Schalter (FR-0217); ältere Archive: null bzw. 0.
    addedColumns: {
      'camera_id': (15, null),
      'physical_camera_id': (15, null),
      'focal_length_mm': (15, null),
      'isp_frames': (17, null),
      'diag_noise_reduction_off': (17, 0),
      'diag_edge_off': (17, 0),
      'diag_awb_fixed': (17, 0),
      'diag_tonemap_linear': (17, 0),
      'diag_shading_off': (17, 0),
      'diag_awb_variant': (17, null),
    },
  ),
  // Nummer 35, ab Schema 21: Morgenfrage „Beine“ je Ortstag (FR-0225,
  // PAR-243); `level` 1 bis 5. Schlüssel ist der Tag (Text, aufsteigend).
  ArchiveSectionSpec(
    'morning_legs',
    'day T, level I',
    key: 'day',
    sinceSchema: 21,
  ),
  // Nummer 36, ab Schema 22: geplante Einheiten aus Health Connect (FR-0023,
  // FR-0199); `day` ist der Ortstag, `has_explicit_time` 0 bei nur einem
  // Datum, Bereich und Stufe wie bei `health_exercises`.
  ArchiveSectionSpec(
    'health_planned_exercises',
    'id I, hc_id T, origin T, day T, start_us I, end_us I, offset_s I?, '
        'has_explicit_time B, exercise_type I, strength_area T?, '
        'leg_level T?, completed_hc_id T?',
    sinceSchema: 22,
  ),
]);

/// Formatversionen, die der Leser kennt.
const List<int> archiveFormats = [1, 2];

/// Formatversion, die der Schreiber erzeugt.
const int archiveWriteFormat = 2;

/// Neuestes Datenbankschema, das Leser und Schreiber kennen.
const int archiveSchemaVersion = 22;

/// Älteste Schemaversion, die gelesen wird (Format 1 beginnt mit Schema 4).
/// Fehlende Abschnitte eines älteren Schemas gelten als leer.
const int archiveMinSchemaVersion = 4;

/// Formatversion eines Schemas: Schema 4 ist Format 1, ab Schema 5 Format 2
/// (Format 2 ist noch nicht ausgeliefert und trägt deshalb Schema 5 bis 22).
int archiveFormatFor(int schema) => schema <= 4 ? 1 : 2;

/// Die Abschnitte eines Schemas in Reihenfolge (4: 19, 5: 21, 6: 23, 7 und 8:
/// 24, 9: 25 mit `raw_rr_packets`, ab 10: 26 mit `treadmill_settings`, ab 12: 31 mit `health_*`, ab 13: 33 mit `morning_measurements` und `morning_rr_packets`, ab 14: 34 mit `morning_raw_signals` (ab 15 mit der verwendeten Kamera, ab 16 mit `morning_measurements.chosen`, ab 17 mit ISP-Werten und Diagnose-Schaltern); ab 18 trägt `runs` die Spalte `sport`, ab 19 `computed_values` die Spalte `preprocessing_version`, ab 20 `manual_trainings` die Spalte `leg_level`, ab 21: 35 mit `morning_legs`, ab 22: 36 mit `health_planned_exercises` (und den Spalten `manual_trainings.hc_auto` sowie `rpe`, `strength_area`, `leg_level`, `auto_state`, `auto_day` an `health_exercises`); ab 7 tragen die Abschnitte 19 und 20 Zeilen, ab 11 auch 21 `active_warning`, 24 `plan_units` gibt es
/// nur ab 7, seine Spalte `fixed` ab 8).
/// Ein Schema außerhalb von [archiveMinSchemaVersion] bis
/// [archiveSchemaVersion] wirft einen [RangeError], statt still eine falsche
/// Liste zu geben.
List<ArchiveSectionSpec> archiveSectionsFor(int schema) {
  RangeError.checkValueInInterval(
    schema,
    archiveMinSchemaVersion,
    archiveSchemaVersion,
    'schema',
  );
  return [
    for (final s in archiveSections)
      if (s.sinceSchema <= schema) s.forSchema(schema),
  ];
}
