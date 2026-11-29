import 'package:flutter/services.dart';

import 'method_channel_permission_status.dart';

/// Fragt ACTIVITY_RECOGNITION über den Berechtigungskanal (`MainActivity.kt`,
/// FR-0202). Im Bandmodus (`treadmill`) fragt Kotlin auch ohne Schrittsensor,
/// weil der Dienst das Recht braucht. Liefert, ob der Schrittsensor jetzt nutzbar ist; Ablehnung oder
/// fehlender Sensor sind kein Fehler.
Future<bool> requestActivityRecognitionPermission(
  bool treadmill, [
  MethodChannel? channel,
]) async {
  final c = channel ?? permissionChannel;
  return await c.invokeMethod<String>('requestActivityRecognition', {
        'treadmill': treadmill,
      }) ==
      'available';
}

/// Fragt POST_NOTIFICATIONS über den Berechtigungskanal (`MainActivity.kt`,
/// ADR-0005 Punkt 2). Liefert, ob erteilt; Ablehnung ist kein Fehler.
Future<bool> requestNotificationPermission([MethodChannel? channel]) async {
  final c = channel ?? permissionChannel;
  return await c.invokeMethod<String>('requestNotifications') == 'granted';
}
