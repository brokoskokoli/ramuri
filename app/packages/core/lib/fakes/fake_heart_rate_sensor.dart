import 'dart:async';

import '../ports/heart_rate_sensor.dart';

/// Herzfrequenzsensor mit beliebig vielen Fake-Geräten.
class FakeHeartRateSensor implements HeartRateSensor {
  final _found = StreamController<HeartRateDevice>.broadcast();
  final _connections = <String, StreamController<HeartRateEvent>>{};

  @override
  Stream<HeartRateDevice> scan() => _found.stream;

  /// Ein Gerät taucht in der Suche auf.
  void discover(HeartRateDevice d) => _found.add(d);

  /// Verbindungen, die gerade Abonnenten haben.
  Set<String> get connectedIds => {
    for (final e in _connections.entries)
      if (e.value.hasListener) e.key,
  };

  @override
  Stream<HeartRateEvent> connect(String deviceId) {
    late final StreamController<HeartRateEvent> c;
    c = StreamController<HeartRateEvent>(
      onListen: () => c.add(HeartRateConnected(deviceId)),
      // Nur die eigene Verbindung entfernen: ein Neuverbinden im
      // Disconnected-Ereignis hat sie schon ersetzt.
      onCancel: () {
        if (identical(_connections[deviceId], c)) _connections.remove(deviceId);
      },
    );
    _connections[deviceId] = c;
    return c.stream;
  }

  void _send(String id, HeartRateEvent e) {
    final c = _connections[id];
    if (c == null || !c.hasListener) {
      throw StateError('Gerät $id ist nicht verbunden');
    }
    c.add(e);
  }

  void emitReading(String id, DateTime time, int bpm) =>
      _send(id, HeartRateReading(id, time, bpm));

  void emitBattery(String id, int percent) =>
      _send(id, HeartRateBattery(id, percent));

  /// Ungewollter Abbruch: meldet [HeartRateDisconnected] und schließt.
  Future<void> drop(String id) async {
    final c = _connections[id];
    _send(id, HeartRateDisconnected(id, lost: true));
    await c!.close();
  }
}

/// Bluetooth-Schalter für Tests (FR-0226): Zustand setzen, Lesen und
/// Einschalten zählen, Lesefehler und ausbleibende Antwort simulieren.
class FakeBluetoothSwitch implements BluetoothSwitch {
  FakeBluetoothSwitch([this._on = true]);

  bool? _on;
  final _changes = StreamController<bool>.broadcast();

  /// Anzahl der Lesevorgänge ([isOn]).
  int reads = 0;

  /// Anzahl der Abfragen zum Einschalten ([enable]).
  int enableRequests = 0;

  /// Lesen wirft.
  bool readThrows = false;

  /// Lesen antwortet nie.
  bool readHangs = false;

  /// Antwort des Nutzers auf die Abfrage zum Einschalten.
  bool acceptEnable = true;

  /// Die Abfrage zum Einschalten wirft.
  bool enableThrows = false;

  bool? get on => _on;

  /// Jemand beobachtet die Wechsel.
  bool get watched => _changes.hasListener;

  /// Setzt den Zustand; ein Wechsel nach an/aus wird gemeldet.
  set on(bool? value) {
    final old = _on;
    _on = value;
    if (value != null && value != old) _changes.add(value);
  }

  /// Setzt den Zustand, ohne einen Wechsel zu melden (Meldung verspätet).
  void setQuietly(bool? value) => _on = value;

  @override
  Future<bool?> isOn() {
    reads++;
    if (readThrows) return Future.error(StateError('Bluetooth unlesbar'));
    if (readHangs) return Completer<bool?>().future;
    return Future.value(_on);
  }

  @override
  Stream<bool> changes() => _changes.stream;

  @override
  Future<bool> enable() async {
    enableRequests++;
    if (enableThrows) throw StateError('Abfrage gescheitert');
    if (!acceptEnable) return false;
    on = true;
    return true;
  }
}
