import 'fake_health_import_store.dart';
import '../src/fitness/vo2max_long_term.dart';
import '../src/recalculation/run_analysis.dart';
import '../src/preprocessing/measurement.dart';
import '../ports/storage.dart';
import '../ports/storage_consents.dart';
import '../ports/storage_derived.dart';
import '../ports/storage_devices.dart';
import '../ports/storage_plan.dart';
import '../ports/storage_prediction.dart';
import '../ports/storage_morning.dart';
import '../ports/storage_warning.dart';
import '../src/goals/training_goal.dart';
import '../src/plan/plan_unit.dart';
import '../ports/storage_profile.dart';
import '../ports/storage_raw.dart';
import '../ports/storage_runs.dart';
import '../src/recording/treadmill.dart';
import '../ports/storage_values.dart';
import '../src/subjective/leg_feeling.dart';
import '../src/subjective/manual_training.dart';
import '../src/subjective/run_subjective.dart';

/// Inhalt der Fake-"Datei". Liegt im [FakeStorage] und überlebt Sitzungen.
class FakeStorageData {
  /// Importierte Gesundheitsdaten (WP32).
  final health = FakeHealthImportStore();

  /// Wie oft die Übersichten aller Läufe gelesen wurden
  /// (`preprocessing.readOverviews`); für Tests ohne doppeltes Lesen.
  int overviewReads = 0;

  int nextRunId = 1;
  int nextGapId = 1;
  int nextTrainingId = 1;
  final nextRawId = {for (final c in RawChannel.values) c: 1};

  final runs = <int, StoredRun>{};
  final laps = <int, List<StoredLap>>{};
  final gaps = <int, List<StoredGap>>{};

  /// Je Lauf und Kanal Zeilen mit Wert (typisiert) oder ohne ([RawUnavailable]).
  final raw = <int, Map<RawChannel, List<StoredRaw<RawSample>>>>{};
  final rrPackets = <int, List<StoredRrPacket>>{};
  int nextRrId = 1;
  final beltSettings = <int, List<StoredBeltSetting>>{};
  int nextTreadmillId = 1;
  final preprocessing = <int, StoredPreprocessing>{};
  final sections = <int, List<RatedSection>>{};
  final values = <ValueOwner, Map<String, ValuePair>>{};
  final subjective = <int, StoredRunSubjective>{};

  /// Morgenfrage „Beine“ (FR-0225): Schlüssel ist der Tag (UTC-Mitternacht).
  final legFeelings = <DateTime, LegFeeling>{};

  /// `true`: Lesen einer Angabe der Morgenfrage „Beine“ scheitert.
  bool legFeelingReadsFail = false;
  final manualTrainings = <int, ManualTraining>{};

  ProfileRecord profile = const ProfileRecord();
  final settings = <String, String>{};
  final devices = <KnownDevice>[];
  final consents = <String, ConsentState>{};
  final references = <StoredReference>[];
  final rejectedSuggestions = <int>{};
  int nextReferenceId = 1;
  TrainingGoal? goal;

  /// Aktives Warnsignal (`active_warning`): kein Fremdschlüssel, übersteht
  /// [deleteRun]; nur [deleteAll] löscht es.
  WarningSignal? warning;

  /// Morgenmessungen und ihre Gurt-RR-Pakete (`morning_measurements`,
  /// `morning_rr_packets`): gehören keinem Lauf, nur [deleteAll] löscht sie.
  final morning = <int, MorningMeasurement>{};
  final morningPackets = <int, List<StoredRrPacket>>{};
  final morningRaw = <int, MorningRawSignal>{};
  int nextMorningId = 1;
  int nextMorningPacketId = 1;

  /// Plan-Fassungen und -Einheiten nach Kennung (wie `plans`, `plan_units`).
  /// Die Einheit trägt Methode und Version ihrer Fassung erst beim Lesen.
  final planVersions = <int, PlanVersionRecord>{};
  final planUnits = <int, PlanUnit>{};
  final planUnitPlan = <int, int>{};
  int nextPlanId = 1;
  int nextPlanUnitId = 1;

  /// Fehlereinspeisung für Tests: Ist sie gesetzt, wirft
  /// `PlanRepository.assignRun` eine [StorageException] ([StorageFailure.failed])
  /// und schreibt nichts. Standard: aus.
  bool failAssignRun = false;

  /// Fehlereinspeisung für Tests: Die nächsten so vielen Aufrufe von
  /// `PlanRepository.writeVersion` lehnen ab ([StorageFailure.rejected]), als
  /// hätte sich der Plan seit dem Lesen geändert, und schreiben nichts.
  int rejectPlanWrites = 0;

  /// Zählt jede abgelehnte Planfassung (eingespeist oder wegen geändertem
  /// Lesestand) – eine still verworfene Fassung wird so sichtbar.
  int rejectedPlanWrites = 0;

  /// Verzögerung für Tests: Ist sie gesetzt, wartet
  /// `PlanRepository.writeVersion` vor seiner Prüfung darauf – so liegt
  /// zwischen dem Lesen eines Aufrufers und seinem Schreiben Zeit, in der ein
  /// anderer Aufrufer ohne gemeinsame Reihe den alten Stand lesen könnte.
  Future<void> Function()? beforePlanWrite;

