import 'package:core/core.dart';

import '../sensors/run_heart_rate.dart';

/// Was die Aufzeichnung von außen braucht (Ports, ADR-0005). Produktiv sind
/// es die Adapter, in Tests die Fakes aus `core`.
class RunPorts {
  const RunPorts({
    required this.access,
    required this.location,
    this.heartRateRun,
    this.connectSensors,
    this.recordingService,
    this.requestNotifications,
    this.cadence,
    this.requestActivityRecognition,
    this.voice,
  });

  /// Standortberechtigung und GPS-Schalter (FR-0195).
  final LocationAccessPort access;

  /// Standortpunkte des Laufs.
  final LocationSource location;

  /// Pulsquelle eines Laufs aus der Sensorverwaltung: wird beim Start des
  /// Laufs aufgerufen (ein Selector je Lauf, WP07 Teil D). `null` ohne
  /// Sensorverwaltung; die Oberfläche zeigt dann „nicht verfügbar“.
  final RunHeartRate Function()? heartRateRun;

  /// Verbindet beim Öffnen des Lauf-Bildschirms die bekannten Pulssensoren,
  /// falls die Rechte schon erteilt sind (WP07 Teil E). Fragt nie nach Rechten.
  final Future<void> Function()? connectSensors;

  /// Foreground Service der Aufzeichnung (ADR-0005 Punkt 2, WP08). `null`
  /// ohne Dienst (Tests): Der Lauf läuft dann nur, solange die App sichtbar ist.
  final RecordingServicePort? recordingService;

  /// Fragt vor dem Laufstart nach POST_NOTIFICATIONS (ADR-0005 Punkt 2). Die
  /// Antwort ist egal: Ohne die Berechtigung läuft der Dienst, nur die
  /// Benachrichtigung ist unsichtbar. `null` ohne Plattform (Tests).
  final Future<void> Function()? requestNotifications;

  /// Schrittsensor des Telefons (FR-0202). `null` ohne Plattform (Tests): Die
  /// Schrittfrequenz ist dann „nicht verfügbar“.
  final CadenceSensor? cadence;

  /// Fragt vor dem Laufstart nach ACTIVITY_RECOGNITION. Wie bei den
  /// Benachrichtigungen blockiert die Antwort nichts: ohne Recht ist nur die
  /// Schrittfrequenz nicht verfügbar, im Bandmodus (`treadmill`) startet der
  /// Lauf nicht. `null` ohne Plattform (Tests).
  final Future<void> Function(bool treadmill)? requestActivityRecognition;

  /// Sprachausgabe der Ansagen (WP24). `null` ohne Plattform (Tests): keine
  /// Ansagen.
  final VoicePort? voice;
}
