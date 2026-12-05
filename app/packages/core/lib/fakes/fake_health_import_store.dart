import '../ports/health_import.dart';
import '../ports/storage_health.dart';
import '../src/health/health_exercise_store.dart';

/// Speicher im Arbeitsspeicher für Tests: je Art nach Health-Connect-ID, gleiche
/// ID überschreibt.
class FakeHealthImportStore implements HealthImportStore {
  final Map<HealthDataKind, Map<String, HealthRecord>> _byKind = {};
  final Map<String, List<HealthHeartRateSample>> _heartRates = {};
  final Map<String, StrengthClass> _strength = {};
  final Map<String, (HealthAutoState?, DateTime?)> _auto = {};
  final Map<String, HealthPlannedExercise> _planned = {};

  /// Wie oft ein Upsert aufgerufen wurde (Tests).
  int upsertCalls = 0;

  List<HealthRecord> records(HealthDataKind kind) =>
      List.unmodifiable((_byKind[kind] ?? const {}).values);

  @override
  Future<List<HealthHeartRateSample>> exerciseHeartRate(String hcId) async =>
      List.unmodifiable(_heartRates[hcId] ?? const []);

  @override
  Future<List<HealthRecord>> values(
    HealthDataKind kind,
    DateTime from,
    DateTime to,
  ) async {
    final out = [
      for (final r in records(kind))
        if (!r.start.isBefore(from) && r.start.isBefore(to)) r,
    ];
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  @override
  Future<List<HealthRecord>> sleepSessions(DateTime from, DateTime to) async {
    final out = [
      for (final r in records(HealthDataKind.sleep))
        if (r.start.isBefore(to) && r.end.isAfter(from)) r,
    ];
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  @override
  Future<List<StoredHealthExercise>> exercises(
    DateTime from,
    DateTime to,
  ) async {
    final out = [
      for (final r in records(HealthDataKind.exercise))
        if (r.start.isBefore(to) && r.end.isAfter(from))
          StoredHealthExercise(
            record: r,
            strength: _strength[r.id],
            autoState: _auto[r.id]?.$1,
            autoDay: _auto[r.id]?.$2,
          ),
    ];
    out.sort((a, b) => a.record.start.compareTo(b.record.start));
    return out;
  }

  void _put(List<HealthRecord> records) {
    upsertCalls++;
    for (final r in records) {
      (_byKind[r.kind] ??= {})[r.id] = r;
    }
  }

  @override
  Future<void> upsertSleep(List<HealthRecord> records) async => _put(records);

  @override
  Future<void> upsertValues(List<HealthRecord> records) async => _put(records);

  /// Wie der Speicher: Titel, Notiz und Übungsabschnitte fallen weg.
  @override
  Future<void> upsertExercises(
    List<HealthRecord> records, {
    Map<String, StrengthClass> strength = const {},
  }) async {
    _put([
      for (final r in records)
        HealthRecord(
          kind: r.kind,
          id: r.id,
          origin: r.origin,
          start: r.start,
          end: r.end,
          offsetSeconds: r.offsetSeconds,
          exerciseType: r.exerciseType,
          rpe: r.rpe,
        ),
    ]);
    for (final r in records) {
      final s = strength[r.id];
      if (s == null) {
        _strength.remove(r.id);
      } else {
        _strength[r.id] = s;
      }
    }
  }

  @override
  Future<bool> setExerciseAuto(
    String hcId, {
    required HealthAutoState? state,
    required DateTime? day,
  }) async {
    if (!(_byKind[HealthDataKind.exercise]?.containsKey(hcId) ?? false)) {
      return false;
    }
    _auto[hcId] = (
      state,
      day == null ? null : DateTime.utc(day.year, day.month, day.day),
    );
    return true;
  }

  @override
  Future<void> replacePlannedExercises(
    DateTime from,
    DateTime to, {
    required DateTime fromDay,
    required List<HealthPlannedExercise> planned,
  }) async {
    final first = DateTime.utc(fromDay.year, fromDay.month, fromDay.day);
    final keep = {for (final p in planned) p.id};
    _planned.removeWhere(
      (id, p) =>
          p.day.isBefore(first) ||
          (!keep.contains(id) &&
              !p.start.isBefore(from) &&
              p.start.isBefore(to)),
    );
    for (final p in planned) {
      _planned[p.id] = p;
    }
  }

  @override
  Future<List<HealthPlannedExercise>> plannedExercises(
    DateTime from,
    DateTime to,
  ) async {
    final out = [
      for (final p in _planned.values)
        if (!p.start.isBefore(from) && p.start.isBefore(to)) p,
    ];
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  @override
  Future<void> deletePlannedExercises() async => _planned.clear();

  @override
  Future<int> countPlannedExercises() async => _planned.length;

  @override
  Future<bool> replaceExerciseHeartRate(
    String exerciseHcId,
    List<HealthHeartRateSample> samples,
  ) async {
    if (!(_byKind[HealthDataKind.exercise]?.containsKey(exerciseHcId) ??
        false)) {
      return false;
    }
    _heartRates[exerciseHcId] = List.of(samples);
    return true;
  }

  @override
  Future<int> count(HealthDataKind kind) async {
    if (kind == HealthDataKind.plannedExercise) return _planned.length;
    if (kind == HealthDataKind.heartRate) {
      return _heartRates.values.fold<int>(0, (a, l) => a + l.length);
    }
    return _byKind[kind]?.length ?? 0;
  }

  /// „Alles löschen“: alle Arten und die geplanten Einheiten.
  void clear() {
    _byKind.clear();
    _heartRates.clear();
    _strength.clear();
    _auto.clear();
    _planned.clear();
  }

  @override
  Future<void> deleteKind(HealthDataKind kind) async {
    if (kind == HealthDataKind.plannedExercise) {
      _planned.clear();
      return;
    }
    if (kind == HealthDataKind.heartRate) {
      _heartRates.clear();
      return;
    }
    _byKind.remove(kind);
    if (kind == HealthDataKind.exercise) {
      _heartRates.clear();
      _strength.clear();
      _auto.clear();
    }
  }
}
