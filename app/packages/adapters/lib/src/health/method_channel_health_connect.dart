import 'package:flutter/services.dart';

import 'health_connect_port.dart';

/// Kanalname zu `HealthConnectChannel.kt`; dieselbe Zeichenkette steht dort.
const String healthChannelName = 'ramuri/health';

/// [HealthConnectPort] über den Kanal `ramuri/health` (ADR-0007). Keine Logik, nur Umwandlung; nichts davon geht in
/// ein Log. Ein fehlender Kanal (kein Android) heißt „nicht verfügbar“.
class MethodChannelHealthConnect implements HealthConnectPort {
  MethodChannelHealthConnect({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(healthChannelName);

  final MethodChannel _channel;

  @override
  Future<HealthSdkStatus> sdkStatus() async {
    try {
      return switch (await _channel.invokeMethod<String>('sdkStatus')) {
        'available' => HealthSdkStatus.available,
        'update_required' => HealthSdkStatus.updateRequired,
        _ => HealthSdkStatus.unavailable,
      };
    } on PlatformException {
      return HealthSdkStatus.unavailable;
    } on MissingPluginException {
      return HealthSdkStatus.unavailable;
    }
  }

  @override
  Future<Set<HealthDataKind>> grantedKinds() async =>
      _kinds(await _call<List<Object?>>('grantedKinds'));

  /// Fehlt die Methode im nativen Teil (älterer Stand) oder scheitert sie, gelten die sechs bisherigen Arten: Geplante
  /// Einheiten gibt es nur, wenn der native Teil sie ausdrücklich meldet.
  @override
  Future<Set<HealthDataKind>> supportedKinds() async {
    try {
      return _kinds(await _call<List<Object?>>('supportedKinds'));
    } on HealthReadException {
      return {...HealthDataKind.values}..remove(HealthDataKind.plannedExercise);
    }
  }

  @override
  Future<Set<HealthDataKind>> requestPermissions(
    Set<HealthDataKind> kinds,
  ) async => _kinds(
    await _call<List<Object?>>('requestPermissions', {
      'kinds': [for (final k in kinds) k.key],
    }),
  );

  @override
  Future<bool> openInstall() async {
    try {
      return await _channel.invokeMethod<bool>('openInstall') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  }) async {
    final raw = await _call<Map<Object?, Object?>>('readPage', {
      'kind': kind.key,
      'fromMs': from.toUtc().millisecondsSinceEpoch,
      'toMs': to.toUtc().millisecondsSinceEpoch,
      'pageToken': pageToken,
      'pageSize': pageSize,
    });
    final records = raw['records'];
    if (records is! List) {
      throw const HealthReadException(HealthReadError.other);
    }
    final next = raw['nextToken'];
    final List<HealthRecord> parsed;
    try {
      parsed = [
        for (final r in records) _record(kind, r as Map<Object?, Object?>),
      ];
    } catch (_) {
      // Fehlende ID, Quelle oder Zeit, falscher Typ: kein TypeError nach
      // oben, und nie der Inhalt in die Meldung.
      throw const HealthReadException(HealthReadError.other);
    }
    return HealthPage(parsed, next is String && next.isNotEmpty ? next : null);
  }

  Future<T> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      final v = await _channel.invokeMethod<T>(method, args);
      if (v == null) throw const HealthReadException(HealthReadError.other);
      return v;
    } on PlatformException catch (e) {
      throw HealthReadException(switch (e.code) {
        'permission_missing' => HealthReadError.permissionMissing,
        'bad_arguments' => HealthReadError.badArguments,
        'rate_limited' => HealthReadError.rateLimited,
        'unavailable' => HealthReadError.unavailable,
        'busy' => HealthReadError.busy,
        _ => HealthReadError.other,
      });
    } on MissingPluginException {
      throw const HealthReadException(HealthReadError.unavailable);
    }
  }

  static Set<HealthDataKind> _kinds(List<Object?> keys) => {
    for (final k in keys)
      for (final kind in HealthDataKind.values)
        if (kind.key == k) kind,
  };

