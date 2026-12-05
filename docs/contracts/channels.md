# Plattformkanäle zwischen Dart und Kotlin

**Status:** Gültig. Tabelle mit maschineller Prüfung beider Seiten statt Codegenerator (Entscheidung Maintainer 2026-11-20).
**Anforderungen:** keine eigene; Schichtregel „Geräte nur über Ports in `adapters`“ ([code-map.md](../architecture/code-map.md)).
**Code:** Dart `app/packages/adapters/lib/src/<bereich>/`, Kotlin `app/android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/`.

Vertrag aller Plattformkanäle der App: Name, Art, Methoden mit Argumenten und Antworten, beteiligte Dateien. Die Namen
stehen auf beiden Seiten als Zeichenketten; diese Tabelle ist ihre eine maßgebliche Stelle.

**Prüfung:** `tool/check_channels.py` (Selbsttest `tool/check_channels_test.py`, beide im Gate, auch in `--fast`) liest
die drei Tabellen unten und durchsucht Dart (`app/lib/`, `app/packages/adapters/lib/`) und Kotlin
(`app/android/app/src/main/kotlin/`). Rot ist jeder Kanal- oder Methodenname, der auf einer Seite fehlt, in der
Tabelle fehlt oder nur in der Tabelle steht (auch ein Kanal, dessen Name nicht mit `ramuri/` beginnt), ebenso eine
falsche Art, eine Datei, die einen Kanal nutzt, aber nicht in seiner Zeile steht, und eine Dart-Datei außerhalb von
`app/packages/adapters/lib/` und `app/lib/app_dependencies.dart`. Methoden werden je Kanal-Objekt zugeordnet, nicht je
Datei: in Dart über den Empfänger des Aufrufs (`_permissions.invokeMethod(…)`, auch über einen Helfer mit Parameter
`MethodChannel`), in Kotlin über den `MethodChannel`, an dem der Handler hängt. Ein Empfänger ohne Zuweisung in der
eigenen Datei (öffentlicher Name wie `permissionChannel`) löst nur auf ein Kanal-Objekt einer anderen Datei unter
`app/packages/adapters/lib/` mit Kanal-Konstruktor auf (Zuweisung außerhalb aller Klassen); andere Dateien zählen
nicht, die Meldung steht dann beim Aufruf. Rot ist eine Methode, die auf ihrem
Kanal nicht in der Tabelle steht, eine Methode der Tabelle, die auf einer Seite an keinem Objekt ihres Kanals vorkommt,
und jeder Empfänger bzw. Handler, den die Prüfung keinem Kanal zuordnen kann. Was die Prüfung als Methode und als
Kanal-Objekt erkennt, steht im Kopf des Skripts. Argumente und Antworten sind
Beschreibung und werden nicht maschinell geprüft.

**Regel:** Kanäle (`MethodChannel`, `EventChannel`, …) und Aufrufe an ihnen (`invokeMethod`, `receiveBroadcastStream`, …) stehen in Dart nur unter `app/packages/adapters/lib/` und in
`app/lib/app_dependencies.dart` (`tool/check_architecture.py`, Regeln in
[`docs/architecture/code-map.md`](../architecture/code-map.md)). Neue Kanäle und Methoden kommen zuerst in diese
Tabelle, dann in Dart und Kotlin.

Alle Aufrufe gehen von Dart nach Kotlin; Rückrufe von Kotlin nach Dart gibt es nicht (die Prüfung macht sie rot).
Dart-Pfade stehen relativ zu `app/`, Kotlin-Pfade relativ zu
`app/android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/`.

## Kanäle

