import 'package:running_app/features/run/run_ports.dart';

/// Fake für Tests: zählt Aufrufe, kann den Start scheitern lassen und
/// lässt ihn auf Wunsch warten.
class FakeRecordingServicePort implements RecordingServicePort {
  FakeRecordingServicePort({this.startError});

  /// Wird bei [start] geworfen; der Dienst läuft dann nicht.
  Object? startError;

  /// Hält [start] an, bis diese Future fertig ist.
  Future<void>? startGate;

  /// Hat das Telefon ACTIVITY_RECOGNITION? Nur für [RecordingServiceMode.treadmill].
  bool activityRecognitionGranted = true;

  /// Laufart je [start]-Aufruf, auch bei abgelehntem Start.
  final List<RecordingServiceMode> startModes = [];

  int startCalls = 0;
  int stopCalls = 0;
  int updateTypeCalls = 0;
  bool running = false;

  @override
  Future<void> start({
    RecordingServiceMode mode = RecordingServiceMode.gps,
  }) async {
    startCalls++;
    startModes.add(mode);
    if (mode == RecordingServiceMode.treadmill && !activityRecognitionGranted) {
      throw const RecordingStartDenied(
        RecordingStartDeniedReason.activityRecognition,
      );
    }
    await startGate;
    final e = startError;
    if (e != null) throw e;
    running = true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    running = false;
  }

  @override
  Future<bool> isRunning() async => running;

  @override
  Future<bool> updateType() async {
    updateTypeCalls++;
    return running;
  }
}
