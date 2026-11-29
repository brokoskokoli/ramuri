import 'package:flutter/services.dart';

import '../permissions/method_channel_permission_status.dart';

/// Version der installierten App (`versionName (versionCode)`) über den
/// Berechtigungskanal (`MainActivity.kt`, Methode `appVersion`). Ohne Plattform
/// oder bei Fehler `null`; die Seite zeigt dann „unbekannt“.
Future<String?> readAppVersion([MethodChannel? channel]) async {
  final c = channel ?? permissionChannel;
  try {
    return await c.invokeMethod<String>('appVersion');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}