| Kanal | Art | Dart | Kotlin |
|---|---|---|---|
| `ramuri/file_handoff` | Method | `packages/adapters/lib/src/export/method_channel_file_handoff.dart` | `FileHandoffChannel.kt` |
| `ramuri/health` | Method | `packages/adapters/lib/src/health/method_channel_health_connect.dart` | `HealthConnectChannel.kt` |
| `ramuri/location_stream` | Event | `packages/adapters/lib/src/location/method_channel_location.dart` | `RunningApplication.kt` |
| `ramuri/permissions` | Method | `packages/adapters/lib/src/permissions/method_channel_permission_status.dart`<br>`packages/adapters/lib/src/permissions/permission_requests.dart`<br>`packages/adapters/lib/src/location/method_channel_location.dart`<br>`packages/adapters/lib/src/reminders/method_channel_reminder_scheduler.dart`<br>`packages/adapters/lib/src/sensors/method_channel_ppg_camera.dart`<br>`packages/adapters/lib/src/device/device_info.dart`<br>`packages/adapters/lib/src/device/app_version.dart` | `MainActivity.kt` |
| `ramuri/ppg_camera` | Method | `packages/adapters/lib/src/sensors/method_channel_ppg_camera.dart` | `PpgCamera.kt` |
| `ramuri/ppg_camera_preview` | Event | `packages/adapters/lib/src/sensors/method_channel_ppg_camera.dart` | `PpgCameraPreview.kt` |
| `ramuri/ppg_camera_stream` | Event | `packages/adapters/lib/src/sensors/method_channel_ppg_camera.dart` | `PpgCamera.kt` |
| `ramuri/recording_service` | Method | `packages/adapters/lib/src/recording/method_channel_recording_service.dart` | `RecordingServiceState.kt` |
| `ramuri/reminders` | Method | `packages/adapters/lib/src/reminders/method_channel_reminder_scheduler.dart` | `TrainingReminders.kt` |
| `ramuri/resting_signal` | Method | `packages/adapters/lib/src/device/system_resting_signal.dart` | `RestingSignal.kt` |
| `ramuri/step_sensor` | Method | `packages/adapters/lib/src/sensors/method_channel_cadence.dart` | `StepSensor.kt` |
| `ramuri/step_stream` | Event | `packages/adapters/lib/src/sensors/method_channel_cadence.dart` | `StepSensor.kt` |
| `ramuri/storage` | Method | `packages/adapters/lib/src/storage/no_backup_dir.dart` | `RunningApplication.kt` |
| `ramuri/voice` | Method | `packages/adapters/lib/src/voice/method_channel_voice.dart` | `VoiceChannel.kt` |

## Methoden

