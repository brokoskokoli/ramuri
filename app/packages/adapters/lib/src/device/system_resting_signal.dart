import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Kanal zum Signal am Ende der Ruhephase (Kotlin: RestingSignal.kt).
const String restingSignalChannelName = 'ramuri/resting_signal';

/// Ton oder Vibration am Ende der Ruhephase über einen kleinen Kanal (Android:
/// Benachrichtigungston bzw. Vibrator mit einmaligem Muster). Flutters
/// SystemSound ist auf Android wirkungslos und die Haptik hängt an der
/// Berührungsfeedback-Einstellung. Ton an: Ton; Ton aus: Vibration.
class SystemRestingSignal implements RestingMeasureSignal {
  SystemRestingSignal(this._soundOn, {MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(restingSignalChannelName);

  final ValueNotifier<bool> _soundOn;
  final MethodChannel _channel;

  @override
  Future<void> restEnded() async {
    try {
      if (_soundOn.value) {
        await _channel.invokeMethod<void>('tone');
      } else {
        await _channel.invokeMethod<void>('vibrate');
      }
    } catch (_) {
      // Ohne Ton oder Vibration (Kanal fehlt, Gerät ohne Vibrator) läuft die Messung trotzdem weiter.
    }
  }
}
