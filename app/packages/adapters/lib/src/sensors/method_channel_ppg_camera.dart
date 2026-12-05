import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/services.dart';

import '../permissions/method_channel_permission_status.dart';

/// Kanalnamen zu `PpgCamera.kt`; dieselben Zeichenketten stehen dort (ein Test prüft das).
const String ppgCameraChannelName = 'ramuri/ppg_camera';
const String ppgCameraStreamChannelName = 'ramuri/ppg_camera_stream';
const String ppgCameraPreviewChannelName = 'ramuri/ppg_camera_preview';

/// [PpgCamera] über Camera2 im Android-Teil (ADR-0011). Über die Grenze gehen nur Zahlen je
/// Bild (Zeitstempel, R/G der Mitte, 16 × R, 16 × G), nie Pixel. Die Rechteanfrage läuft über
/// den vorhandenen Rechte-Kanal (`MainActivity.kt`). Nichts davon geht in ein Log.
class MethodChannelPpgCamera implements PpgCamera {
  MethodChannelPpgCamera({
    MethodChannel? method,
    EventChannel? events,
    MethodChannel? permissions,
    EventChannel? preview,
  }) : _method = method ?? const MethodChannel(ppgCameraChannelName),
       _events = events ?? const EventChannel(ppgCameraStreamChannelName),
       _previewEvents =
           preview ?? const EventChannel(ppgCameraPreviewChannelName),
       _permissions = permissions ?? permissionChannel;

  final MethodChannel _method;
  final EventChannel _events;
  final EventChannel _previewEvents;
  StreamController<PpgPreviewEvent>? _previewActive;
  StreamSubscription<dynamic>? _previewSub;
  final MethodChannel _permissions;

  StreamController<PpgCameraEvent>? _active;
  StreamSubscription<dynamic>? _sub;

  static PpgCameraAvailability _availability(String? s) => switch (s) {
    'available' => PpgCameraAvailability.available,
    'permission_denied' => PpgCameraAvailability.permissionDenied,
    'no_flash' => PpgCameraAvailability.noFlash,
    _ => PpgCameraAvailability.noCamera,
  };

  @override
  Future<PpgCameraAvailability> availability() => _ask(_method, 'availability');

  @override
  Future<PpgCameraAvailability> requestPermission() =>
      _ask(_permissions, 'requestCamera');

  Future<PpgCameraAvailability> _ask(MethodChannel c, String name) async {
    try {
      return _availability(await c.invokeMethod<String>(name));
    } on PlatformException {
      return PpgCameraAvailability.noCamera;
    } on MissingPluginException {
      return PpgCameraAvailability.noCamera;
    }
  }

  /// Wandelt einen Eintrag der Kameraliste von Kotlin; Unpassendes entfällt.
  static PpgCameraInfo? parseCamera(Object? m) {
    if (m is! Map) return null;
    final ref = _ref(m);
    final usable = m['usable'];
    final isDefault = m['isDefault'];
    if (ref == null || usable is! bool || isDefault is! bool) return null;
    final focal = m['focalLength'];
    // Fehlt bei einer älteren Gegenseite; nur ganze Zahlen 1 bis 240 gelten.
    final fps = m['frameRate'];
    return PpgCameraInfo(
      ref: ref,
      focalLengthMm: focal is num && focal.isFinite && focal > 0
          ? focal.toDouble()
          : null,
      isDefault: isDefault,
      frameRate: fps is int && fps >= 1 && fps <= 240 ? fps : null,
      unusable: usable
          ? null
          : switch (m['reason']) {
              'no_flash' => PpgCameraUnusable.noFlash,
              'frame_rate' => PpgCameraUnusable.frameRate,
              _ => PpgCameraUnusable.other,
            },
    );
  }

  static PpgCameraRef? _ref(Map<Object?, Object?> m) {
    final id = m['cameraId'];
    final physical = m['physicalCameraId'];
    if (id is! String || id.isEmpty) return null;
    if (physical != null && (physical is! String || physical.isEmpty)) {
      return null;
    }
    return PpgCameraRef(id, physical as String?);
  }

