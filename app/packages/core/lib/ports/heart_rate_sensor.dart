import '../src/preprocessing/measurement.dart' show SensorContact;

/// Frist eines Verbindungsversuchs zu einem Pulssensor (PAR-250): Ein Versuch
/// endet spätestens so lange nach seinem Beginn ohne Verbindung; das
/// Neuverbinden nach einem Abbruch endet außerhalb einer Aufzeichnung so lange
/// nach dem Abbruch bzw. dem Ende der Aufzeichnung. Der Sensordienst setzt sie
/// durch, der Bluetooth-Adapter wartet nicht länger (FR-0226).
const heartRateConnectDeadline = Duration(seconds: 30);

/// Frist der Suche von „Automatisch“ auf „Lauf vorbereiten“ (FR-0227,
/// PAR-250): Findet sie bis dahin kein gespeichertes Gerät, endet sie mit
/// „nicht gefunden“ (FR-0226).
const runSensorSearchDeadline = heartRateConnectDeadline;

/// Wartezeit auf ein früheres Gerät bei „Automatisch“ (PAR-256): Findet die
/// Suche zuerst ein gespeichertes Gerät, das nicht an erster Stelle der
/// Reihenfolge steht, sucht sie ab diesem Fund höchstens so lange weiter
/// (FR-0227).
const runSensorSearchWait = Duration(seconds: 3);

/// Ein gefundener Herzfrequenzsensor.
class HeartRateDevice {
  const HeartRateDevice({required this.id, this.name});

  final String id;
  final String? name;
}

/// Ereignisse einer Verbindung zu einem Sensor (ADR-0006).
sealed class HeartRateEvent {
  const HeartRateEvent(this.deviceId);

  /// Quellgerät: Jeder Wert trägt sein Gerät (FR-0019, FR-0020).
  final String deviceId;
}

class HeartRateConnected extends HeartRateEvent {
  const HeartRateConnected(super.deviceId);
}

class HeartRateReading extends HeartRateEvent {
  const HeartRateReading(
    super.deviceId,
    this.time,
    this.beatsPerMinute, {
    this.contact = SensorContact.unsupported,
    this.rrIntervals = const [],
  });

  final DateTime time;
  final int beatsPerMinute;

  /// Hautkontakt laut Statusbit von 0x2A37 (PAR-008).
  final SensorContact contact;

  /// RR-Intervalle dieses Pakets, roh in 1/1024 s, in Sendereihenfolge
  /// (FR-0213). Leer, wenn das Gerät keine sendet. Zeitbezug: [time].
  final List<int> rrIntervals;
}

/// Akkustand in Prozent (optional, FR-0016).
class HeartRateBattery extends HeartRateEvent {
  const HeartRateBattery(super.deviceId, this.percent);

  final int percent;
}

/// Verbindung beendet oder abgebrochen. Danach kommt kein Ereignis mehr.
class HeartRateDisconnected extends HeartRateEvent {
  const HeartRateDisconnected(super.deviceId, {this.lost = false});

  /// `true`, wenn die Verbindung ungewollt endete.
  final bool lost;
}

/// Port: Herzfrequenzsensor (Bluetooth LE, Heart Rate Service).
abstract interface class HeartRateSensor {
  /// Sucht Geräte mit Heart Rate Service, solange jemand zuhört.
  Stream<HeartRateDevice> scan();

  /// Verbindet und liefert Ereignisse. Das Abbrechen des Abos trennt.
  Stream<HeartRateEvent> connect(String deviceId);
}

/// Port: Bluetooth des Pulssensors (FR-0226), unabhängig vom Sensortyp.
///
/// Nichts davon läuft beim Erzeugen; gelesen und beobachtet wird erst, wenn
/// ein Versuch ansteht (ADR-0006 Punkt 3).
abstract interface class BluetoothSwitch {
  /// `true`: eingeschaltet, `false`: ausgeschaltet, `null`: unbekannt. Darf
  /// werfen; der Aufrufer wertet das als unbekannt.
  Future<bool?> isOn();

  /// Wechsel des Zustands (`true` an, `false` aus), solange abonniert. Ein
  /// unbekannter Zustand erscheint nicht.
  Stream<bool> changes();

  /// Öffnet die Abfrage des Systems zum Einschalten. `true`, wenn Bluetooth
  /// danach eingeschaltet ist; `false` bei Ablehnung. Darf werfen.
  Future<bool> enable();
}
