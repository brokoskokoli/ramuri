#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Erzeugt Testvektoren fuer das Archivformat (docs/contracts/archive.md).

Unabhaengig vom Dart-Code, nur nach dem Vertragstext geschrieben.
Aufruf:  python -I tool/archive_vectors/make_vectors.py --out <verzeichnis>
Alle Daten sind synthetisch; Passwoerter und Salze sind fest.
"""
import argparse, gzip, hashlib, json, os, struct, unicodedata

from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.argon2 import Argon2id

MAGIC = b"RUNARCHV"
MEM, T, P, KLEN = 65536, 3, 1, 32
CHUNK = 65536


def header(salt: bytes, version: int = 1) -> bytes:
    h = MAGIC + struct.pack(">HIIBB", version, MEM, T, P, KLEN) + salt
    assert len(h) == 36
    return h


def derive(password: bytes, salt: bytes) -> bytes:
    return Argon2id(salt=salt, length=KLEN, iterations=T, lanes=P,
                    memory_cost=MEM).derive(password)


def nonce(counter: int, last: bool) -> bytes:
    return counter.to_bytes(11, "big") + (b"\x01" if last else b"\x00")


def split(pt: bytes):
    """Stuecke nach 3.2: leer -> ein leeres letztes Stueck; sonst letztes nicht leer."""
    if not pt:
        return [b""]
    return [pt[i:i + CHUNK] for i in range(0, len(pt), CHUNK)]


def encrypt(pt: bytes, salt: bytes, key: bytes, version: int = 1):
    h = header(salt, version)
    aead = ChaCha20Poly1305(key)
    parts = split(pt)
    cts = [aead.encrypt(nonce(i, i == len(parts) - 1), c, h)
           for i, c in enumerate(parts)]
    return h, cts


def stream(label: str, n: int) -> bytes:
    """Deterministische Pseudo-Bytes (SHA-256 im Zaehlermodus), nicht komprimierbar."""
    out, i = bytearray(), 0
    while len(out) < n:
        out += hashlib.sha256(f"{label}/{i}".encode()).digest()
        i += 1
    return bytes(out[:n])


SECTIONS = ["runs", "laps", "run_gaps", "raw_positions", "raw_heart_rates",
            "raw_altitudes", "raw_steps", "preprocessing_results",
            "preprocessed_samples", "preprocessed_spans", "rated_sections",
            "computed_values", "value_sections", "profile", "settings",
            "known_devices", "goals", "plans", "active_warning"]


# Format 2 (Schema 5, WP18): Abschnitte 17 und 18 kommen nach known_devices (Vertrag 4.3).
SECTIONS_V2 = SECTIONS[:16] + ["run_feedback", "manual_trainings"] + SECTIONS[16:]

# Schema 6 (WP20, weiter Format 2): Abschnitte 22 und 23 ans Ende (Vertrag 4.3).
SECTIONS_S6 = SECTIONS_V2 + ["reference_performances", "rejected_suggestions"]

# Schema 7 (WP21, weiter Format 2): Abschnitte 19 `goals` und 20 `plans` tragen Zeilen, 21 bleibt
# leer; `plan_units` kommt als Nummer 24 ans Ende (Vertrag 4.3).
SECTIONS_S7 = SECTIONS_S6 + ["plan_units"]

# Schema 8 (WP22, weiter Format 2): gleiche Abschnitte, `plan_units` hat die Spalte `fixed` am Ende
# (Vertrag 4.3); Archive mit Schema 7 lesen sich mit fixed = "none".
SECTIONS_S8 = SECTIONS_S7

# Schema 9 (WP26, weiter Format 2): Abschnitt 25 `raw_rr_packets` am Ende; `rr` ist ein BLOB
# (uint16 little-endian, 1/1024 s), in der Datei als kleingeschriebener Hex-Text.
SECTIONS_S9 = SECTIONS_S8 + ["raw_rr_packets"]

# Schema 10 (WP25, weiter Format 2): `runs` bekommt am Ende die Spalte `mode` (`gps`/`treadmill`),
# Abschnitt 26 `treadmill_settings` kommt ans Ende. Archive bis Schema 9 lesen sich mit mode = "gps".
SECTIONS_S10 = SECTIONS_S9 + ["treadmill_settings"]

# Schema 11 (WP23, weiter Format 2): gleiche 26 Abschnitte; Abschnitt 21 `active_warning` traegt
# ab jetzt Zeilen (hoechstens eine, id = 1; Vertrag 4.3), davor 0.
SECTIONS_S11 = SECTIONS_S10

# Schema 12 (WP32, weiter Format 2): `manual_trainings` bekommt am Ende `hc_id`, die Abschnitte 27 bis 31
# (`health_*`, importierte Health-Connect-Daten) kommen ans Ende. Archive bis Schema 11 lesen hc_id als null.
SECTIONS_S12 = SECTIONS_S11 + ["health_sleep_sessions", "health_sleep_stages", "health_values",
                               "health_exercises", "health_exercise_heart_rates"]

# Schema 13 (WP33, weiter Format 2): Abschnitte 32 `morning_measurements` und 33
# `morning_rr_packets` am Ende; `camera_ibi` (float32 little-endian, ms) und `rr` (uint16
# little-endian, 1/1024 s) sind BLOBs, in der Datei als kleingeschriebener Hex-Text.
SECTIONS_S13 = SECTIONS_S12 + ["morning_measurements", "morning_rr_packets"]

# Schema 14 (WP37, weiter Format 2): Abschnitt 34 `morning_raw_signals` am Ende (`frames` ist ein BLOB aus
# float64 little-endian, 35 Werte je Bild, als Hex-Text); `known_devices.last_used_at_us` und in
# `morning_measurements` `window_start_s`, `window_end_s`, `rest_skipped_after_s`, `unusable_reason`
# kommen ans Zeilenende, `resting_hr_bpm` darf null sein. Archive bis Schema 13 lesen die neuen Spalten als null.
SECTIONS_S14 = SECTIONS_S13 + ["morning_raw_signals"]

# Schema 15 (weiter Format 2, FR-0220): Abschnitte wie Schema 14; in `morning_raw_signals` kommen
# `camera_id`, `physical_camera_id` (nur mit `camera_id`) und `focal_length_mm` (> 0) ans Zeilenende,
# null = nicht bekannt. Archive bis Schema 14 lesen die neuen Spalten als null.
SECTIONS_S15 = SECTIONS_S14

# Schema 16 (weiter Format 2, PAR-160K): Abschnitte wie Schema 15; in `morning_measurements` kommt `chosen`
# (0/1, vom Nutzer als gueltige Messung des Tages gewaehlt) ans Zeilenende. Archive bis Schema 15 lesen 0.
SECTIONS_S16 = SECTIONS_S15

# Schema 17 (weiter Format 2, FR-0217): Abschnitte wie Schema 16; in `morning_raw_signals` kommen `isp_frames`
# (BLOB als Hex, je Bild 19 float64 LE, NaN = nicht gemeldet, null = nicht aufgezeichnet), die fuenf Schalter
# `diag_*` (0/1) und `diag_awb_variant` (`matrix`/`lock`, nur bei diag_awb_fixed) ans Zeilenende.
# Archive bis Schema 16 lesen null bzw. 0.
SECTIONS_S17 = SECTIONS_S16

# Schema 18 (weiter Format 2, FR-0221): Abschnitte wie Schema 17; in `runs` kommt `sport` (`rope`, `cycling`,
# `rowing`, `other`; gesetzt genau bei mode `sport`, sonst null) ans Zeilenende. Archive bis Schema 17 lesen null.
SECTIONS_S18 = SECTIONS_S17

# Schema 19 (weiter Format 2, ADR-0004): Abschnitte wie Schema 18; in `computed_values` kommt
# `preprocessing_version` (Text an Laufwerten, null an Tageswerten) ans Zeilenende. Kein eigener Vektor.
# Schema 20 (weiter Format 2, FR-0199, PAR-238): Abschnitte wie Schema 19; `manual_trainings.kind` auch
# `strength_legs` und `strength_upper`, `leg_level` (`light`, `moderate`, `hard`; gesetzt genau bei
# `strength_legs`, sonst null) kommt ans Zeilenende. Archive bis Schema 19 lesen null.
SECTIONS_S20 = SECTIONS_S18

# Schema 21 (weiter Format 2, FR-0225, PAR-243): Abschnitt 35 `morning_legs` am Ende (Morgenfrage Beine:
# `day` Ortstag, Schluessel, aufsteigend; `level` 1 bis 5). Archive bis Schema 20 haben den Abschnitt nicht.
SECTIONS_S21 = SECTIONS_S20 + ["morning_legs"]

# Schema 22 (weiter Format 2, FR-0023, FR-0199): `manual_trainings.hc_auto` (0/1, 1 nur mit hc_id) und an
# `health_exercises` `rpe` (0 bis 10), `strength_area` (`legs`/`upper`), `leg_level` (nur bei `legs`),
# `auto_state` (`adopted_unseen`, `adopted_seen`, `declined`), `auto_day` (Ortstag) kommen ans Zeilenende;
# Abschnitt 36 `health_planned_exercises` am Ende. Archive bis Schema 21 lesen 0 bzw. null und keinen Abschnitt 36.
SECTIONS_S22 = SECTIONS_S21 + ["health_planned_exercises"]

# "Heute" der Leser-Tests im Adapter-Paket (Ortstag, siehe archive_import_vectors_test.dart).
# manual_trainings darf nicht nach diesem Tag liegen (Vertrag 4.3).
V2_TODAY = "2026-11-20"


def archive_rows():
    t0 = 1792000000000000
    r = {s: [] for s in SECTIONS}
    r["runs"] = [
        dict(id=1, state="finished", started_at_us=t0, ended_at_us=t0 + 600_000_000, ended_utc_offset_s=3600),
        dict(id=7, state="active", started_at_us=t0 + 86_400_000_000, ended_at_us=None, ended_utc_offset_s=None),
    ]
    r["laps"] = [dict(id=1, run_id=1, lap_index=1, marked_at_us=t0 + 300_000_000, lap_time_s=300.5)]
    r["run_gaps"] = [dict(id=1, run_id=1, kind="manual_pause", start_us=t0 + 100_000_000, end_us=None)]
    r["raw_positions"] = [
        dict(id=1, run_id=1, time_us=t0 + 1_000_000, source="gps", state="present", latitude_deg=52.5, longitude_deg=13.25,
             accuracy_m=4.5, speed_mps=3.0, speed_accuracy_mps=0.5, vertical_accuracy_m=None),
        dict(id=2, run_id=1, time_us=t0 + 2_000_000, source="gps", state="unavailable", latitude_deg=None,
             longitude_deg=None, accuracy_m=None, speed_mps=None, speed_accuracy_mps=None, vertical_accuracy_m=None),
    ]
    r["raw_heart_rates"] = [dict(id=1, run_id=1, time_us=t0 + 1_000_000, source="ble", state="present", bpm=150, contact="good"),
                            dict(id=2, run_id=1, time_us=t0 + 2_000_000, source="ble", state="unavailable", bpm=None, contact="unsupported")]
    r["raw_altitudes"] = [dict(id=1, run_id=1, time_us=t0 + 1_000_000, source="baro", state="present", altitude_m=34.25, vertical_accuracy_m=1.0)]
    r["raw_steps"] = [dict(id=1, run_id=1, time_us=t0 + 1_000_000, source="pedometer", state="present", step_count=1234)]
    r["preprocessing_results"] = [dict(
        id=1, run_id=1, method="basic", method_version=1, parameter_version=1, computed_at_us=t0 + 700_000_000,
        total_time_s=600.0, moving_time_s=590, distance_m=2000.0, bridged_distance_m=0, average_bpm=150.5,
        max_bpm=172, median_bpm=151.0, best_pace_s_per_km=285.0, lap_count=1, heart_rate_time_s=None)]
    r["preprocessed_samples"] = [dict(id=1, run_id=1, channel="position", raw_id=1, time_us=t0 + 1_000_000, state="present", discard_reason=None),
                                 dict(id=2, run_id=1, channel="position", raw_id=2, time_us=t0 + 2_000_000, state="discarded", discard_reason="accuracy")]
    r["preprocessed_spans"] = [dict(id=1, run_id=1, kind="settling", start_us=t0 + 10_000_000, end_us=t0 + 20_000_000)]
    r["rated_sections"] = [dict(
        id=1, run_id=1, start_us=t0, end_us=t0 + 600_000_000, method="rating", method_version=1, parameter_version=1,
        assessed_at_us=t0 + 710_000_000, heart_rate_present=550, heart_rate_estimated=0, heart_rate_unavailable=40,
        heart_rate_discarded=10, position_present=580, position_estimated=0, position_unavailable=10, position_discarded=10,
        missing_heart_rate_share=0.0666667, longest_heart_rate_gap_s=12.5, meets_heart_rate_gap_rule=1,
        settling_overlap_s=0, settling_share=0, gps_gaps='[[1,2,0]]')]
    # Je (Lauf oder Tag, value_key) genau eine Zeile je Rolle (Vertrag 4.2); original
    # vor current, ids aufsteigend. value_sections folgen der Reihenfolge der Werte.
    def cv(i, run, day, key, role, val, **kw):
        d = dict(id=i, run_id=run, day=day, value_key=key, role=role, value_real=val, unit="au",
                 computed_at_us=t0 + 700_000_000 + i * 10_000_000, data_from_us=None, data_to_us=None,
                 measurement_count=1, sources="[]", method="trimp", method_version=1, parameter_version=1,
                 quality="good", unavailable_reason=None, hr_max_bpm=None, hr_rest_bpm=None,
                 hr_max_is_estimated=None)
        d.update(kw)
        return d
    run_kw = dict(data_from_us=t0, data_to_us=t0 + 600_000_000, measurement_count=550, sources='["heart_rate"]',
                  hr_max_bpm=190, hr_rest_bpm=55)
    gone = dict(unit="x", data_from_us=None, data_to_us=None, measurement_count=0, sources="[]",
                method="neue_methode", method_version=9, parameter_version=9, quality="undeterminable",
                unavailable_reason="neuer_code")
    r["computed_values"] = [
        cv(1, 1, None, "trimp_run", "original", 87.5, hr_max_is_estimated=0, **run_kw),
        cv(2, 1, None, "trimp_run", "current", 88.0, parameter_version=2, hr_max_is_estimated=1, **run_kw),
        cv(3, 1, None, "zukunft_kennzahl_äö", "original", None, **gone),
        cv(4, 1, None, "zukunft_kennzahl_äö", "current", None, **gone),
        cv(5, None, "2026-11-07", "trimp_day", "original", 9007199254740993.0 / 2),
        cv(6, None, "2026-11-07", "trimp_day", "current", 4503599627370497.5),
    ]
    vs = lambda i, cvid, est: dict(
        id=i, computed_value_id=cvid, position=0, start_us=t0, end_us=t0 + 600_000_000, gps_median_accuracy_m=4.5,
        weight=1.0, late_factor=1, status="eligible", discard=None, reasons='["a","b"]', oxygen_demand=None, estimate=est)
    r["value_sections"] = [vs(1, 1, 87.5), vs(2, 2, 88.0)]
    r["profile"] = [dict(id=1, birth_year=1985, body_weight_kg=72.5, body_height_m=1.78, resting_heart_rate_bpm=55,
                         max_heart_rate_bpm=None, weekly_run_minutes=120, training_days_mask=21, usual_training_minutes=45)]
    r["settings"] = [dict(key="a.unknown.key", value="Wert „Umlaut“ \U0001F3C3 \"q\" \\ \n", updated_at_us=9007199254740993),
                     dict(key="units", value="metric", updated_at_us=t0)]
    r["known_devices"] = [dict(id=1, device_id="AA:BB:CC:DD:EE:FF", display_name=None, is_preferred=1, added_at_us=t0)]
    return r


def archive_rows_v2(future_training=False):
    """Format 2: die Zeilen von Format 1 plus run_feedback und manual_trainings."""
    r = archive_rows()
    r["run_feedback"] = [
        # Lauf 1: alle Angaben, sRPE = 590 s / 60 * 6 = 59 (srpe_duration_rpe, Version 1)
        dict(run_id=1, rpe=6, wellbeing=4, complaints="Wade links \u00e4\u00f6", warning_answer="no",
             note="Notiz \u201eUmlaut\u201c", srpe_points=59.0, srpe_duration_s=590.0,
             srpe_method="srpe_duration_rpe", srpe_method_version=1),
        # Lauf 7: nur Beschwerden mit Warnsignal-Antwort, ohne RPE und ohne sRPE
        dict(run_id=7, rpe=None, wellbeing=None, complaints="Knie", warning_answer="yes", note=None,
             srpe_points=None, srpe_duration_s=None, srpe_method=None, srpe_method_version=None),
    ]
    r["manual_trainings"] = [
        dict(id=1, day="2026-11-01", kind="other", duration_s=3600, rpe=4),
        dict(id=2, day=V2_TODAY, kind="run", duration_s=1800, rpe=0),  # Grenzfall: heute, angenommen
    ]
    if future_training:  # Tag nach heute: der Leser lehnt das ganze Archiv ab
        r["manual_trainings"].append(dict(id=3, day="2026-11-21", kind="other", duration_s=600, rpe=3))
    return r


def archive_rows_s6():
    """Schema 6: die Zeilen von Format 2/Schema 5 plus Referenzleistungen und abgelehnte Vorschlaege."""
    r = archive_rows_v2()
    r["reference_performances"] = [
        dict(id=1, kind="race", distance_m=10000.0, time_s=3000.0, performed_on="2026-10-04",
             created_at_us=1791100000000000, run_id=None),
        dict(id=2, kind="test", distance_m=5000.0, time_s=1260.5, performed_on="2026-10-20",
             created_at_us=1792500000000000, run_id=None),
        # bestaetigter Lauf: verweist auf Lauf 1 des Archivs
        dict(id=3, kind="confirmedRun", distance_m=4200.0, time_s=1200.0, performed_on="2026-11-02",
             created_at_us=1793000000000000, run_id=1),
    ]
    r["rejected_suggestions"] = [dict(id=1, run_id=7)]
    return r


def archive_rows_s7():
    """Schema 7: die Zeilen von Schema 6 plus Trainingsziel (Singleton, id 1), Plan und Plan-Einheiten."""
    r = archive_rows_s6()
    # Zeitziel ueber 10 km; Lauftage Mo, Mi, Fr (Bitmaske 1+4+16 = 21, Bit 0 = Montag).
    r["goals"] = [dict(id=1, type="time", distance="tenKilometers", target_s=3000.0,
                       target_date="2027-03-20", run_days=21, max_session_s=3600.0,
                       weekly_cap_s=14400.0, current_weekly_s=7200.0, can_run_30="yes",
                       hard_session=1, created_at_us=1793000000000000)]
    # Eine Fassung des Plans (inputs, summary: JSON-Text) und zwei Einheiten: ein Geh-Lauf mit
    # Segmenten in Sekunden und Zuordnung zu Lauf 1, ein Ruhetag (pinned, ohne Lauf).
    r["plans"] = [dict(id=1, goal_id=1, created_at_us=1793000100000000, valid_from="2026-11-09",
                       trigger="create", reason="goalCreated", method="plan-rules", method_version=1,
                       parameter_version=1,
                       inputs=json.dumps(
                           {"inputsVersion": 1, "anchor": "2026-11-09", "startWeeklyMinutes": 120,
                            "walkRunWeeks": 0, "easyPaceSecondsPerKm": None, "easyRunCount": 0,
                            "lastWeekMinutes": None, "achievedShare": None, "walkRunStart": None,
                            "walkRunFrom": None, "intensity": None, "today": "2026-11-09"},
                           separators=(",", ":")),
                       summary=json.dumps({"weeks": 12, "estimated": True},
                                          separators=(",", ":")))]
    walk_run = [
        {"kind": "walk", "minutes": 5, "seconds": 300},
        {"kind": "run", "minutes": 2, "seconds": 90,
         "intensity": {"rpeMin": 3, "rpeMax": 4, "paceFast": 360.0, "paceSlow": 420.0,
                       "basis": "estimate", "hrMin": None, "hrMax": None, "estimated": True,
                       "maxHrEstimated": False, "paceIsLimit": False}},
    ]
    r["plan_units"] = [
        dict(id=1, plan_id=1, day="2026-11-09", week=0, phase="entry", kind="walkRun", minutes=30,
             structure=json.dumps(walk_run, separators=(",", ":")), run_id=1, pinned=0),
        dict(id=2, plan_id=1, day="2026-11-10", week=0, phase="entry", kind="rest", minutes=0,
             structure="[]", run_id=None, pinned=1),
    ]
    return r


def archive_rows_s8():
    """Schema 8: die Zeilen von Schema 7, Plan-Einheiten mit `fixed`; dazu eine ersetzte Einheit
    (Art vom Nutzer, fixed = "kind", pinned) neben dem Ruhetag (fixed = "day") und eine harte
    Einheit, die der Nutzer durch einen lockeren Lauf ersetzt hat (fixed = "easyForHard", nur mit
    kind = "easy" und pinned)."""
    r = archive_rows_s7()
    units = [dict(u, fixed="day" if u["kind"] == "rest" else "none") for u in r["plan_units"]]
    tempo = [{"kind": "warmUp", "minutes": 10}, {"kind": "tempo", "minutes": 15},
             {"kind": "coolDown", "minutes": 5}]
    units.append(dict(id=3, plan_id=1, day="2026-11-11", week=0, phase="entry", kind="tempo",
                      minutes=30, structure=json.dumps(tempo, separators=(",", ":")), run_id=None,
                      pinned=1, fixed="kind"))
    easy = [{"kind": "easy", "minutes": 30}]
    units.append(dict(id=4, plan_id=1, day="2026-11-12", week=0, phase="entry", kind="easy",
                      minutes=30, structure=json.dumps(easy, separators=(",", ":")), run_id=None,
                      pinned=1, fixed="easyForHard"))
    r["plan_units"] = units
    return r


def archive_rows_s9():
    """Schema 9: die Zeilen von Schema 8 und RR-Pakete (synthetisch) mit den Randwerten 0 und
    65535, zwei Quellen (source) und einem Paket des zweiten Laufs. `rr` ist hex(uint16 LE)."""
    import struct
    t0 = 1792000000000000
    r = archive_rows_s8()

    def rr(*values):
        return struct.pack("<%dH" % len(values), *values).hex()

    r["raw_rr_packets"] = [
        dict(id=1, run_id=1, time_us=t0 + 1_000_000, source="ble", rr=rr(1024, 0, 65535, 512)),
        dict(id=2, run_id=1, time_us=t0 + 2_000_000, source="ble2", rr=rr(65535)),
        dict(id=3, run_id=7, time_us=t0 + 86_400_000_000 + 1_000_000, source="ble", rr=rr(0, 1, 255, 256)),
    ]
    return r


def archive_rows_s10():
    """Schema 10: die Zeilen von Schema 9, `runs.mode` (Lauf 1 gps, Lauf 7 treadmill) und
    Laufbandeinstellungen des Laufs 7: Start mit Steigung, Aenderung ohne Steigung (unbekannt,
    nicht 0), Stillstand (0 m/s). offset_us = Zeit ab Laufbeginn."""
    r = archive_rows_s9()
    for row in r["runs"]:
        row["mode"] = "treadmill" if row["id"] == 7 else "gps"
    r["treadmill_settings"] = [
        dict(id=1, run_id=7, offset_us=0, speed_mps=2.5, incline_percent=1.5),
        dict(id=2, run_id=7, offset_us=300_000_000, speed_mps=3.0, incline_percent=None),
        dict(id=3, run_id=7, offset_us=600_000_000, speed_mps=0.0, incline_percent=0.0),
    ]
    return r


def archive_rows_s11():
    """Schema 11: die Zeilen von Schema 10 und ein Warnsignal (Quelle run_feedback, Lauf 7)."""
    r = archive_rows_s10()
    r["active_warning"] = [dict(id=1, reported_on="2026-11-18", source="run_feedback", run_id=7)]
    return r


def archive_rows_s12():
    """Schema 12: die Zeilen von Schema 11, `manual_trainings.hc_id` (Training 1 selbst eingetragen = null,
    Training 2 uebernommen aus der Einheit hc-ex-1) und Health-Connect-Daten (nur synthetische Werte):
    zwei Schlafsitzungen (zwei Quell-Apps, eine ohne Phasen und ohne Zonenversatz), je ein Einzelwert
    jeder Art (Ruhepuls als Ganzzahl-Schreibweise), eine Einheit mit zwei Pulswerten."""
    r = archive_rows_s11()
    for row in r["manual_trainings"]:
        row["hc_id"] = "hc-ex-1" if row["id"] == 2 else None
    t0 = 1792000000000000
    r["health_sleep_sessions"] = [
        dict(id=1, hc_id="hc-sl-1", origin="com.example.sleep", start_us=t0, end_us=t0 + 28_800_000_000, offset_s=3600),
        dict(id=2, hc_id="hc-sl-2", origin="com.example.other", start_us=t0 + 86_400_000_000,
             end_us=t0 + 86_400_000_000 + 1_800_000_000, offset_s=None),
    ]
    r["health_sleep_stages"] = [
        dict(id=1, session_id=1, start_us=t0, end_us=t0 + 5_400_000_000, stage=4),
        dict(id=2, session_id=1, start_us=t0 + 5_400_000_000, end_us=t0 + 9_000_000_000, stage=5),
    ]
    r["health_values"] = [
        dict(id=1, hc_id="hc-v-1", origin="com.example.hrv", kind="hrv_rmssd", time_us=t0 + 28_800_000_000,
             offset_s=0, value=42.5, unit="ms"),
        dict(id=2, hc_id="hc-v-2", origin="com.example.rhr", kind="resting_heart_rate",
             time_us=t0 + 28_900_000_000, offset_s=None, value=55, unit="bpm"),
        dict(id=3, hc_id="hc-v-3", origin="com.example.vo2", kind="vo2_max", time_us=t0 + 29_000_000_000,
             offset_s=7200, value=48.25, unit="ml/min/kg"),
    ]
    r["health_exercises"] = [
        dict(id=1, hc_id="hc-ex-1", origin="com.example.sport", exercise_type=56, start_us=t0 + 1_000_000,
             end_us=t0 + 1_801_000_000, offset_s=3600),
    ]
    r["health_exercise_heart_rates"] = [
        dict(id=1, exercise_id=1, time_us=t0 + 1_000_000, bpm=120),
        dict(id=2, exercise_id=1, time_us=t0 + 61_000_000, bpm=150),
    ]
    return r


def archive_rows_s13():
    """Schema 13: die Zeilen von Schema 12 und zwei Morgenmessungen (synthetisch): eine volle
    (liegend, Schlafstufe, vor der Validierung, mit Gurt-RR) und eine sitzend, eingeschraenkt,
    ohne RMSSD, Zeitrauschen und Schlafstufe, ausserhalb des Morgenfensters, mit negativem
    UTC-Versatz, ohne Abstaende (leerer BLOB) und ohne Gurt-RR. `camera_ibi` und `rr` sind Hex."""
    import struct
    r = archive_rows_s12()
    t = 1792000000000000

    def ibi(*values):
        return struct.pack("<%df" % len(values), *values).hex()

    def rr(*values):
        return struct.pack("<%dH" % len(values), *values).hex()

    r["morning_measurements"] = [
        dict(id=1, measured_at_us=t + 7 * 3600 * 1_000_000, utc_offset_s=3600, posture="lying",
             device_manufacturer="Testhersteller", device_model="Testmodell 1",
             method="camera-ppg", method_version=1, quality="good", resting_hr_bpm=52.3,
             rmssd_ms=41.5, timing_noise_ms=12.25, sleep_band="from6to7", before_validation=1,
             outside_window=0, camera_ibi=ibi(1100.5, 1180.25, 1150.0)),
        dict(id=2, measured_at_us=t + 86_400_000_000 + 13 * 3600 * 1_000_000, utc_offset_s=-12600,
             posture="sitting", device_manufacturer="Testhersteller", device_model="Testmodell 1",
             method="camera-ppg", method_version=1, quality="limited", resting_hr_bpm=60.1,
             rmssd_ms=None, timing_noise_ms=None, sleep_band=None, before_validation=0,
             outside_window=1, camera_ibi=""),
    ]
    r["morning_rr_packets"] = [
        dict(id=1, measurement_id=1, time_us=t + 7 * 3600 * 1_000_000 + 1_000_000, source="ble",
             rr=rr(1024, 0, 65535, 512)),
        dict(id=2, measurement_id=1, time_us=t + 7 * 3600 * 1_000_000 + 2_000_000, source="ble2",
             rr=rr(1000)),
    ]
    return r


def archive_rows_s14():
    """Schema 14: die Zeilen von Schema 13 (nur synthetische Werte) mit den neuen Spalten. Gerät 1 mit
    `last_used_at_us`, Gerät 2 ohne (null). Morgenmessung 1 mit Fenster 5 bis 65 s, nach 37,5 s
    uebersprungener Ruhephase (Verfahren Version 2) und Rohsignal; Messung 2 ohne die neuen Angaben (null);
    Messung 3 unbrauchbar (Stufe `unusable`, ohne Puls, Grund `noFinger`, ohne Abstaende), ohne Rohsignal.
    Rohsignal: drei Bilder, je t, r, g, r16[0..15], g16[0..15] als float64 little-endian (840 Byte)."""
    import struct
    r = archive_rows_s13()
    t = 1792000000000000
    r["known_devices"][0]["last_used_at_us"] = t + 3_600_000_000
    r["known_devices"].append(dict(id=2, device_id="11:22:33:44:55:66", display_name="Testgurt", is_preferred=0,
                                   added_at_us=t + 1, last_used_at_us=None))
    m1, m2 = r["morning_measurements"]
    m1["method_version"] = 2
    m1.update(window_start_s=5.0, window_end_s=65.0, rest_skipped_after_s=37.5, unusable_reason=None)
    m2.update(window_start_s=None, window_end_s=None, rest_skipped_after_s=None, unusable_reason=None)
    r["morning_measurements"].append(
        dict(id=3, measured_at_us=t + 2 * 86_400_000_000 + 6 * 3600 * 1_000_000, utc_offset_s=3600,
             posture="lying", device_manufacturer="Testhersteller", device_model="Testmodell 1",
             method="camera-ppg", method_version=2, quality="unusable", resting_hr_bpm=None,
             rmssd_ms=None, timing_noise_ms=None, sleep_band=None, before_validation=0, outside_window=0,
             camera_ibi="", window_start_s=None, window_end_s=None, rest_skipped_after_s=None,
             unusable_reason="noFinger"))
    frames = []
    for i in range(3):
        vals = [i * 0.033, 200.0 + i, 40.5 + i * 0.25] + [190.0 + k + i for k in range(16)] + \
               [38.0 + k * 0.5 + i for k in range(16)]
        assert len(vals) == 35
        frames.append(struct.pack("<35d", *vals))
    r["morning_raw_signals"] = [
        dict(measurement_id=1, frame_count=3, frames=b"".join(frames).hex(), exposure_time_ns=16_666_666,
             iso=100, timestamp_source="realtime", rolling_shutter_skew_ns=None, torch_strength=1,
             frame_gap_count=1, frame_gap_total_s=0.125, saturated_fraction=None),
    ]
    return r


def archive_rows_s15():
    """Schema 15: die Zeilen von Schema 14 mit der verwendeten Kamera im Rohsignal. Rohsignal von Messung 1
    mit Kamera `0`, physischer Kamera `2` und Brennweite 2,2 mm; zweites Rohsignal (Messung 2, ein Bild) nur mit
    Kamera `1`, ohne physische Kamera und Brennweite (null)."""
    import struct
    r = archive_rows_s14()
    r["morning_raw_signals"][0].update(camera_id="0", physical_camera_id="2", focal_length_mm=2.2)
    vals = [0.0, 210.0, 41.0] + [180.0 + k for k in range(16)] + [36.0 + k * 0.5 for k in range(16)]
    r["morning_raw_signals"].append(
        dict(measurement_id=2, frame_count=1, frames=struct.pack("<35d", *vals).hex(), exposure_time_ns=None,
             iso=None, timestamp_source=None, rolling_shutter_skew_ns=None, torch_strength=None,
             frame_gap_count=0, frame_gap_total_s=0.0, saturated_fraction=None, camera_id="1",
             physical_camera_id=None, focal_length_mm=None))
    return r


def archive_rows_s16():
    """Schema 16: die Zeilen von Schema 15 mit der Wahl an den Morgenmessungen. Messung 1 gewaehlt (1),
    Messungen 2 und 3 nicht (0)."""
    r = archive_rows_s15()
    for m in r["morning_measurements"]:
        m["chosen"] = 1 if m["id"] == 1 else 0
    return r


def archive_rows_s17():
    """Schema 17: die Zeilen von Schema 16 mit ISP-Werten und Diagnose-Schaltern im Rohsignal. Rohsignal von
    Messung 1 (drei Bilder) mit ISP-Werten je Bild (Bild 2 ohne Farbverstaerkungen und Fokusdistanz, also NaN;
    Bild 3 ganz ohne Ergebnis, alle NaN), Rauschunterdrueckung aus und Weissabgleich fest mit `matrix`;
    Rohsignal von Messung 2 ohne ISP-Werte und ohne Schalter."""
    import struct
    nan = float("nan")
    r = archive_rows_s16()
    isp = []
    for i in range(3):
        vals = [1.5 + i * 0.125, 1.0, 1.0, 2.25, 2, 1, 0, 0, 1, 1, 1, 33_333_333 - i, 400 + i, 2, 33_366_666, 0,
                10.0, 0, 0]
        if i == 1:
            vals[0:4] = [nan] * 4
            vals[16] = nan
        if i == 2:
            vals = [nan] * 19
        assert len(vals) == 19
        isp.append(struct.pack("<19d", *vals))
    r["morning_raw_signals"][0].update(isp_frames=b"".join(isp).hex(), diag_noise_reduction_off=1, diag_edge_off=0,
                                       diag_awb_fixed=1, diag_tonemap_linear=0, diag_shading_off=0,
                                       diag_awb_variant="matrix")
    r["morning_raw_signals"][1].update(isp_frames=None, diag_noise_reduction_off=0, diag_edge_off=0,
                                       diag_awb_fixed=0, diag_tonemap_linear=0, diag_shading_off=0,
                                       diag_awb_variant=None)
    return r


def archive_rows_s18():
    """Schema 18: die Zeilen von Schema 17 mit `runs.sport` (Lauf 1 gps und Lauf 7 treadmill: null) und vier
    abgeschlossenen Sporteinheiten (Laeufe 20 bis 23: rope, cycling, rowing, other) ohne Positionen, je mit einem
    Pulswert; Einheit 20 mit einer Pause-Taste-Luecke."""
    r = archive_rows_s17()
    t0 = 1792000000000000
    for row in r["runs"]:
        row["sport"] = None
    hr_id = max(h["id"] for h in r["raw_heart_rates"])
    gap_id = max(g["id"] for g in r["run_gaps"])
    for k, sport in enumerate(("rope", "cycling", "rowing", "other")):
        run_id, start = 20 + k, t0 + (2 + k) * 86_400_000_000
        r["runs"].append(dict(id=run_id, state="finished", started_at_us=start, ended_at_us=start + 1_800_000_000,
                              ended_utc_offset_s=3600, mode="sport", sport=sport))
        r["raw_heart_rates"].append(dict(id=hr_id + 1 + k, run_id=run_id, time_us=start + 1_000_000, source="ble",
                                         state="present", bpm=140 + k, contact="good"))
    r["run_gaps"].append(dict(id=gap_id + 1, run_id=20, kind="manual_pause", start_us=t0 + 2 * 86_400_000_000
                              + 600_000_000, end_us=t0 + 2 * 86_400_000_000 + 900_000_000))
    return r


def archive_rows_s20(bad_level=None):
    """Schema 20: die Zeilen von Schema 18 mit `computed_values.preprocessing_version` (Schema 19: Laufwerte mit
    einer synthetischen Kette, Tageswerte null) und `manual_trainings.leg_level`: die Trainings 1 (`other`) und
    2 (`run`) ohne Stufe, dazu Training 3 `strength_upper` ohne Stufe und die Trainings 4 bis 6
    `strength_legs` mit `light`, `moderate` und `hard`. [bad_level]: `legs_without` (Training 6 ohne Stufe)
    oder `other_with` (Training 1 mit Stufe `light`) fuer die Negativvektoren."""
    r = archive_rows_s18()
    for row in r["computed_values"]:
        row["preprocessing_version"] = "hr9.test" if row["run_id"] is not None else None
    for row in r["manual_trainings"]:
        row["leg_level"] = None
    for i, (kind, level) in enumerate((("strength_upper", None), ("strength_legs", "light"),
                                       ("strength_legs", "moderate"), ("strength_legs", "hard"))):
        r["manual_trainings"].append(dict(id=3 + i, day=f"2026-11-{10 + i:02d}", kind=kind, duration_s=1800 + 600 * i,
                                          rpe=4 + i, hc_id=None, leg_level=level))
    if bad_level == "legs_without":
        r["manual_trainings"][-1]["leg_level"] = None
    if bad_level == "other_with":
        r["manual_trainings"][0]["leg_level"] = "light"
    return r


def archive_rows_s21(bad_legs=False):
    """Schema 21: die Zeilen von Schema 20 und `morning_legs` mit den Stufen 1, 3 und 5, die letzte genau auf
    V2_TODAY. [bad_legs]: die mittlere Angabe mit Stufe 6 fuer den Negativvektor."""
    r = archive_rows_s20()
    r["morning_legs"] = [dict(day="2026-11-01", level=1), dict(day="2026-11-12", level=3),
                         dict(day=V2_TODAY, level=5)]
    if bad_legs:
        r["morning_legs"][1]["level"] = 6
    return r


def archive_rows_s22(bad_state=False):
    """Schema 22: die Zeilen von Schema 21; Training 2 (mit hc_id) automatisch uebernommen (`hc_auto` = 1),
    alle anderen 0; die Einheit 1 aus Health Connect mit RPE 6,5, Bereich `legs`, Stufe `moderate`, Stand
    `adopted_unseen` und Ortstag 2026-11-19; eine geplante Einheit am Tag nach heute. [bad_state]: Stand
    `adopted` (unbekannt) fuer den Negativvektor."""
    r = archive_rows_s21()
    for row in r["manual_trainings"]:
        row["hc_auto"] = 1 if row["hc_id"] is not None else 0
    for row in r["health_exercises"]:
        row.update(rpe=6.5, strength_area="legs", leg_level="moderate",
                   auto_state="adopted" if bad_state else "adopted_unseen", auto_day="2026-11-19")
    t = 1795000000000000
    r["health_planned_exercises"] = [
        dict(id=1, hc_id="hc-plan-1", origin="com.example.plan", day="2026-11-21", start_us=t,
             end_us=t + 3_600_000_000, offset_s=3600, has_explicit_time=1, exercise_type=70,
             strength_area="upper", leg_level=None, completed_hc_id=None),
    ]
    return r


def archive_plaintext(version=1, future_training=False, schema=None, reserved_row=False, bad_level=None,
                      bad_legs=False, bad_state=False):
    if schema == 22:
        r, sections = archive_rows_s22(bad_state), SECTIONS_S22
    elif schema == 21:
        r, sections = archive_rows_s21(bad_legs), SECTIONS_S21
    elif schema == 20:
        r, sections = archive_rows_s20(bad_level), SECTIONS_S20
    elif schema == 18:
        r, sections = archive_rows_s18(), SECTIONS_S18
    elif schema == 17:
        r, sections = archive_rows_s17(), SECTIONS_S17
    elif schema == 16:
        r, sections = archive_rows_s16(), SECTIONS_S16
    elif schema == 15:
        r, sections = archive_rows_s15(), SECTIONS_S15
    elif schema == 14:
        r, sections = archive_rows_s14(), SECTIONS_S14
    elif schema == 13:
        r, sections = archive_rows_s13(), SECTIONS_S13
    elif schema == 12:
        r, sections = archive_rows_s12(), SECTIONS_S12
    elif schema == 11:
        r, sections = archive_rows_s11(), SECTIONS_S11
    elif schema == 10:
        r, sections = archive_rows_s10(), SECTIONS_S10
        if reserved_row:  # Abschnitt 21 ist bis Schema 10 reserviert: eine Zeile ist beschaedigt
            r["active_warning"] = archive_rows_s11()["active_warning"]
    elif schema == 9:
        r, sections = archive_rows_s9(), SECTIONS_S9
    elif schema == 8:
        r, sections = archive_rows_s8(), SECTIONS_S8
    elif schema == 7:
        r, sections = archive_rows_s7(), SECTIONS_S7
    elif schema == 6:
        r, sections = archive_rows_s6(), SECTIONS_S6
    else:
        r = archive_rows_v2(future_training) if version == 2 else archive_rows()
        sections = SECTIONS_V2 if version == 2 else SECTIONS
    schema = schema or (5 if version == 2 else 4)
    lines = [{"type": "manifest", "format": version, "schema_version": schema, "created_at_us": 1793000000000000}]
    for s in sections:
        lines.append({"type": "section", "name": s})
        lines += [{"type": "row", "data": d} for d in r[s]]
    lines.append({"type": "end", "rows": {s: len(r[s]) for s in sections}})
    jl = b"".join(json.dumps(l, separators=(",", ":"), ensure_ascii=False,
                             allow_nan=False).encode("utf-8") + b"\n" for l in lines)
    return jl, gzip.compress(jl, compresslevel=9, mtime=0)


def selftest():
    """Prueft die Bibliothek gegen oeffentliche Referenzvektoren (RFC 9106 4.4, RFC 8439 2.8.2)."""
    tag = Argon2id(salt=b"\x02" * 16, length=32, iterations=3, lanes=4, memory_cost=32,
                   ad=b"\x04" * 12, secret=b"\x03" * 8).derive(b"\x01" * 32)
    assert tag.hex() == "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659", tag.hex()
    key = bytes(range(0x80, 0xA0))
    n = bytes.fromhex("070000004041424344454647")
    aad = bytes.fromhex("50515253c0c1c2c3c4c5c6c7")
    pt = (b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip "
          b"for the future, sunscreen would be it.")
    ct = ChaCha20Poly1305(key).encrypt(n, pt, aad)
    assert ct[-16:].hex() == "1ae10b594f09e26a7e902ecbd0600691", ct[-16:].hex()


def main():
    selftest()
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    out = ap.parse_args().out
    os.makedirs(out, exist_ok=True)

    jl, gz = archive_plaintext()
    jl2, gz2 = archive_plaintext(2)
    jl6, gz6 = archive_plaintext(2, schema=6)
    jl7, gz7 = archive_plaintext(2, schema=7)
    jl8, gz8 = archive_plaintext(2, schema=8)
    jl9, gz9 = archive_plaintext(2, schema=9)
    jl10, gz10 = archive_plaintext(2, schema=10)
    jl11, gz11 = archive_plaintext(2, schema=11)
    jl12, gz12 = archive_plaintext(2, schema=12)
    jl13, gz13 = archive_plaintext(2, schema=13)
    jl14, gz14 = archive_plaintext(2, schema=14)
    jl15, gz15 = archive_plaintext(2, schema=15)
    jl16, gz16 = archive_plaintext(2, schema=16)
    jl17, gz17 = archive_plaintext(2, schema=17)
    jl18, gz18 = archive_plaintext(2, schema=18)
    jl20, gz20 = archive_plaintext(2, schema=20)
    _, gz20_legs_without = archive_plaintext(2, schema=20, bad_level="legs_without")
    _, gz20_other_with = archive_plaintext(2, schema=20, bad_level="other_with")
    jl21, gz21 = archive_plaintext(2, schema=21)
    _, gz21_level_6 = archive_plaintext(2, schema=21, bad_legs=True)
    jl22, gz22 = archive_plaintext(2, schema=22)
    _, gz22_state = archive_plaintext(2, schema=22, bad_state=True)
    _, gz2_future = archive_plaintext(2, future_training=True)
    _, gz10_warn = archive_plaintext(2, schema=10, reserved_row=True)
    # (name, passwort, salz, klartext)
    pw_uni = "Pässwörd-ünïcode-€-123"
    pw_nfd = unicodedata.normalize("NFD", "Äé-nicht-normalisiert-ok")
    cases = [
        ("empty", "correct horse battery staple", bytes(range(16)), b""),
        ("short", pw_uni, bytes(range(16, 32)), b"Hallo Archiv"),
        ("exact_65536", "synthetisches-Passwort-0003", bytes([0xA5] * 16), stream("v3", 65536)),
        ("exact_65537", pw_nfd, bytes([0x5A] * 16), stream("v4", 65537)),
        ("multi_150k", "synthetisches-Passwort-0005", bytes(range(100, 116)), stream("v5", 150 * 1024)),
        ("exact_131072", "", bytes([0xFF] * 16), stream("v6", 131072)),
        ("archive_small", "archiv-test-passwort-15+", bytes(range(200, 216)), gz),
        ("archive_v2", "archiv-test-passwort-v2+", bytes(range(216, 232)), gz2),
        ("archive_v2_s6", "archiv-test-passwort-s6+", bytes(range(232, 248)), gz6),
        ("archive_v2_s7", "archiv-test-passwort-s7+", bytes(range(248, 256)) + bytes(range(8)), gz7),
        ("archive_v2_s8", "archiv-test-passwort-s8+", bytes(range(8, 24)), gz8),
        ("archive_v2_s9", "archiv-test-passwort-s9+", bytes(range(24, 40)), gz9),
        ("archive_v2_s10", "archiv-test-passwort-s10+", bytes(range(40, 56)), gz10),
        ("archive_v2_s11", "archiv-test-passwort-s11+", bytes(range(56, 72)), gz11),
        ("archive_v2_s12", "archiv-test-passwort-s12+", bytes(range(88, 104)), gz12),
        ("archive_v2_s13", "archiv-test-passwort-s13+", bytes(range(120, 136)), gz13),
        ("archive_v2_s14", "archiv-test-passwort-s14+", bytes(range(136, 152)), gz14),
        ("archive_v2_s15", "archiv-test-passwort-s15+", bytes(range(152, 168)), gz15),
        ("archive_v2_s16", "archiv-test-passwort-s16+", bytes(range(168, 184)), gz16),
        ("archive_v2_s17", "archiv-test-passwort-s17+", bytes(range(184, 200)), gz17),
        ("archive_v2_s18", "archiv-test-passwort-s18+", bytes([0x18] * 16), gz18),
        ("archive_v2_s20", "archiv-test-passwort-s20+", bytes([0x20] * 16), gz20),
        ("archive_v2_s21", "archiv-test-passwort-s21+", bytes([0x21] * 16), gz21),
        ("archive_v2_s22", "archiv-test-passwort-s22+", bytes([0x22] * 16), gz22),
    ]
    # Format 2 mit einem Training nach heute (V2_TODAY): Negativvektor "corrupt", Quelle von neg_v2_*.
    v2_future = ("v2_future_training_src", "archiv-test-passwort-v2+", bytes(range(216, 232)), gz2_future)
    s10_warn = ("s10_warning_row_src", "archiv-test-passwort-s10w+", bytes(range(72, 88)), gz10_warn)
    manifest = []
    for name, pw, salt, pt in cases:
        key = derive(pw.encode("utf-8"), salt)
        ver = 2 if name in ("archive_v2", "archive_v2_s6", "archive_v2_s7", "archive_v2_s8", "archive_v2_s9", "archive_v2_s10", "archive_v2_s11", "archive_v2_s12", "archive_v2_s13", "archive_v2_s14", "archive_v2_s15", "archive_v2_s16", "archive_v2_s17", "archive_v2_s18", "archive_v2_s20", "archive_v2_s21", "archive_v2_s22") else 1
        h, cts = encrypt(pt, salt, key, ver)
        fname = f"{name}.runarchv"
        open(os.path.join(out, fname), "wb").write(h + b"".join(cts))
        open(os.path.join(out, f"{name}.plain"), "wb").write(pt)
        manifest.append(dict(
            name=name, file=fname, plaintext_file=f"{name}.plain",
            password=pw, password_utf8_hex=pw.encode("utf-8").hex(),
            salt_hex=salt.hex(), key_hex=key.hex(), header_hex=h.hex(),
            plaintext_len=len(pt), plaintext_sha256=hashlib.sha256(pt).hexdigest(),
            chunk_count=len(cts), file_len=len(h) + sum(map(len, cts)),
            expect="ok", format=ver))
        if name == "archive_v2":
            open(os.path.join(out, "archive_v2.jsonl"), "wb").write(jl2)
            manifest[-1]["jsonl_file"] = "archive_v2.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl2).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_v2()[s]) for s in SECTIONS_V2}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s6":
            open(os.path.join(out, "archive_v2_s6.jsonl"), "wb").write(jl6)
            manifest[-1]["jsonl_file"] = "archive_v2_s6.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl6).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s6()[s]) for s in SECTIONS_S6}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s7":
            open(os.path.join(out, "archive_v2_s7.jsonl"), "wb").write(jl7)
            manifest[-1]["jsonl_file"] = "archive_v2_s7.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl7).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s7()[s]) for s in SECTIONS_S7}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s8":
            open(os.path.join(out, "archive_v2_s8.jsonl"), "wb").write(jl8)
            manifest[-1]["jsonl_file"] = "archive_v2_s8.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl8).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s8()[s]) for s in SECTIONS_S8}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s9":
            open(os.path.join(out, "archive_v2_s9.jsonl"), "wb").write(jl9)
            manifest[-1]["jsonl_file"] = "archive_v2_s9.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl9).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s9()[s]) for s in SECTIONS_S9}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s10":
            open(os.path.join(out, "archive_v2_s10.jsonl"), "wb").write(jl10)
            manifest[-1]["jsonl_file"] = "archive_v2_s10.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl10).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s10()[s]) for s in SECTIONS_S10}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s11":
            open(os.path.join(out, "archive_v2_s11.jsonl"), "wb").write(jl11)
            manifest[-1]["jsonl_file"] = "archive_v2_s11.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl11).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s11()[s]) for s in SECTIONS_S11}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s12":
            open(os.path.join(out, "archive_v2_s12.jsonl"), "wb").write(jl12)
            manifest[-1]["jsonl_file"] = "archive_v2_s12.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl12).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s12()[s]) for s in SECTIONS_S12}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s13":
            open(os.path.join(out, "archive_v2_s13.jsonl"), "wb").write(jl13)
            manifest[-1]["jsonl_file"] = "archive_v2_s13.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl13).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s13()[s]) for s in SECTIONS_S13}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s14":
            open(os.path.join(out, "archive_v2_s14.jsonl"), "wb").write(jl14)
            manifest[-1]["jsonl_file"] = "archive_v2_s14.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl14).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s14()[s]) for s in SECTIONS_S14}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s15":
            open(os.path.join(out, "archive_v2_s15.jsonl"), "wb").write(jl15)
            manifest[-1]["jsonl_file"] = "archive_v2_s15.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl15).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s15()[s]) for s in SECTIONS_S15}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s16":
            open(os.path.join(out, "archive_v2_s16.jsonl"), "wb").write(jl16)
            manifest[-1]["jsonl_file"] = "archive_v2_s16.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl16).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s16()[s]) for s in SECTIONS_S16}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s17":
            open(os.path.join(out, "archive_v2_s17.jsonl"), "wb").write(jl17)
            manifest[-1]["jsonl_file"] = "archive_v2_s17.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl17).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s17()[s]) for s in SECTIONS_S17}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s18":
            open(os.path.join(out, "archive_v2_s18.jsonl"), "wb").write(jl18)
            manifest[-1]["jsonl_file"] = "archive_v2_s18.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl18).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s18()[s]) for s in SECTIONS_S18}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s20":
            open(os.path.join(out, "archive_v2_s20.jsonl"), "wb").write(jl20)
            manifest[-1]["jsonl_file"] = "archive_v2_s20.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl20).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s20()[s]) for s in SECTIONS_S20}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s21":
            open(os.path.join(out, "archive_v2_s21.jsonl"), "wb").write(jl21)
            manifest[-1]["jsonl_file"] = "archive_v2_s21.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl21).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s21()[s]) for s in SECTIONS_S21}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_v2_s22":
            open(os.path.join(out, "archive_v2_s22.jsonl"), "wb").write(jl22)
            manifest[-1]["jsonl_file"] = "archive_v2_s22.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl22).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows_s22()[s]) for s in SECTIONS_S22}
            manifest[-1]["today"] = V2_TODAY
        if name == "archive_small":
            open(os.path.join(out, "archive_small.jsonl"), "wb").write(jl)
            manifest[-1]["jsonl_file"] = "archive_small.jsonl"
            manifest[-1]["jsonl_sha256"] = hashlib.sha256(jl).hexdigest()
            manifest[-1]["row_counts"] = {s: len(archive_rows()[s]) for s in SECTIONS}

    # Negativvektoren, abgeleitet aus multi_150k (3 Stuecke) und exact_65536.
    def raw(n): return open(os.path.join(out, f"{n}.runarchv"), "rb").read()
    m150, m64 = raw("multi_150k"), raw("exact_65536")
    full = 36 + 65552
    neg = [
        ("neg_truncate_at_boundary", m150[:full + 65552], "corrupt", "multi_150k", "Abschneiden an der zweiten Stueckgrenze (Stueck 1 mit Flag 0 gelesen als letztes)"),
        ("neg_truncate_after_first_chunk", m150[:full], "wrong_password_or_start_damaged", "multi_150k", "Abschneiden nach dem ersten Stueck: das erste Stueck scheitert (Fehlertabelle Zeile 1; Zeile 2 sagt scheinbar damaged)"),
        ("neg_append_byte", m150 + b"\x00", "corrupt", "multi_150k", "Byte angehaengt"),
        ("neg_swap_chunks", m150[:36] + m150[full:full + 65552] + m150[36:full] + m150[full + 65552:], "wrong_password_or_start_damaged", "multi_150k", "Stueck 0 und 1 vertauscht (Stueck 0 scheitert)"),
        ("neg_flip_late_byte", m150[:-1] + bytes([m150[-1] ^ 1]), "corrupt", "multi_150k", "Bit im letzten Stueck"),
        ("neg_flip_first_byte", m150[:40] + bytes([m150[40] ^ 1]) + m150[41:], "wrong_password_or_start_damaged", "multi_150k", "Bit im ersten Stueck"),
        ("neg_header_only", m150[:36], "wrong_password_or_start_damaged", "multi_150k", "Datei endet nach Kopf"),
        ("neg_extra_empty_last", None, "corrupt", "exact_65536", "volles Stueck als nicht-letztes + leeres letztes Stueck (Zaehler>0)"),
        ("neg_full_chunk_flagged_not_last", None, "wrong_password_or_start_damaged", "exact_65536", "einziges volles Stueck mit Flag 0 geschrieben: erstes Stueck scheitert"),
        ("neg_version_3", m64[:8] + b"\x00\x03" + m64[10:], "unknown_version", "exact_65536", "Formatversion 3"),
        ("neg_memory_1024", m64[:10] + struct.pack(">I", 1024) + m64[14:], "unsupported_parameters", "exact_65536", "Speicher 1024 KiB (kein Schluessel abgeleitet)"),
        ("neg_bad_magic", b"RUNARCHX" + m64[8:], "not_an_archive", "exact_65536", "Magic falsch"),
        ("neg_short_header", m64[:20], "corrupt", "exact_65536", "20 Byte (Magic+Version ok)"),
    ]
    c = {n: (pw, salt, pt) for n, pw, salt, pt in cases}
    pw, salt, pt = c["exact_65536"]
    key = derive(pw.encode(), salt)
    h = header(salt); aead = ChaCha20Poly1305(key)
    ct0 = aead.encrypt(nonce(0, False), pt, h)
    ct1 = aead.encrypt(nonce(1, True), b"", h)
    ctx = aead.encrypt(nonce(0, False), pt, h)  # Flag 0 am einzigen Stueck
    # Format 2, Training am Tag nach V2_TODAY: sonst gueltig, vollstaendig verschluesselt.
    _, fsalt, fpt = v2_future[1:]
    fkey = derive(v2_future[1].encode(), fsalt)
    fh, fcts = encrypt(fpt, fsalt, fkey, 2)
    neg.append(("neg_v2_training_after_today", fh + b"".join(fcts), "corrupt", "archive_v2",
                f"Format 2, manual_trainings mit Tag nach heute ({V2_TODAY}): Archiv abgelehnt"))
    # Schema 10 mit einer Zeile in Abschnitt 21 (erst ab Schema 11 erlaubt): Rahmen gueltig, Inhalt abgelehnt.
    wh, wcts = encrypt(s10_warn[3], s10_warn[2], derive(s10_warn[1].encode(), s10_warn[2]), 2)
    neg.append(("neg_s10_active_warning_row", wh + b"".join(wcts), "corrupt", "archive_v2_s10",
                "Schema 10, Abschnitt 21 active_warning mit einer Zeile (erst ab Schema 11): Archiv abgelehnt"))
    # Schema 20 mit einer Stufe, die nicht zur Art passt: Rahmen gueltig, Inhalt abgelehnt (Vertrag 4.3).
    s20pw, s20salt = "archiv-test-passwort-s20+", bytes([0x20] * 16)
    s20key = derive(s20pw.encode(), s20salt)
    for n, gzb, note in (
            ("neg_s20_legs_without_level", gz20_legs_without,
             "Schema 20, manual_trainings strength_legs ohne leg_level: Archiv abgelehnt"),
            ("neg_s20_other_with_level", gz20_other_with,
             "Schema 20, manual_trainings other mit leg_level: Archiv abgelehnt")):
        bh, bcts = encrypt(gzb, s20salt, s20key, 2)
        neg.append((n, bh + b"".join(bcts), "corrupt", "archive_v2_s20", note))
    # Schema 21 mit Stufe 6 in `morning_legs`: Rahmen gueltig, Inhalt abgelehnt (Vertrag 4.3, Abschnitt 35).
    s21pw, s21salt = "archiv-test-passwort-s21+", bytes([0x21] * 16)
    lh, lcts = encrypt(gz21_level_6, s21salt, derive(s21pw.encode(), s21salt), 2)
    neg.append(("neg_s21_legs_level_6", lh + b"".join(lcts), "corrupt", "archive_v2_s21",
                "Schema 21, morning_legs mit level 6: Archiv abgelehnt"))
    # Schema 22 mit unbekanntem Stand in `health_exercises`: Rahmen gueltig, Inhalt abgelehnt (Vertrag 4.3).
    s22pw, s22salt = "archiv-test-passwort-s22+", bytes([0x22] * 16)
    sh, scts = encrypt(gz22_state, s22salt, derive(s22pw.encode(), s22salt), 2)
    neg.append(("neg_s22_auto_state_unknown", sh + b"".join(scts), "corrupt", "archive_v2_s22",
                "Schema 22, health_exercises mit auto_state adopted: Archiv abgelehnt"))
    for n, data, err, base, note in neg:
        if n == "neg_extra_empty_last": data = h + ct0 + ct1
        if n == "neg_full_chunk_flagged_not_last": data = h + ctx
        open(os.path.join(out, f"{n}.runarchv"), "wb").write(data)
        b = next(x for x in manifest if x["name"] == base)
        manifest.append(dict(name=n, file=f"{n}.runarchv", password=b["password"],
                             salt_hex=b["salt_hex"], key_hex=b["key_hex"], expect=err, note=note,
                             file_len=len(data)))
        if n == "neg_s10_active_warning_row":
            manifest[-1].update(layer="content", today=V2_TODAY,
                                password=s10_warn[1], salt_hex=s10_warn[2].hex(),
                                key_hex=derive(s10_warn[1].encode(), s10_warn[2]).hex())
        if n.startswith(("neg_s20_", "neg_s21_", "neg_s22_")):  # Rahmen und Kryptografie gueltig, Inhalt abgelehnt
            manifest[-1].update(layer="content", today=V2_TODAY)
        if n == "neg_v2_training_after_today":  # Rahmen und Kryptografie gueltig, Inhalt abgelehnt
            manifest[-1].update(layer="content", today=V2_TODAY)
    json.dump(dict(contract="docs/contracts/archive.md", generator="tool/archive_vectors/make_vectors.py",
                   vectors=manifest), open(os.path.join(out, "vectors.json"), "w"), indent=2, ensure_ascii=False)
    open(os.path.join(out, "vectors.json"), "a").write("\n")


if __name__ == "__main__":
    main()