  @override
  Future<List<PpgCameraInfo>> cameras() async {
    try {
      final list = await _method.invokeMethod<List<Object?>>('cameras');
      return [for (final m in list ?? const <Object?>[]) ?parseCamera(m)];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  static PpgCameraStopReason _reason(Object? s) => switch (s) {
    'permission_denied' => PpgCameraStopReason.permissionDenied,
    'no_camera' => PpgCameraStopReason.noCamera,
    'no_flash' => PpgCameraStopReason.noFlash,
    'busy' => PpgCameraStopReason.busy,
    'disconnected' => PpgCameraStopReason.disconnected,
    'frame_rate' => PpgCameraStopReason.frameRate,
    'background' => PpgCameraStopReason.background,
    _ => PpgCameraStopReason.error,
  };

  static List<double>? _sixteen(Object? v) {
    if (v is! List || v.length != 16 || v.any((e) => e is! num)) return null;
    return [for (final e in v) (e as num).toDouble()];
  }

  static int? _int(Object? v) => v is num && v.isFinite ? v.toInt() : null;

  /// Werte der Bildverarbeitung eines Bilds: genau [ppgIspValueCount] Einträge
  /// (Float64List von Kotlin), `null`, `NaN` oder Unpassendes je Eintrag = nicht
  /// gemeldet (`NaN`). Fehlt die Liste oder hat sie eine andere Länge: `null`.
  static List<double>? _isp(Object? v) {
    if (v is! List || v.length != ppgIspValueCount) return null;
    return List.unmodifiable([
      for (final e in v) e is num && e.isFinite ? e.toDouble() : double.nan,
    ]);
  }

  static Set<PpgCameraDiagnostic> _diagnostics(Object? v) => {
    if (v is List)
      for (final e in v) ?PpgCameraDiagnostic.fromWire(e),
  };

  /// Sensorzeit in Sekunden seit Aufnahmebeginn: endlich und nicht negativ.
  static double? _time(Object? v) =>
      v is num && v.isFinite && v >= 0 ? v.toDouble() : null;

  static double? _fraction(Object? v) =>
      v is num && v.isFinite && v >= 0 && v <= 1 ? v.toDouble() : null;

  /// Wandelt eine Nachricht von Kotlin in ein Ereignis; Unpassendes entfällt (nie ein Fehler).
  static PpgCameraEvent? parse(Object? event) {
    if (event is! Map) return null;
    switch (event['type']) {
      case 'frame':
        final t = event['t'];
        final r = event['r'];
        final g = event['g'];
        final r16 = _sixteen(event['r16']);
        final g16 = _sixteen(event['g16']);
        if (t is! num || r is! num || g is! num || r16 == null || g16 == null) {
          return null;
        }
        return PpgCameraFrame(
          PpgFrame(
            t: t.toDouble(),
            r: r.toDouble(),
            g: g.toDouble(),
            r16: r16,
            g16: g16,
          ),
          _isp(event['isp']),
        );
      case 'details':
        return PpgCameraDetails(
          exposureTimeNs: _int(event['exposureNs']),
          iso: _int(event['iso']),
          timestampSource: switch (event['timestampSource']) {
            'realtime' => CameraTimestampSource.realtime,
            'unknown' => CameraTimestampSource.unknown,
            _ => null,
          },
          rollingShutterSkewNs: _int(event['skewNs']),
          torchStrength: _int(event['torch']),
          saturatedFraction: _fraction(event['saturated']),
        );
      case 'started':
        final fps = event['fps'];
        final camera = _ref(event);
        if (fps is! int || camera == null) return null;
        final diagnostics = _diagnostics(event['diagnostics']);
        return PpgCameraStarted(
          fps,
          camera,
          diagnostics: diagnostics,
          awbVariant: diagnostics.contains(PpgCameraDiagnostic.awbFixed)
              ? PpgAwbVariant.fromWire(event['awbVariant'])
              : null,
        );
      case 'locked':
        // Ohne gültige Zeit (ältere Gegenseite): wie bisher, t = null.
        return PpgCameraExposureLocked(_time(event['t']));
      case 'relocking':
        final t = _time(event['t']);
        return t == null ? null : PpgCameraRelocking(t);
      case 'stopped':
        return PpgCameraStopped(_reason(event['reason']));
    }
    return null;
  }

  /// Argument für den Kanal: `null` ohne jede Angabe, sonst die Kamera und nur
  /// bei Anforderung `diagnostics` (Namen in fester Reihenfolge) und `ispFrames`.
  static Map<String, Object?>? startArguments({
    PpgCameraRef? camera,
    Set<PpgCameraDiagnostic> diagnostics = const {},
    bool ispFrames = false,
  }) {
    if (camera == null && diagnostics.isEmpty && !ispFrames) return null;
    return <String, Object?>{
      if (camera != null) ...{
        'cameraId': camera.cameraId,
        'physicalCameraId': camera.physicalCameraId,
      },
      if (diagnostics.isNotEmpty)
        'diagnostics': [
          for (final d in PpgCameraDiagnostic.values)
            if (diagnostics.contains(d)) d.wire,
        ],
      if (ispFrames) 'ispFrames': true,
    };
  }

  /// Bewusst kein `async*`: Abbestellen eines Generators wirkt erst am nächsten `yield`,
  /// die Kamera bliebe mit Torch an. Abbestellen meldet sich in Kotlin über onCancel
  /// (Torch aus, Sitzung und Gerät zu).
  @override
  Stream<PpgCameraEvent> start({
    PpgCameraRef? camera,
    Set<PpgCameraDiagnostic> diagnostics = const {},
    bool ispFrames = false,
  }) {
    // Ohne Angabe kein Argument: Kotlin nimmt die Standardkamera wie vor FR-0220;
    // Schalter und ISP-Werte nur, wenn angefordert (sonst die Vorgabe).
    final args = startArguments(
      camera: camera,
      diagnostics: diagnostics,
      ispFrames: ispFrames,
    );
    late final StreamController<PpgCameraEvent> out;
    out = StreamController<PpgCameraEvent>(
      onListen: () {
        _sub = _events
            .receiveBroadcastStream(args)
            .listen(
              (event) {
                final e = parse(event);
                if (e == null) return;
                out.add(e);
                if (e is PpgCameraStopped) out.close();
              },
              // Fehler des Kanals (z. B. Kamera weg): Ereignis mit Grund, dann Ende; kein Absturz.
              onError: (Object error) {
                final code = error is PlatformException ? error.code : null;
                out.add(PpgCameraStopped(_reason(code)));
                out.close();
              },
              onDone: out.close,
            );
      },
      onCancel: () {
        if (!identical(_active, out)) return null;
        _active = null;
        return _sub?.cancel();
      },
    );
    _active = out;
    return out.stream;
  }

  /// Argument der Kamerasuche für den Kanal: die Kameras in Reihenfolge und die
  /// Diagnose-Schalter wie beim Start der Messung ([startArguments]: `diagnostics`
  /// mit den Namen in fester Reihenfolge, ohne Schalter kein Eintrag).
  static Map<String, Object?> previewArguments(
    List<PpgCameraRef> cameras, {
    Set<PpgCameraDiagnostic> diagnostics = ppgCameraDiagnosticsDefault,
  }) => {
    'cameras': [
      for (final c in cameras)
        {'cameraId': c.cameraId, 'physicalCameraId': c.physicalCameraId},
    ],
    ...?startArguments(diagnostics: diagnostics),
  };

  static PpgPreviewMode? _mode(Object? s) => switch (s) {
    'simultaneous' => PpgPreviewMode.simultaneous,
    'alternating' => PpgPreviewMode.alternating,
    _ => null,
  };

  /// Wandelt eine Nachricht der Kamerasuche von Kotlin; Unpassendes entfällt (nie ein Fehler).
  static PpgPreviewEvent? parsePreview(Object? event) {
    if (event is! Map) return null;
    switch (event['type']) {
      case 'started':
        final mode = _mode(event['mode']);
        if (mode == null) return null;
        final textures = <PpgCameraRef, int>{};
        final list = event['textures'];
        if (list is List) {
          for (final t in list) {
            if (t is! Map) continue;
            final ref = _ref(t);
            final id = t['textureId'];
            if (ref != null && id is int && id >= 0) textures[ref] = id;
          }
        }
        return PpgPreviewStarted(mode, Map.unmodifiable(textures));
      case 'frame':
        final camera = _ref(event);
        final t = _time(event['t']);
        final r = event['r'];
        final g = event['g'];
        if (camera == null || t == null || r is! num || g is! num) return null;
        if (!r.isFinite || !g.isFinite) return null;
        final exposure = _int(event['exposureNs']);
        final iso = _int(event['iso']);
        return PpgPreviewFrame(
          camera: camera,
          t: t,
          r: r.toDouble(),
          g: g.toDouble(),
          exposureNs: exposure != null && exposure > 0 ? exposure : null,
          iso: iso != null && iso > 0 ? iso : null,
        );
      case 'turn':
        final camera = _ref(event);
        return camera == null ? null : PpgPreviewTurn(camera);
      case 'failed':
        final camera = _ref(event);
        return camera == null
            ? null
            : PpgPreviewCameraFailed(camera, _reason(event['reason']));
      case 'stopped':
        return PpgPreviewStopped(_reason(event['reason']));
    }
    return null;
  }

  /// Wie [start] bewusst kein `async*`: Abbestellen schließt in Kotlin sofort alles
  /// (Taschenlampe aus). Nichts davon geht in ein Log.
  @override
  Stream<PpgPreviewEvent> preview(
    List<PpgCameraRef> cameras, {
    Set<PpgCameraDiagnostic> diagnostics = ppgCameraDiagnosticsDefault,
  }) {
    late final StreamController<PpgPreviewEvent> out;
    out = StreamController<PpgPreviewEvent>(
      onListen: () {
        _previewSub = _previewEvents
            .receiveBroadcastStream(
              previewArguments(cameras, diagnostics: diagnostics),
            )
            .listen(
              (event) {
                final e = parsePreview(event);
                if (e == null) return;
                out.add(e);
                if (e is PpgPreviewStopped) out.close();
              },
              onError: (Object error) {
                final code = error is PlatformException ? error.code : null;
                out.add(PpgPreviewStopped(_reason(code)));
                out.close();
              },
              onDone: out.close,
            );
      },
      onCancel: () {
        if (!identical(_previewActive, out)) return null;
        _previewActive = null;
        return _previewSub?.cancel();
      },
    );
    _previewActive = out;
    return out.stream;
  }

  @override
  Future<void> stop() async {
    final p = _previewActive;
    _previewActive = null;
    final psub = _previewSub;
    _previewSub = null;
    await psub?.cancel();
    await p?.close();
    final a = _active;
    _active = null;
    final sub = _sub;
    _sub = null;
    try {
      await _method.invokeMethod<void>('stop');
    } on PlatformException {
      // Es lief nichts oder die Kamera ist schon zu.
    } on MissingPluginException {
      // Keine Plattform dahinter.
    }
    await sub?.cancel();
    await a?.close();
  }
}