  static DateTime _time(Object? ms) =>
      DateTime.fromMillisecondsSinceEpoch((ms! as num).toInt(), isUtc: true);

  static HealthRecord _record(HealthDataKind kind, Map<Object?, Object?> m) =>
      HealthRecord(
        kind: kind,
        id: m['id']! as String,
        origin: m['origin']! as String,
        start: _time(m['startMs']),
        end: _time(m['endMs']),
        offsetSeconds: (m['offsetSeconds'] as num?)?.toInt(),
        value: (m['value'] as num?)?.toDouble(),
        unit: m['unit'] as String?,
        exerciseType: (m['exerciseType'] as num?)?.toInt(),
        samples: [
          for (final s in (m['samples'] as List?) ?? const [])
            HealthHeartRateSample(_time((s as List)[0]), (s[1] as num).toInt()),
        ],
        stages: [
          for (final s in (m['stages'] as List?) ?? const [])
            HealthSleepStage(
              _time((s as List)[0]),
              _time(s[1]),
              (s[2] as num).toInt(),
            ),
        ],
        title: _text(m['title']),
        notes: _text(m['notes']),
        rpe: _rpe(m['rpe']),
        segments: [for (final s in _list(m['segments'])) ?_segment(s)],
        hasExplicitTime: m['hasExplicitTime'] is bool
            ? m['hasExplicitTime']! as bool
            : true,
        completedId: _id(m['completedId']),
        plannedSteps: [for (final s in _list(m['steps'])) ?_step(s)],
      );

  // Die Felder der Trainingseinheit (ADR-0007, Nachtrag 2026-12-04): Ein ungültiger Einzelwert macht den Datensatz
  // nicht ungültig. Fehlen die Schlüssel (älterer nativer Teil), gelten die Vorgaben des Ports.

  static String? _text(Object? v) => v is String ? v : null;

  static List<Object?> _list(Object? v) => v is List ? v : const [];

  /// Nicht leere ID, sonst `null`.
  static String? _id(Object? v) => v is String && v.isNotEmpty ? v : null;

  /// `[type, rpeTarget]` eines Schritts einer geplanten Einheit. Ausgelassen (`null`) wird ein Schritt mit falscher Länge
  /// oder ohne ganzzahligen Typ; eine RPE-Vorgabe außerhalb 0 bis 10 oder ohne ganze Zahl wird `null`.
  static HealthPlannedStep? _step(Object? s) {
    if (s is! List || s.length != 2) return null;
    final [type, rpe] = s;
    if (type is! int) return null;
    return HealthPlannedStep(
      type,
      rpe is int && rpe >= 0 && rpe <= 10 ? rpe : null,
    );
  }

  /// RPE 0 bis 10; alles andere (außerhalb, nicht endlich, kein Zahlwert) ist `null`.
  static double? _rpe(Object? v) {
    if (v is! num) return null;
    final d = v.toDouble();
    // NaN und ±∞ fallen durch die Vergleiche.
    return d >= 0 && d <= 10 ? d : null;
  }

  /// `[startMs, endMs, type, repetitions, setIndex, weightKg, rpe]`. Ausgelassen (`null`) wird ein Abschnitt mit
  /// falscher Länge oder falschem Typ, negativen Wiederholungen, negativem oder nicht endlichem Gewicht oder Ende vor
  /// Beginn. Eine RPE außerhalb 0 bis 10 wird wie bei der Einheit `null`.
  static HealthExerciseSegment? _segment(Object? s) {
    if (s is! List || s.length != 7) return null;
    final [start, end, type, reps, setIndex, weight, rpe] = s;
    if (start is! int || end is! int || type is! int || reps is! int) {
      return null;
    }
    if (end < start || reps < 0) return null;
    if (setIndex != null && setIndex is! int) return null;
    if (weight != null && (weight is! num || !weight.isFinite || weight < 0)) {
      return null;
    }
    return HealthExerciseSegment(
      start: _time(start),
      end: _time(end),
      type: type,
      repetitions: reps,
      setIndex: setIndex as int?,
      weightKg: (weight as num?)?.toDouble(),
      rpe: _rpe(rpe),
    );
  }
}