| Kanal | Methode | Argumente | Antwort |
|---|---|---|---|
| `ramuri/file_handoff` | `exportDirectory` | – | Pfad des Exportordners (String) |
| `ramuri/file_handoff` | `pickFile` | – | Pfad der gewählten Kopie oder `cancelled`; nur im Vordergrund, sonst Fehler `not_foreground` |
| `ramuri/file_handoff` | `discardPicked` | – | – |
| `ramuri/file_handoff` | `clearExports` | `unlessBusy` (bool), `exportsOnly` (bool) | `cleared` oder `busy` |
| `ramuri/file_handoff` | `share` | `fileName`, `mimeType`, `bytes` oder `path` | `completed`, `cancelled` oder anderer Stand (gilt als gescheitert) |
| `ramuri/file_handoff` | `save` | wie `share` | wie `share` |
| `ramuri/health` | `sdkStatus` | – | `available`, `update_required` oder anderer Stand (nicht verfügbar) |
| `ramuri/health` | `grantedKinds` | – | Liste der erteilten Datenarten (Schlüssel) |
| `ramuri/health` | `supportedKinds` | – | Liste der Schlüssel der unterstützten Datenarten |
| `ramuri/health` | `openInstall` | – | bool: Installationsseite geöffnet |
| `ramuri/health` | `requestPermissions` | `kinds` (Liste der Schlüssel) | Liste der erteilten Datenarten |
| `ramuri/health` | `readPage` | `kind`, `fromMs`, `toMs` (UTC-ms), `pageToken`, `pageSize` | Map mit `records` und `nextToken` |
| `ramuri/permissions` | `status` | – | Map `location`, `bluetooth`, `activity_recognition` → `granted` oder `denied` |
| `ramuri/permissions` | `requested` | – | Liste der Schlüssel, die das Manifest anfordert |
| `ramuri/permissions` | `openAppSettings` | – | – |
| `ramuri/permissions` | `appVersion` | – | `versionName (versionCode)` oder `null` (FR-0217) |
| `ramuri/permissions` | `deviceInfo` | – | Map `manufacturer`, `model` (FR-0215) |
| `ramuri/permissions` | `locationAccess` | – | `precise`, `approximate` oder anderer Stand (gilt als verweigert) |
| `ramuri/permissions` | `requestLocation` | – | wie `locationAccess` |
| `ramuri/permissions` | `gpsEnabled` | – | bool |
| `ramuri/permissions` | `openLocationSettings` | – | bool: Einstellungsseite geöffnet |
| `ramuri/permissions` | `requestNotifications` | – | `granted` oder anderer Stand |
| `ramuri/permissions` | `requestActivityRecognition` | `treadmill` (bool) | `available` oder anderer Stand (FR-0202) |
| `ramuri/permissions` | `requestCamera` | – | wie `availability` von `ramuri/ppg_camera` (ADR-0011) |
| `ramuri/ppg_camera` | `availability` | – | `available`, `permission_denied`, `no_flash` oder anderer Stand (keine Kamera) |
| `ramuri/ppg_camera` | `cameras` | – | Liste der Kameras (Map je Kamera: `cameraId`, `physicalCameraId`, Eignung) |
| `ramuri/ppg_camera` | `stop` | – | – |
| `ramuri/recording_service` | `start` | `mode`: `gps`, `treadmill` oder `sport` | – nach `startForeground`; Fehler `start_failed` bzw. `start_denied` (Detail `activity_recognition`) |
| `ramuri/recording_service` | `stop` | – | – |
| `ramuri/recording_service` | `isRunning` | – | bool |
| `ramuri/recording_service` | `updateType` | – | bool: Typ enthält danach `connectedDevice` |
| `ramuri/reminders` | `permitted` | – | bool |
| `ramuri/reminders` | `replaceAll` | `labels` (Map), `reminders` (Liste mit Zeitpunkt und Art) | – |
| `ramuri/reminders` | `cancelAll` | – | – |
| `ramuri/reminders` | `scheduleMorning` | `at` (ms), `channelName`, `title`, `body` | – |
| `ramuri/reminders` | `cancelMorning` | – | – |
| `ramuri/reminders` | `takeLaunchTarget` | – | Ziel des Starts aus der Erinnerung oder `null` |
| `ramuri/reminders` | `debugAdd` | `labels` (Map), `reminder` (Map); nur in einer debugfähigen App | – |
| `ramuri/resting_signal` | `tone` | – | – |
| `ramuri/resting_signal` | `vibrate` | – | – |
| `ramuri/step_sensor` | `availability` | – | `available`, `permission_denied` oder anderer Stand |
| `ramuri/storage` | `getNoBackupFilesDir` | – | absoluter Pfad (String) |
| `ramuri/voice` | `speak` | `text`, `language` | – |
| `ramuri/voice` | `stop` | – | – |
| `ramuri/voice` | `available` | `language` | bool: Sprache sprechbar |

**Datensatz von `readPage` (`ramuri/health`):** Jeder Eintrag in `records` ist eine Map mit `id`, `origin`, `startMs`, `endMs`, `offsetSeconds`. Je Datenart kommen dazu: Einzelwerte `value`, `unit` (VO₂max zusätzlich `method`); Pulsverlauf `samples` (Liste `[Zeit in ms, Schläge pro Minute]`); Schlaf `stages` (Liste `[Beginn in ms, Ende in ms, Phase]`); Trainingseinheit `exerciseType`, `title`, `notes`, `rpe` und `segments` (Liste `[Beginn in ms, Ende in ms, Typ, Wiederholungen, Satznummer, Gewicht in kg, RPE]`; die letzten drei `null`, wenn nicht geliefert); geplante Einheit `exerciseType`, `notes`, `hasExplicitTime`, `completedId` und `steps` (Liste `[Typ, RPE-Vorgabe]`).

## Ereignisse

| Kanal | Argumente beim Abonnieren | Ereignisse |
|---|---|---|
| `ramuri/location_stream` | `intervalMs` | Map je Standortpunkt; Fehlerereignis `permission_denied` bzw. `provider_disabled` |
| `ramuri/ppg_camera_stream` | `null` oder `cameraId`, `physicalCameraId`, `diagnostics`, `ispFrames` | Map mit `type`: `frame`, `details`, `started`, `locked`, `relocking`, `stopped` (ADR-0011) |
| `ramuri/ppg_camera_preview` | `cameras` (Liste mit `cameraId`, `physicalCameraId`) | Map mit `type`: `started`, `frame`, `turn`, `failed` |
| `ramuri/step_stream` | – | Map je Schritt mit `timeMs` (UTC-ms) und `elapsedMs` (Monotonzeit) |
