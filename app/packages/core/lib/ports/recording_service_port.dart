import '../src/recording/treadmill.dart' show RunMode;

// Port des Aufzeichnungsdienstes, wie ihn die App nutzt (ADR-0005): Laufart
// beim Start, Startverweigerung, Typ nachziehen. Produktiv implementiert ihn
// `MethodChannelRecordingService` in `adapters`. Getrennt davon steht
// `RecordingService` (recording_service.dart) mit Zustandsstrom; ihn nutzt
// nur sein Fake.

/// Laufart für den Dienst (ADR-0005 Nachtrag WP25). [gps] startet mit Diensttyp
/// `location` und verlangt das Standortrecht, [treadmill] mit `health` und
/// verlangt ACTIVITY_RECOGNITION (kein Standort nötig). [sport] (andere
/// Sportart, FR-0221) startet mit `connectedDevice` und verlangt weder Standort
/// noch ACTIVITY_RECOGNITION. [wire] ist der Wert im Kanal
/// `ramuri/recording_service`.
enum RecordingServiceMode {
  gps('gps'),
  treadmill('treadmill'),
  sport('sport');

  /// Dienstmodus zur Art des Laufs.
  static RecordingServiceMode of(RunMode mode) => switch (mode) {
    RunMode.gps => gps,
    RunMode.treadmill => treadmill,
    RunMode.sport => sport,
  };

  const RecordingServiceMode(this.wire);
  final String wire;
}

/// Grund, aus dem der Dienst nicht startet, bevor er gestartet wurde.
enum RecordingStartDeniedReason {
  /// Laufband ohne ACTIVITY_RECOGNITION: Die App zeigt den Grund und startet
  /// nicht (K57), wie FR-0195 beim GPS-Lauf ohne Standortrecht.
  activityRecognition,
}

/// Der Dienst wurde nicht gestartet, weil ein Recht für die Laufart fehlt. Kein
/// Systemfehler: Die Oberfläche erklärt das Recht.
class RecordingStartDenied implements Exception {
  const RecordingStartDenied(this.reason);
  final RecordingStartDeniedReason reason;

  @override
  String toString() => 'RecordingStartDenied($reason)';
}

/// Der Dienst, der den Prozess für die Dauer eines Laufs am Leben hält.
/// Dünn: Die Sitzung selbst läuft in Dart in derselben Engine weiter.
abstract interface class RecordingServicePort {
  /// Startet den Dienst und kehrt zurück, wenn er läuft. Wirft, wenn er nicht
  /// starten konnte (z. B. das System lehnt ab). Ein laufender Dienst bleibt
  /// unberührt. Fehlt für [mode] ein Recht (Laufband ohne ACTIVITY_RECOGNITION),
  /// wirft er [RecordingStartDenied] und startet nichts.
  Future<void> start({RecordingServiceMode mode = RecordingServiceMode.gps});

  /// Beendet den Dienst; ohne laufenden Dienst ohne Wirkung.
  Future<void> stop();

  /// Läuft der Dienst in diesem Prozess. Nach einem Prozessende `false`.
  Future<bool> isRunning();

  /// Ein Sensor wurde im Lauf verbunden: der Dienst nennt `connectedDevice`
  /// nun auch im Typ, falls BLUETOOTH_CONNECT erst jetzt erteilt ist. Gibt
  /// zurück, ob der Typ danach `connectedDevice` enthält. Ohne laufenden
  /// Dienst `false`.
  Future<bool> updateType();
}