  /// Wie [beforePlanWrite] für `PlanRepository.assignRun`: wartet vor der
  /// Prüfung des erwarteten Laufs darauf (etwa auf eine Zuordnung eines
  /// anderen Schreibers außerhalb der Reihe).
  Future<void> Function()? beforeAssignRun;

  /// Zählt jede geschriebene Zuordnung (`assignRun` mit Ergebnis
  /// [PlanAssignResult.assigned]).
  int planAssignWrites = 0;

  /// `ON DELETE CASCADE` vom Ziel: Fassungen und Einheiten.
  void deleteGoal() {
    goal = null;
    planVersions.clear();
    planUnits.clear();
    planUnitPlan.clear();
  }

  void requireRun(int runId) {
    if (!runs.containsKey(runId)) {
      throw const StorageException(StorageFailure.notFound);
    }
  }

  /// Kaskade wie `ON DELETE CASCADE`: alles unter dem Lauf. Dazu Tageswerte,
  /// deren Datenzeitraum den Lauf überlappt oder unbekannt ist (Einstellungen
  /// und Profil bleiben). Der Lauf muss existieren.
  void deleteRun(int runId) {
    final run = runs[runId]!;
    final start = run.startedAt.microsecondsSinceEpoch;
    // Ohne Ende (aktiv oder pausiert) reicht der Lauf unbegrenzt weit.
    final end = run.endedAt?.microsecondsSinceEpoch;
    for (final owner in values.keys.toList()) {
      if (owner.day == null) continue;
      final pairs = values[owner]!;
      pairs.removeWhere(
        (_, p) =>
            _overlaps(p.original, start, end) ||
            _overlaps(p.current, start, end) ||
            _narrowLongTerm(p.original, start) ||
            _narrowLongTerm(p.current, start),
      );
    }
    values.removeWhere((o, pairs) => o.day != null && pairs.isEmpty);
    runs.remove(runId);
    laps.remove(runId);
    gaps.remove(runId);
    raw.remove(runId);
    rrPackets.remove(runId);
    beltSettings.remove(runId);
    preprocessing.remove(runId);
    sections.remove(runId);
    subjective.remove(runId);
    values.remove(ValueOwner.run(runId));
    references.removeWhere((r) => r.reference.runId == '$runId');
    rejectedSuggestions.remove(runId);
    // `ON DELETE SET NULL`: Die Einheit bleibt, die Zuordnung endet.
    for (final id in planUnits.keys.toList()) {
      if (planUnits[id]!.runId == runId) {
        planUnits[id] = planUnits[id]!.copyWith(clearRun: true);
      }
    }
  }

  static bool _overlaps(ComputedValue v, int runStart, int? runEnd) {
    final from = (v.dataFrom ?? v.dataTo)?.microsecondsSinceEpoch;
    final to = (v.dataTo ?? v.dataFrom)?.microsecondsSinceEpoch;
    // Unbekannter Zeitraum: sicher löschen, WP09 berechnet neu.
    if (from == null || to == null) return true;
    return from <= (runEnd ?? to) && to >= runStart;
  }

  /// Langzeitwert einer Version vor [vo2maxLongTermFullRangeVersion]: Sein
  /// Zeitraum nennt nur die Läufe im Fenster, früher Läufe stecken über die
  /// Glättung trotzdem darin. Er geht weg, wenn sein Zeitraum nach dem Beginn
  /// des Laufs endet.
  static bool _narrowLongTerm(ComputedValue v, int runStart) {
    if (v.key != vo2maxLongTermValueKey ||
        v.method != vo2maxLongTermMethod ||
        v.methodVersion >= vo2maxLongTermFullRangeVersion) {
      return false;
    }
    final to = (v.dataTo ?? v.dataFrom)?.microsecondsSinceEpoch;
    return to == null || to >= runStart;
  }

  /// Alles, auch die Zähler (wie `sqlite_sequence` in der Datenbank).
  void deleteAll() {
    nextRunId = 1;
    nextGapId = 1;
    nextTrainingId = 1;
    for (final c in RawChannel.values) {
      nextRawId[c] = 1;
    }
    runs.clear();
    laps.clear();
    gaps.clear();
    raw.clear();
    rrPackets.clear();
    nextRrId = 1;
    beltSettings.clear();
    nextTreadmillId = 1;
    preprocessing.clear();
    sections.clear();
    values.clear();
    subjective.clear();
    legFeelings.clear();
    manualTrainings.clear();
    health.clear();
    profile = const ProfileRecord();
    settings.clear();
    devices.clear();
    consents.clear();
    references.clear();
    rejectedSuggestions.clear();
    nextReferenceId = 1;
    nextPlanId = 1;
    nextPlanUnitId = 1;
    deleteGoal();
    warning = null;
    morning.clear();
    morningPackets.clear();
    morningRaw.clear();
    nextMorningId = 1;
    nextMorningPacketId = 1;
  }
}
