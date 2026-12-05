// Gemeinsame synthetische Füllung aller Tabellen des Schemas 4 für die
// Archiv-Tests mit echter Datenbank (Export, Import).
import 'dart:io';

import 'package:adapters/adapters.dart';
import 'package:drift/native.dart';

// Zur Laufzeit gebaut, damit das Testprogramm (dill) die Marke nicht selbst enthält.
final String fixtureMarker = ['ARCHIV', 'B1', 'MARKE', '8472'].join('-');
const String fixtureConsentMarker = 'EINWILLIGUNG-B1-MARKE-1357';

AppDatabase openPlain(String path) =>
    AppDatabase(NativeDatabase(File(path), setup: ConnectionSetup.configure));

Future<void> sql(AppDatabase db, String sql, [List<Object?> a = const []]) =>
    db.customStatement(sql, a);

/// Mindestens eine Zeile in jeder Tabelle des Schemas 4 (synthetisch).
Future<void> fillAllTables(AppDatabase db) async {
  await sql(
    db,
    // mode `treadmill` (Schema 10); die Rohdaten darunter sind nur Füllwerte.
    "INSERT INTO runs VALUES (1, 'finished', 1000, 2000000000, 3600, 'treadmill', NULL)",
  );
  // Laufbandeinstellungen (WP25): Steigung angegeben, unbekannt (NULL), Stillstand.
  await sql(
    db,
    'INSERT INTO treadmill_settings (run_id, offset_us, speed_mps, incline_percent) '
    'VALUES (1, 0, 2.5, 1.5), (1, 300000000, 3.0, NULL), (1, 600000000, 0.0, 0.0)',
  );
  await sql(
    db,
    'INSERT INTO laps (run_id, lap_index, marked_at_us, lap_time_s) VALUES (1, 1, 10, 300.5)',
  );
  await sql(
    db,
    "INSERT INTO run_gaps (run_id, kind, start_us) VALUES (1, 'interruption', 5)",
  );
  await sql(
    db,
    'INSERT INTO raw_positions (run_id, time_us, source, state, latitude_deg, longitude_deg, accuracy_m, speed_mps, speed_accuracy_mps, vertical_accuracy_m) '
    "VALUES (1, 1, '$fixtureMarker', 'present', 52.5, 13.25, 4.5, 2.75, 0.5, 3.0)",
  );
  await sql(
    db,
    "INSERT INTO raw_heart_rates (run_id, time_us, source, state, bpm, contact) VALUES (1, 1, 'strap', 'present', 140, 'good')",
  );
  // RR-Pakete (WP26): Randwerte 0 und 65535, zwei Quellen (synthetisch).
  await sql(
    db,
    "INSERT INTO raw_rr_packets (run_id, time_us, source, rr) VALUES (1, 1, 'strap', x'0004ffff00000a03'), (1, 2, 'strap2', x'0004')",
  );
  // Morgenmessungen (WP33, Schema 13): eine volle mit Gurt-RR (gewählt,
  // Schema 16), eine ohne
  // RMSSD, Zeitrauschen, Schlafstufe, Abstände und Gurt (synthetisch). camera_ibi
  // = float32 LE (1100.5 ms), rr wie raw_rr_packets.
  await sql(
    db,
    'INSERT INTO morning_measurements (measured_at_us, utc_offset_s, posture, device_manufacturer, device_model, method, method_version, quality, resting_hr_bpm, rmssd_ms, timing_noise_ms, sleep_band, before_validation, outside_window, camera_ibi, window_start_s, window_end_s, rest_skipped_after_s, unusable_reason, chosen) '
    "VALUES (5000, 3600, 'lying', 'Testhersteller', 'Testmodell', 'camera-ppg', 2, 'good', 52.3, 41.5, 12.25, 'from6to7', 1, 0, x'00608944', 5.0, 65.0, 37.5, NULL, 1), "
    "(6000, -12600, 'sitting', 'Testhersteller', 'Testmodell', 'camera-ppg', 1, 'limited', 60.1, NULL, NULL, NULL, 0, 1, x'', NULL, NULL, NULL, NULL, 0), "
    "(7000, 0, 'lying', 'Testhersteller', 'Testmodell', 'camera-ppg', 2, 'unusable', NULL, NULL, NULL, NULL, 0, 0, x'', NULL, NULL, NULL, 'noFinger', 0)",
  );
  await sql(
    db,
    "INSERT INTO morning_rr_packets (measurement_id, time_us, source, rr) VALUES (1, 5001, 'strap', x'0004ffff0000'), (1, 5002, 'strap2', x'0004')",
  );
  // Kamera-Rohsignal (WP37, Schema 14): ein Bild (280 Byte) zur ersten Messung,
  // mit der verwendeten Kamera (Schema 15), ISP-Werten (152 Byte, Schema 17)
  // und den Schaltern Kanten aus und Weißabgleich fest (Sperre).
  await sql(
    db,
    'INSERT INTO morning_raw_signals (measurement_id, frame_count, frames, exposure_time_ns, iso, timestamp_source, rolling_shutter_skew_ns, torch_strength, frame_gap_count, frame_gap_total_s, saturated_fraction, camera_id, physical_camera_id, focal_length_mm, isp_frames, diag_noise_reduction_off, diag_edge_off, diag_awb_fixed, diag_tonemap_linear, diag_shading_off, diag_awb_variant) '
    "VALUES (1, 1, zeroblob(280), 16666666, 100, 'realtime', NULL, 1, 0, 0.0, NULL, '0', '2', 2.2, zeroblob(152), 0, 1, 1, 0, 0, 'lock')",
  );
  // Warnsignal (WP23): eine Zeile, kein Fremdschlüssel auf den Lauf.
  await sql(
    db,
    "INSERT INTO active_warning (id, reported_on, source, run_id) VALUES (1, '2026-11-18', 'run_feedback', 1)",
  );
  await sql(
    db,
    "INSERT INTO raw_altitudes (run_id, time_us, source, state, altitude_m, vertical_accuracy_m) VALUES (1, 1, 'gps', 'present', 35.5, 2.0)",
  );
  await sql(
    db,
    "INSERT INTO raw_steps (run_id, time_us, source, state, step_count) VALUES (1, 1, 'phone', 'present', 12)",
  );
  await sql(
    db,
    'INSERT INTO preprocessing_results (run_id, method, method_version, parameter_version, computed_at_us, total_time_s, moving_time_s, distance_m, bridged_distance_m, average_bpm, max_bpm, median_bpm, best_pace_s_per_km, lap_count, heart_rate_time_s) '
    "VALUES (1, 'preprocessing', 1, 2, 99, 600.0, 590.0, 2000.0, 0.0, 150.5, 170, 151.0, 300.0, 1, 580.0)",
  );
  await sql(
    db,
    "INSERT INTO preprocessed_samples (run_id, channel, raw_id, time_us, state, discard_reason) VALUES (1, 'position', 1, 1, 'discarded', 'hardJump')",
  );
  await sql(
    db,
    "INSERT INTO preprocessed_spans (run_id, kind, start_us, end_us) VALUES (1, 'moving', 1, 9)",
  );
  await sql(
    db,
    'INSERT INTO rated_sections (run_id, start_us, end_us, method, method_version, parameter_version, assessed_at_us, heart_rate_present, heart_rate_estimated, heart_rate_unavailable, heart_rate_discarded, position_present, position_estimated, position_unavailable, position_discarded, missing_heart_rate_share, longest_heart_rate_gap_s, meets_heart_rate_gap_rule, settling_overlap_s, settling_share, gps_gaps) '
    "VALUES (1, 1, 9, 'section-quality', 1, 2, 99, 1, 0, 0, 0, 1, 0, 0, 0, 0.0, 0.0, 1, 0.0, 0.0, '[]')",
  );
  // original (ohne Wert, mit Grund und Basis), dessen Abschnitt, dann current.
  const cv =
      'INSERT INTO computed_values (run_id, value_key, role, value_real, unit, computed_at_us, data_from_us, data_to_us, measurement_count, sources, method, method_version, parameter_version, quality, unavailable_reason, hr_max_bpm, hr_rest_bpm, hr_max_is_estimated) ';
  await sql(
    db,
    "$cv VALUES (1, 'zone_time.unbekannt', 'original', NULL, 's', 99, 1, 9, 3, '[\"strap\"]', 'm', 1, 2, 'undeterminable', 'insufficientData', 190, NULL, 1)",
  );
  await sql(
    db,
    'INSERT INTO value_sections (computed_value_id, position, start_us, end_us, gps_median_accuracy_m, weight, late_factor, status, discard, reasons, oxygen_demand, estimate) '
    "VALUES (1, 0, 1, 2, 3.5, 1.0, 0.5, 'rejected', 'incomplete', '[\"a\"]', 30.5, 45.25)",
  );
  await sql(
    db,
    "$cv VALUES (1, 'zone_time.unbekannt', 'current', 12.5, 's', 100, 1, 9, 3, '[\"strap\"]', 'm', 1, 3, 'good', NULL, 190, 50, 0)",
  );
  await sql(
    db,
    'INSERT INTO computed_values (day, value_key, role, value_real, unit, computed_at_us, measurement_count, sources, method, method_version, parameter_version, quality) '
    "VALUES ('2026-11-07', 'atl', 'original', 7.0, 'au', 100, 1, '[]', 'm', 1, 1, 'good')",
  );
  await sql(
    db,
    'INSERT INTO profile (id, birth_year, body_weight_kg, body_height_m, resting_heart_rate_bpm, max_heart_rate_bpm, weekly_run_minutes, training_days_mask, usual_training_minutes) VALUES (1, 1990, 70.5, 1.8, 50, 190, 120, 5, 45)',
  );
  // Belastungsprofil (WP19), vor den übrigen in Schlüsselreihenfolge: vier Einstellungen gehören ins Archiv, die
  // unbestätigte Wahl und die Faktor-Merker sind technische Merker.
  for (final kv in const [
    ('load.all_recorded', '1'),
    ('load.coefficients', 'female'),
    ('load.coefficients_pending', 'male'),
    ('load.factor', 'banister;1.5;14;2026-11-07'),
    ('load.factor_declined', 'banister;3.0;14;2026-11-01'),
    ('load.factor_pending', 'banister;2.5;14;2026-11-08'),
    ('load.profile', 'banister'),
    ('load.profile_pending', 'edwards'),
    ('resting_hr.measured_at', '2026-11-10T07:12:00.000Z'),
    ('resting_hr.posture', 'lying'),
    ('resting_hr.source', 'camera'),
  ]) {
    await sql(db, "INSERT INTO settings VALUES ('${kv.$1}', '${kv.$2}', 1)");
  }
  await sql(db, "INSERT INTO settings VALUES ('unit.pace', 'min_km', 1)");
  await sql(
    db,
    "INSERT INTO settings VALUES ('values.calculationPending', '1,2', 1)",
  );
  await sql(db, "INSERT INTO settings VALUES ('values.refreshPending', '', 1)");
  await sql(
    db,
    "INSERT INTO settings VALUES ('recalculation.pending', 'x', 1)",
  );
  await sql(
    db,
    "INSERT INTO known_devices (device_id, display_name, is_preferred, added_at_us, last_used_at_us) VALUES ('AA:BB', 'Gurt', 1, 5, 7)",
  );
  // WP18 (Format 2): Angaben zum Lauf mit sRPE (45 min, RPE 5) und zwei
  // nachgetragene Trainings, eines mit Datum in der Zukunft. Synthetisch.
  await sql(
    db,
    "INSERT INTO run_feedback VALUES (1, 5, 2, 'Wade', 'yes', 'Notiz-Ä', 225.0, 2700.0, 'srpe_duration_rpe', 1)",
  );
  await sql(
    db,
    // Schema 22: das zweite Training ist automatisch übernommen (hc_auto 1).
    "INSERT INTO manual_trainings (day, kind, duration_s, rpe, hc_id, hc_auto) VALUES ('2026-11-01', 'other', 3600, 4, NULL, 0), ('2026-11-20', 'run', 1800, 0, 'hc-ex-1', 1)",
  );
  // Morgenfrage Beine (Schema 21): drei Tage mit den Stufen 1, 3 und 5.
  await sql(
    db,
    "INSERT INTO morning_legs (day, level) VALUES ('2026-11-01', 1), ('2026-11-02', 3), ('2026-11-03', 5)",
  );
  // Health Connect (WP32): je Tabelle Zeilen (synthetisch), Zonenversatz mit und ohne.
  await sql(
    db,
    'INSERT INTO health_sleep_sessions (id, hc_id, origin, start_us, end_us, offset_s) '
    "VALUES (1, 'hc-sl-1', 'com.example.sleep', 1000000, 28800000000, 3600), "
    "(2, 'hc-sl-2', 'com.example.other', 30000000000, 31000000000, NULL)",
  );
  await sql(
    db,
    'INSERT INTO health_sleep_stages (session_id, start_us, end_us, stage) '
    'VALUES (1, 1000000, 5000000, 4), (1, 5000000, 9000000, 5)',
  );
  await sql(
    db,
    'INSERT INTO health_values (hc_id, origin, kind, time_us, offset_s, value, unit) VALUES '
    "('hc-v-1', 'com.example.hrv', 'hrv_rmssd', 100, 0, 42.5, 'ms'), "
    "('hc-v-2', 'com.example.rhr', 'resting_heart_rate', 200, NULL, 55, 'bpm'), "
    "('hc-v-3', 'com.example.vo2', 'vo2_max', 300, 7200, 48.25, 'ml/min/kg')",
  );
  await sql(
    db,
    // Schema 22: RPE, Bereich, Stufe, Stand und Ortstag der Übernahme.
    'INSERT INTO health_exercises (id, hc_id, origin, exercise_type, start_us, end_us, offset_s, '
    'rpe, strength_area, leg_level, auto_state, auto_day) '
    "VALUES (1, 'hc-ex-1', 'com.example.sport', 56, 1000, 2000000, 3600, "
    "6.5, 'legs', 'moderate', 'adopted_unseen', '2026-11-20')",
  );
  // Geplante Einheiten (Schema 22): eine mit Uhrzeit und Bereich, eine nur
  // mit Datum und erledigt.
  await sql(
    db,
    'INSERT INTO health_planned_exercises (id, hc_id, origin, day, start_us, '
    'end_us, offset_s, has_explicit_time, exercise_type, strength_area, '
    'leg_level, completed_hc_id) VALUES '
    "(1, 'hc-plan-1', 'com.example.plan', '2026-11-21', 5000, 6000, 3600, 1, 70, 'legs', 'hard', NULL), "
    "(2, 'hc-plan-2', 'com.example.plan', '2026-11-19', 7000, 7000, NULL, 0, 56, NULL, NULL, 'hc-ex-1')",
  );
  await sql(
    db,
    'INSERT INTO health_exercise_heart_rates (exercise_id, time_us, bpm) '
    'VALUES (1, 1000, 120), (1, 61000000, 150)',
  );
  // Leistungsprognose (Schema 6): eine Wettkampfzeit ohne Lauf, ein
  // bestätigter Lauf mit Verweis, ein abgelehnter Vorschlag.
  await sql(
    db,
    'INSERT INTO reference_performances (kind, distance_m, time_s, performed_on, created_at_us, run_id) '
    "VALUES ('race', 10000.0, 3012.5, '2026-10-01', 7, NULL), "
    "('confirmedRun', 5000.0, 1490.0, '2026-11-02', 8, 1)",
  );
  await sql(db, 'INSERT INTO rejected_suggestions (run_id) VALUES (1)');
  // Ziel (Schema 7): Zeitziel über 10 km, Lauftage Mo, Mi, Fr (Maske 21).
  await sql(
    db,
    'INSERT INTO goals (id, type, distance, target_s, target_date, run_days, '
    'max_session_s, weekly_cap_s, current_weekly_s, can_run_30, hard_session, '
    'created_at_us) '
    "VALUES (1, 'time', 'tenKilometers', 3000.0, '2027-03-20', 21, 3600.0, "
    "14400.0, 7200.0, 'yes', 1, 9)",
  );
  // Plan (Schema 7): eine Fassung mit zwei Einheiten; die erste mit Lauf und
  // Geh-Lauf-Segmenten in Sekunden, die zweite ein Ruhetag. Synthetisch.
  await sql(
    db,
    'INSERT INTO plans (id, goal_id, created_at_us, valid_from, "trigger", '
    'reason, method, method_version, parameter_version, inputs, summary) '
    "VALUES (1, 1, 10, '2026-11-02', 'create', 'goalCreated', 'plan-rules', "
    '1, 1, \'{"inputsVersion":1,"anchor":"2026-11-02","startWeeklyMinutes":120,"walkRunWeeks":0,"easyPaceSecondsPerKm":null,"easyRunCount":0,"lastWeekMinutes":null,"achievedShare":null,"walkRunStart":null,"walkRunFrom":null,"intensity":null,"today":"2026-11-02"}\', '
    '\'{"weeks":12,"estimated":true}\')',
  );
  await sql(
    db,
    'INSERT INTO plan_units (id, plan_id, day, week, phase, kind, minutes, '
    'structure, run_id, pinned, fixed) VALUES '
    "(1, 1, '2026-11-02', 0, 'entry', 'walkRun', 30, "
    '\'[{"kind":"walk","minutes":5,"seconds":300},'
    '{"kind":"run","minutes":2,"seconds":90,"intensity":{"rpeMin":3,'
    '"rpeMax":4,"paceFast":360.0,"paceSlow":420.0,"basis":"estimate",'
    '"hrMin":null,"hrMax":null,"estimated":true,"maxHrEstimated":false,'
    '"paceIsLimit":false}}]\', 1, 1, \'none\'), '
    "(2, 1, '2026-11-03', 0, 'entry', 'rest', 0, '[]', NULL, 1, 'day'), "
    "(3, 1, '2026-11-04', 0, 'entry', 'easy', 30, "
    '\'[{"kind":"easy","minutes":30}]\', NULL, 1, \'easyForHard\')',
  );
  await sql(
    db,
    "INSERT INTO consents VALUES ('$fixtureConsentMarker', 'granted', 5)",
  );
  await sql(
    db,
    "INSERT INTO storage_meta VALUES ('technisch', '$fixtureConsentMarker')",
  );
}
