import 'package:core/core.dart';
import 'package:flutter/services.dart';

/// Kanalname zu `RecordingServiceState.kt` (`CHANNEL`); dieselbe Zeichenkette
/// steht dort (ein Test prüft das).
const String recordingServiceChannelName = 'ramuri/recording_service';

/// [RecordingServicePort] über den Kotlin-Dienst. Der Kanal hängt an der
/// Engine der Application, also auch ohne Activity erreichbar.
class MethodChannelRecordingService implements RecordingServicePort {
  MethodChannelRecordingService([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(recordingServiceChannelName);

  final MethodChannel _channel;

  /// Kehrt zurück, sobald der Dienst `startForeground` erreicht hat; sonst
  /// eine [PlatformException] (`start_failed`, Detail: Klassenname des Fehlers).
  /// Fehlt im Laufbandmodus ACTIVITY_RECOGNITION, meldet Kotlin vor dem Start
  /// `start_denied` (Detail `activity_recognition`); das wird zu
  /// [RecordingStartDenied].
  @override
  Future<void> start({
    RecordingServiceMode mode = RecordingServiceMode.gps,
  }) async {
    try {
      await _channel.invokeMethod<void>('start', {'mode': mode.wire});
    } on PlatformException catch (e) {
      if (e.code == 'start_denied' && e.details == 'activity_recognition') {
        throw const RecordingStartDenied(
          RecordingStartDeniedReason.activityRecognition,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> stop() => _channel.invokeMethod<void>('stop');

  @override
  Future<bool> isRunning() async =>
      await _channel.invokeMethod<bool>('isRunning') ?? false;

  @override
  Future<bool> updateType() async =>
      await _channel.invokeMethod<bool>('updateType') ?? false;
}
