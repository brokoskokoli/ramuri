import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/foundation.dart';

import 'run_heart_rate.dart';

/// Zustand der Verbindung zu einem Gerät.
enum SensorLinkState {
  /// Nicht verbunden (bewusst getrennt oder noch nie verbunden).
  idle,

  /// Verbindung wird aufgebaut.
  connecting,

  /// Verbunden; Werte kommen.
  connected,

  /// Verbindung abgebrochen (FR-0017); die App verbindet dasselbe Gerät neu.
  reconnecting,
}

/// Hinweis zur Sensorverwaltung (FR-0035): nie ein Absturz.
enum SensorProblem {
  /// Bluetooth-Rechte fehlen oder wurden verweigert.
  permissionDenied,

  /// Suche nicht möglich, obwohl Bluetooth nicht als ausgeschaltet gilt
  /// (Fehler des Adapters). Ausgeschaltetes Bluetooth zeigt
  /// [SensorConnectionStatus.bluetoothOff].
  bluetoothUnavailable,

  /// Das Gerät ließ sich nicht verbinden.
  connectFailed,
}

/// Verbindungsstand des Sensordienstes (FR-0226). Gelten mehrere, gewinnt
/// der frühere Wert dieser Aufzählung.
enum SensorConnectionStatus {
  /// Mindestens ein Gerät ist verbunden.
  connected,

  /// Bluetooth ist aus; ein Versuch oder eine Suche ist zurückgehalten.
  bluetoothOff,

  /// Ein Gerät verbindet oder verbindet nach einem Abbruch neu.
  connecting,

  /// Der letzte Versuch endete mit der Frist PAR-250 ohne Verbindung.
  notFound,

  /// Nichts davon.
  none,
}

/// Seite, die ein automatisches Verbinden auslöst (FR-0226).
enum AutoConnectSource {
  /// „Lauf vorbereiten“ ([SensorManager.connectForRun]).
  runFlow,

  /// Einstieg der Tagesmessung ([SensorManager.connectBestKnown]).
  morning,
}

/// Ein Gerät aus Suche oder Speicher mit seinem Live-Stand.
class SensorEntry {
  const SensorEntry({
    required this.id,
    this.name,
    this.known = false,
    this.preferred = false,
    this.state = SensorLinkState.idle,
    this.bpm,
    this.batteryPercent,
    this.heldForBluetooth = false,
  });

  final String id;
  final String? name;
  final bool known;
  final bool preferred;
  final SensorLinkState state;

  /// Letzter Pulswert; nur bei verbundenem Gerät, sonst `null`.
  final int? bpm;

  /// Nur wenn das Gerät einen Akkustand gemeldet hat (FR-0016).
  final int? batteryPercent;

  /// Ein Versuch für dieses Gerät wartet auf eingeschaltetes Bluetooth
  /// (FR-0226); [state] ist dann [SensorLinkState.idle].
  final bool heldForBluetooth;
}

/// App-weiter Sensordienst (WP07 Teil C): hält die Verbindungen, speist den
/// [HeartRateSourceSelector], kennt Puls und Batterie, speichert bekannte
/// Geräte und das bevorzugte Gerät.
///
/// Beim Erzeugen und beim Anbinden des Speichers wird der Sensor nicht
/// angefasst; Rechte werden erst bei [startScan] und [connect] angefragt
/// (ADR-0006 Punkt 3).
class SensorManager extends ChangeNotifier {
  SensorManager({
    required this.sensor,
    required this.clock,
    this.requestPermissions,
    this.reconnectDelay = defaultReconnectDelay,
    this.bluetooth,
    this.bluetoothGranted,
  });

  /// Pause zwischen dem Ende eines Verbindungsversuchs und dem nächsten
  /// (Vorschlag, OQ-0064). Der Takt ist länger: Ein Versuch zu einem Gerät
  /// außer Reichweite endet erst nach dem `connectTimeout` des Adapters
  /// (höchstens PAR-250).
  static const defaultReconnectDelay = Duration(seconds: 5);

  /// Höchste Wartezeit auf das Lesen des Bluetooth-Zustands (Richtwert,
  /// FR-0226); danach gilt er als unbekannt, also eingeschaltet.
  static const bluetoothReadTimeout = Duration(seconds: 2);

  final HeartRateSensor sensor;
  final Clock clock;

  /// Fragt die Bluetooth-Rechte; `null`, wenn der Sensor keine braucht.
  final Future<void> Function()? requestPermissions;

  /// Pause zwischen zwei Versuchen, dasselbe Gerät neu zu verbinden (OQ-0064);
  /// die Dauer des Versuchs selbst kommt dazu, siehe [defaultReconnectDelay].
  final Duration reconnectDelay;

  /// Bluetooth des Sensors (FR-0226): Lesen vor jeder Suche und jedem
  /// Versuch, Wechsel, Einschalten. `null`: der Sensor kennt kein Bluetooth;
  /// es gilt als eingeschaltet.
  final BluetoothSwitch? bluetooth;

  /// Liest nur, ob die Bluetooth-Rechte schon erteilt sind (keine Abfrage beim
  /// Nutzer). `null`: nicht lesbar; dann gilt der Sensor als rechtefrei, wenn
  /// [requestPermissions] `null` ist (Test-Sensor), sonst als nicht erteilt.
  final Future<bool> Function()? bluetoothGranted;

  /// App-weite Quellenwahl außerhalb eines Laufs (Anzeige in der Verwaltung,
  /// Bevorzugung). Sie wird nie gesperrt oder geschlossen. Jeder Lauf bekommt
  /// über [beginRun] einen eigenen Selector.
  final HeartRateSourceSelector selector = HeartRateSourceSelector();

  final _runs = <RunHeartRate>[];

  KnownDeviceStore? _store;
  SettingsStore? _settings;

  /// Gespeicherte Wahl des Pulssensors für den Lauf (FR-0227); `null` =
  /// „Automatisch“.
  String? _runDevice;

  /// Laufende Suche von „Automatisch“ (FR-0227).
  _RunSearch? _search;

  /// „Automatisch“ sucht oder beginnt gerade den einen Versuch.
  bool _runSearching = false;

  /// Zählt Abbrüche von [connectForRun] (Wahl, Suche von Hand, Verbinden von
  /// Hand, Schließen der Seite); ein Lauf, der vorher begann, endet still.
  int _runGen = 0;
  Future<void>? _runTask;
  List<KnownDevice> _known = const [];
  final _found = <String, String?>{};
  final _conns = <String, _Conn>{};
  final _readings = StreamController<HeartRateReading>.broadcast();
  StreamSubscription<HeartRateDevice>? _scanSub;
  bool _scanning = false;
  SensorProblem? _problem;
  bool _permitted = false;
  bool _disposed = false;
  bool _scanStarting = false;

  /// Zuletzt gelesener oder gemeldeter Zustand war „aus“ (FR-0226).
  bool _bluetoothOff = false;

  /// Eine Suche wurde bei ausgeschaltetem Bluetooth nicht begonnen oder
  /// beendet; sie startet nach dem Einschalten nicht von selbst.
  bool _scanHeld = false;

  /// Zurückgehaltene automatische Auslöser (FR-0226).
  final _heldAuto = <AutoConnectSource>{};

  /// Der letzte Versuch endete mit der Frist PAR-250.
  bool _notFound = false;

  StreamSubscription<bool>? _bluetoothSub;

  /// Werte der aktiven Quelle (nur dieses eine Gerät, FR-0019).
  Stream<HeartRateReading> get activeReadings => _readings.stream;

  /// Beginnt die Pulsquelle eines Laufs (WP07 Teil D): eigener, sofort
  /// gesperrter Selector aus den jetzt verbundenen Geräten. Er fasst den Sensor
  /// nicht an und fragt keine Rechte ab. [RunHeartRate.close] beendet ihn.
  RunHeartRate beginRun() {
    final run = RunHeartRate.start(this);
    _runs.add(run);
    // Während einer Aufzeichnung verbindet ein abgebrochenes Gerät ohne Frist
    // neu (FR-0017, PAR-250).
    for (final c in _conns.values) {
      if (c.everConnected && c.state == SensorLinkState.reconnecting) {
        _clearDeadline(c);
      }
    }
    return run;
  }

  /// Anzahl der noch offenen Läufe (nur für Tests: Leck in `_runs`).
  @visibleForTesting
  int get openRuns => _runs.length;

  /// Vom Lauf beim Schließen aufgerufen. Ohne offene Aufzeichnung endet ein
  /// laufendes Neuverbinden nach der Frist PAR-250 ab jetzt.
  void endRun(RunHeartRate run) {
    if (!_runs.remove(run) || _runs.isNotEmpty) return;
    _conns.forEach((id, c) {
      if (c.wanted && c.state == SensorLinkState.reconnecting) {
        _startDeadline(c, id);
      }
    });
  }

  /// Ein gewolltes Gerät verbindet gerade neu oder wartet auf den nächsten
  /// Versuch (nach Abbruch, FR-0017), auch auf eingeschaltetes Bluetooth.
  bool get isRecovering => _conns.values.any(
    (c) =>
        c.wanted &&
        (c.state == SensorLinkState.reconnecting || c.hold == _Hold.reconnect),
  );

  bool get scanning => _scanning;
  SensorProblem? get problem => _problem;

  /// Der eine Verbindungsstand (FR-0226); jeder Wechsel meldet
  /// [notifyListeners].
  SensorConnectionStatus get connectionStatus {
    final states = [for (final c in _conns.values) c.state];
    if (states.contains(SensorLinkState.connected)) {
      return SensorConnectionStatus.connected;
    }
    if (_bluetoothOff && _hasHold) return SensorConnectionStatus.bluetoothOff;
    if (_runSearching ||
        states.contains(SensorLinkState.connecting) ||
        states.contains(SensorLinkState.reconnecting)) {
      return SensorConnectionStatus.connecting;
    }
    if (_notFound) return SensorConnectionStatus.notFound;
    return SensorConnectionStatus.none;
  }

  bool get _hasHold =>
      _scanHeld ||
      _heldAuto.isNotEmpty ||
      _conns.values.any((c) => c.hold != null);

  /// Kennungen der verbundenen Geräte.
  Set<String> get connectedIds => {
    for (final e in _conns.entries)
      if (e.value.state == SensorLinkState.connected) e.key,
  };

  /// Bekannte Geräte (nach Hinzufügen sortiert).
  List<SensorEntry> get knownEntries => [
    for (final k in _known) _entry(k.deviceId),
  ];

  /// Gefundene, noch unbekannte Geräte.
  List<SensorEntry> get foundEntries => [
    for (final id in _found.keys)
      if (!_known.any((k) => k.deviceId == id)) _entry(id),
  ];

  SensorEntry _entry(String id) {
    KnownDevice? k;
    for (final d in _known) {
      if (d.deviceId == id) k = d;
    }
    final c = _conns[id];
    final live = c?.state == SensorLinkState.connected;
    return SensorEntry(
      id: id,
      name: k?.displayName ?? _found[id],
      known: k != null,
      preferred: k?.isPreferred ?? false,
      state: c?.state ?? SensorLinkState.idle,
      bpm: live ? c!.bpm : null,
      batteryPercent: live ? c!.battery : null,
      heldForBluetooth: c?.hold != null,
    );
  }

  /// Bindet den Speicher an und lädt bekannte Geräte und Bevorzugung, mit
  /// [settings] auch die Wahl des Pulssensors für den Lauf (FR-0227). Der
  /// Sensor bleibt unberührt (ADR-0006 Punkt 3).
  Future<void> attachStore(
    KnownDeviceStore store, {
    SettingsStore? settings,
  }) async {
    _store = store;
    if (settings != null) {
      _settings = settings;
      String? value;
      try {
        value = await settings.get(SettingKeys.runSensorDevice);
      } catch (_) {
        // Nicht lesbar: „Automatisch“.
      }
      if (_disposed) return;
      _runDevice = (value == null || value.isEmpty) ? null : value;
    }
    await reloadKnown();
  }

  /// Gewählter Pulssensor für den Lauf (FR-0227); `null` = „Automatisch“.
  /// Gilt nur, solange das Gerät gespeichert ist.
  String? get runDevice {
    final id = _runDevice;
    if (id == null || !_known.any((k) => k.deviceId == id)) return null;
    return id;
  }

  /// Speichert die Wahl des Pulssensors für den Lauf (`null` = „Automatisch“)
  /// und wendet sie sofort an (FR-0227): Ein bestimmtes Gerät wird als
  /// einziges verbunden, andere werden getrennt; bei „Automatisch“ bleibt ein
  /// verbundenes gespeichertes Gerät, sonst startet die Suche. Während einer
  /// offenen Aufzeichnung wird nur gespeichert (FR-0018, FR-0019).
  Future<void> chooseRunDevice(String? id) async {
    if (_disposed) return;
    final value = (id == null || id.isEmpty) ? null : id;
    _runDevice = value;
    final apply = _runs.isEmpty;
    if (apply) _stopRunSearch();
    _notify();
    await _writeRunDevice(value);
    if (!apply || _disposed || _runs.isNotEmpty) return;
    // Ein laufendes „Automatisch“ endet jetzt (abgebrochen); erst danach
    // gilt die neue Wahl.
    manualSelection();
    final pending = _runTask;
    if (pending != null) await pending;
    if (_disposed || _runs.isNotEmpty) return;
    await connectForRun();
  }

  /// Schreibt die Wahl; ein Fehler bleibt still (wie [_markUsed]), die Wahl
  /// gilt dann bis zum Neustart.
  Future<void> _writeRunDevice(String? id) async {
    final settings = _settings;
    if (settings == null) return;
    try {
      await settings.set(
        SettingKeys.runSensorDevice,
        id ?? '',
        at: clock.now(),
      );
    } catch (_) {
      // Still, siehe oben.
    }
  }

  Future<void> reloadKnown() async {
    final store = _store;
    if (store == null) return;
    final list = await store.list();
    if (_disposed) return;
    _known = list;
    // Gewähltes Gerät gelöscht: wieder „Automatisch“ (FR-0227).
    final chosen = _runDevice;
    if (chosen != null && !list.any((k) => k.deviceId == chosen)) {
      _runDevice = null;
      unawaited(_writeRunDevice(null));
    }
    // Gerät ohne Eintrag (Speicher gelöscht): trennen und nicht neu verbinden.
    // Ein Gerät, das gerade erst verbindet (noch ohne Abo), ist ausgenommen.
    for (final id in _conns.keys.toList()) {
      final c = _conns[id]!;
      final pending =
          c.starting || c.sub == null && c.state == SensorLinkState.connecting;
      if (!pending && !list.any((k) => k.deviceId == id)) disconnect(id);
    }
    String? pref;
    for (final k in list) {
      if (k.isPreferred) pref = k.deviceId;
    }
    selector.setPreferred(pref, clock.now());
    _notify();
  }

  /// Sucht Geräte. Fragt zuerst die Rechte ab (ohne sie bleibt ein Hinweis
  /// in [problem]), dann liest es Bluetooth: Ist es aus, beginnt keine Suche
  /// und der Stand ist [SensorConnectionStatus.bluetoothOff] (FR-0226).
  Future<void> startScan() async {
    // Die Suche von Hand hat Vorrang vor „Automatisch“ (eine Suche je App).
    _stopRunSearch();
    if (_scanning || _scanStarting) return;
    _scanStarting = true;
    _problem = null;
    _found.clear();
    _scanHeld = false;
    _notify();
    try {
      if (!await _ensurePermissions()) return;
      if (_disposed) return;
      if (!await _bluetoothOn()) {
        _bluetoothOff = true;
        _scanHeld = true;
        return;
      }
      if (_disposed) return;
    } finally {
      _scanStarting = false;
      _notify();
    }
    _scanning = true;
    try {
      _scanSub = sensor.scan().listen(
        (d) {
          _found[d.id] = d.name;
          _notify();
        },
        onError: (Object _) => unawaited(_scanFailed()),
        onDone: _stopScanState,
      );
    } catch (_) {
      unawaited(_scanFailed());
    }
    _notify();
  }

  /// Die Suche scheiterte: bei ausgeschaltetem Bluetooth dessen Stand, sonst
  /// der Hinweis wie bisher.
  Future<void> _scanFailed() async {
    _stopScanState();
    final on = await _bluetoothOn();
    if (_disposed || _scanning) return;
    if (on) {
      _problem = SensorProblem.bluetoothUnavailable;
    } else {
      _bluetoothOff = true;
      _scanHeld = true;
    }
    _notify();
  }

  void stopScan() {
    if (!_scanning) return;
    _stopScanState();
  }

  void _stopScanState() {
    _scanSub?.cancel();
    _scanSub = null;
    _scanning = false;
    _notify();
  }

  Future<bool> _ensurePermissions() async {
    final request = requestPermissions;
    if (request == null || _permitted) return true;
    try {
      await request();
      _permitted = true;
      if (_problem == SensorProblem.permissionDenied) _problem = null;
      return true;
    } catch (_) {
      _problem = SensorProblem.permissionDenied;
      return false;
    }
  }

  /// Liest Bluetooth (FR-0226). Ohne Leser, bei einem Fehler oder ohne
  /// Antwort in [bluetoothReadTimeout] gilt es als eingeschaltet.
  Future<bool> _bluetoothOn() async {
    final b = bluetooth;
    if (b == null) return true;
    try {
      return await b.isOn().timeout(bluetoothReadTimeout) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Öffnet die Abfrage zum Einschalten (FR-0226). Ohne Rechte fragt es sie
  /// zuerst ab; verweigert bleibt der Hinweis dazu. Abgelehnt oder
  /// gescheitert: Stand unverändert, kein Fehler. Angenommen: der
  /// zurückgehaltene Versuch läuft von selbst.
  Future<void> enableBluetooth() async {
    if (_disposed) return;
    if (!await _ensurePermissions()) {
      _notify();
      return;
    }
    final b = bluetooth;
    if (b == null || _disposed) return;
    bool on;
    try {
      on = await b.enable();
    } catch (_) {
      return;
    }
    if (on) _onBluetooth(true);
  }

  /// Das Schließen der auslösenden Seite (FR-0226): Ohne offene Aufzeichnung
  /// verfällt deren zurückgehaltener automatischer Versuch.
  void releaseAutoConnect(AutoConnectSource source) {
    if (_runs.isNotEmpty) return;
    if (source == AutoConnectSource.runFlow) _stopRunSearch();
    if (_heldAuto.remove(source)) _notify();
  }

  /// Wechsel des Bluetooth-Zustands, solange er beobachtet wird.
  void _onBluetooth(bool on) {
    if (_disposed) return;
    if (!on) return _bluetoothWentOff();
    if (!_bluetoothOff && !_hasHold) return;
    _bluetoothOff = false;
    _scanHeld = false;
    final autos = Set.of(_heldAuto);
    _heldAuto.clear();
    _conns.forEach((id, c) {
      final hold = c.hold;
      if (hold == null) return;
      c.hold = null;
      if (hold == _Hold.reconnect) {
        c.state = SensorLinkState.reconnecting;
        if (_runs.isEmpty) _startDeadline(c, id);
      } else {
        c.state = SensorLinkState.connecting;
        _notFound = false;
        _startDeadline(c, id);
      }
      _open(c, id);
    });
    _notify();
    for (final a in autos) {
      unawaited(switch (a) {
        AutoConnectSource.runFlow => connectForRun(),
        AutoConnectSource.morning => connectBestKnown(),
      });
    }
  }

  /// Bluetooth ging aus: Suche und Versuche enden, verbundene Geräte gelten
  /// als abgebrochen; alles wartet auf das Einschalten (FR-0226).
  void _bluetoothWentOff() {
    _bluetoothOff = true;
    if (_scanning) {
      _stopScanState();
      _scanHeld = true;
    }
    final search = _search;
    if (search != null) {
      _heldAuto.add(AutoConnectSource.runFlow);
      _endSearch(search, _SearchEnd.bluetoothOff);
    }
    _conns.forEach((id, c) {
      if (c.state == SensorLinkState.idle) return;
      final wasLive = c.state == SensorLinkState.connected;
      final sub = c.sub;
      c
        ..sub = null
        ..bpm = null
        ..battery = null
        ..gen += 1
        ..state = SensorLinkState.idle;
      c.timer?.cancel();
      c.timer = null;
      _clearDeadline(c);
      unawaited(sub?.cancel());
      if (c.wanted && c.everConnected) {
        c.hold = _Hold.reconnect;
        if (wasLive) {
          final lost = HeartRateDisconnected(id, lost: true);
          final r = selector.handle(lost, clock.now());
          if (r != null && !_readings.isClosed) _readings.add(r);
          _feedRuns(lost);
        }
      } else if (c.silent) {
        c.wanted = false;
        final source = c.source;
        if (source != null) _heldAuto.add(source);
      } else {
        c
          ..wanted = false
          ..hold = _Hold.manual;
      }
    });
    _notify();
  }

  void _updateWatch() {
    final b = bluetooth;
    final need =
        !_disposed &&
        b != null &&
        (_scanning ||
            _search != null ||
            _hasHold ||
            _conns.values.any((c) => c.state != SensorLinkState.idle));
    if (need) {
      _bluetoothSub ??= b.changes().listen(
        _onBluetooth,
        onError: (Object _) {},
      );
    } else if (_bluetoothSub != null) {
      final sub = _bluetoothSub!;
      _bluetoothSub = null;
      unawaited(sub.cancel());
    }
  }

  void _startDeadline(_Conn c, String id) {
    c.deadline ??= Timer(heartRateConnectDeadline, () => _expire(c, id));
  }

  void _clearDeadline(_Conn c) {
    c.deadline?.cancel();
    c.deadline = null;
  }

  /// Frist PAR-250 abgelaufen: Versuch bzw. Neuverbinden endet, Stand
  /// „nicht gefunden“, das Gerät bleibt gespeichert (FR-0226, FR-0017).
  void _expire(_Conn c, String id) {
    c.deadline = null;
    if (_disposed || c.state == SensorLinkState.connected) return;
    if (c.state == SensorLinkState.idle) return;
    final sub = c.sub;
    c.timer?.cancel();
    c
      ..timer = null
      ..sub = null
      ..wanted = false
      ..everConnected = false
      ..state = SensorLinkState.idle
      ..bpm = null
      ..battery = null
      ..hold = null
      ..gen += 1;
    unawaited(sub?.cancel());
    _notFound = true;
    _notify();
  }

  bool _autoConnecting = false;

  /// Verbindet beim Öffnen von „Lauf vorbereiten“ und bei „Erneut
  /// versuchen“ höchstens ein gespeichertes Gerät nach der Wahl [runDevice]
  /// (FR-0227), aber nur, wenn die Bluetooth-Rechte schon erteilt sind und
  /// Bluetooth an ist (FR-0226); bei Bluetooth aus wird der Auslöser
  /// zurückgehalten und nach dem Einschalten nachgeholt.
  ///
  /// Bestimmtes Gerät: nur dieses, ohne Suche, still, Frist PAR-250; andere
  /// Geräte werden ohne offene Aufzeichnung getrennt. „Automatisch“: Ist ein
  /// gespeichertes Gerät verbunden, bleibt es; sonst sucht es kurz
  /// ([runSensorSearchDeadline]) und verbindet das erste gefundene der
  /// Reihenfolge ([runOrder]), wartet dabei höchstens [runSensorSearchWait]
  /// auf ein früheres. Fragt nie nach Rechten, setzt keinen Hinweis
  /// ([problem]) und wirft nie. Läuft schon ein Auto-Verbinden, passiert
  /// nichts.
  Future<void> connectForRun() {
    if (_autoConnecting || _disposed || _known.isEmpty) return Future.value();
    final task = _connectForRun();
    _runTask = task;
    return task.whenComplete(() {
      if (identical(_runTask, task)) _runTask = null;
    });
  }

  Future<void> _connectForRun() async {
    _autoConnecting = true;
    final gen = _runGen;
    bool stale() => _disposed || gen != _runGen;
    try {
      if (!await _hasPermissions()) return;
      if (stale()) return;
      // Rechte sind da: connect darf nicht mehr nachfragen.
      _permitted = true;
      const source = AutoConnectSource.runFlow;
      _heldAuto.remove(source);
      if (!await _bluetoothOn()) {
        if (!stale()) _holdAuto(source);
        return;
      }
      if (stale()) return;
      final fixed = runDevice;
      if (fixed != null) return await _connectFixed(fixed);
      await _connectAutomatic(gen);
    } catch (_) {
      // Stilles Verbinden: Fehler zeigt höchstens die Verwaltung.
    } finally {
      _autoConnecting = false;
      if (_runSearching) {
        _runSearching = false;
        _notify();
      }
    }
  }

  /// Feste Wahl (FR-0227): andere Geräte ohne offene Aufzeichnung trennen,
  /// dann nur [id] verbinden, falls es nicht schon verbindet.
  Future<void> _connectFixed(String id) async {
    if (_runs.isEmpty) {
      for (final other in _conns.keys.toList()) {
        if (other != id) disconnect(other);
      }
    }
    final c = _conns[id];
    if (c != null && (c.state != SensorLinkState.idle || c.starting)) return;
    final k = _known.firstWhere((x) => x.deviceId == id);
    await _connect(
      id,
      name: k.displayName,
      silent: true,
      source: AutoConnectSource.runFlow,
      bluetoothChecked: true,
    );
  }

  /// „Automatisch“ (FR-0227): kurze Suche, dann genau ein Versuch.
  Future<void> _connectAutomatic(int gen) async {
    bool stale() => _disposed || gen != _runGen;
    bool knownLive(Set<SensorLinkState> states) => _known.any((k) {
      final c = _conns[k.deviceId];
      return c != null && states.contains(c.state);
    });
    // Ein gespeichertes Gerät ist verbunden oder verbindet nach einem
    // Abbruch neu: Es bleibt.
    if (knownLive({SensorLinkState.connected, SensorLinkState.reconnecting})) {
      return;
    }
    // Eins verbindet gerade (z. B. von Hand): dessen Versuch abwarten.
    for (final e in _conns.entries.toList()) {
      if (e.value.state == SensorLinkState.connecting) {
        await _awaitAttempt(e.key);
        if (stale() || _anyLinkActive) return;
      }
    }
    if (stale() || _anyLinkActive) return;
    // Die Suche der Sensorverwaltung hat Vorrang (eine Suche je App).
    if (_scanning || _scanStarting) return;
    final order = runOrder;
    if (order.isEmpty) return;
    _notFound = false;
    _runSearching = true;
    final search = _RunSearch({
      for (var i = 0; i < order.length; i++) order[i].deviceId: i,
    });
    _search = search;
    _notify();
    search.deadline = Timer(runSensorSearchDeadline, () {
      _endSearch(
        search,
        search.best != null ? _SearchEnd.found : _SearchEnd.notFound,
      );
    });
    try {
      search.sub = sensor.scan().listen(
        (d) => _onSearchFound(search, d.id),
        onError: (Object _) => _endSearch(search, _searchStopped(search)),
        onDone: () => _endSearch(search, _searchStopped(search)),
      );
    } catch (_) {
      _endSearch(search, _SearchEnd.failed);
    }
    final (end, best) = await search.done.future;
    if (stale()) return;
    String? target;
    switch (end) {
      case _SearchEnd.found:
        target = best;
      case _SearchEnd.notFound:
        _notFound = true;
        _runSearching = false;
        _notify();
        return;
      case _SearchEnd.failed:
        // Keine Suche möglich: direkt das erste Gerät, wenn Bluetooth an ist.
        if (!await _bluetoothOn()) {
          if (!stale()) _holdAuto(AutoConnectSource.runFlow);
          return;
        }
        if (stale()) return;
        target = order.first.deviceId;
      case _SearchEnd.stopped:
      case _SearchEnd.bluetoothOff:
        return;
    }
    if (target == null) return;
    // Währenddessen vergessen (Löschen): nicht wieder anlegen.
    final k = _known.where((x) => x.deviceId == target).firstOrNull;
    if (k == null) return;
    await _connect(
      k.deviceId,
      name: k.displayName,
      silent: true,
      exclusive: true,
      source: AutoConnectSource.runFlow,
      bluetoothChecked: true,
    );
  }

  /// Ende des Stroms der Suche (Fehler oder vorzeitig): mit Fund verbinden,
  /// sonst ist keine Suche möglich.
  _SearchEnd _searchStopped(_RunSearch s) =>
      s.best != null ? _SearchEnd.found : _SearchEnd.failed;

  void _onSearchFound(_RunSearch s, String id) {
    if (s.done.isCompleted) return;
    final rank = s.rank[id];
    // Nicht gespeichert: ignorieren.
    if (rank == null) return;
    final best = s.best;
    if (best == null || rank < s.rank[best]!) s.best = id;
    if (rank == 0) return _endSearch(s, _SearchEnd.found);
    // Ein späteres Gerät: höchstens PAR-256 auf ein früheres warten.
    s.wait ??= Timer(
      runSensorSearchWait,
      () => _endSearch(s, _SearchEnd.found),
    );
  }

  void _endSearch(_RunSearch s, _SearchEnd end) {
    if (s.done.isCompleted) return;
    s.deadline?.cancel();
    s.wait?.cancel();
    unawaited(s.sub?.cancel());
    s.sub = null;
    if (identical(_search, s)) _search = null;
    if (end != _SearchEnd.found && end != _SearchEnd.failed) {
      _runSearching = false;
    }
    s.done.complete((end, s.best));
    _notify();
  }

  /// Beendet ein laufendes „Automatisch“ still (kein „nicht gefunden“).
  void _stopRunSearch() {
    _runGen++;
    final s = _search;
    if (s != null) _endSearch(s, _SearchEnd.stopped);
    if (_runSearching) {
      _runSearching = false;
      _notify();
    }
  }

  /// Reihenfolge von „Automatisch“ (FR-0227): das bevorzugte Gerät
  /// (FR-0014), dann die übrigen nach der letzten erfolgreichen Verbindung
  /// (jüngste zuerst), dann Geräte ohne Verbindung nach dem Hinzufügen
  /// (neueste zuerst).
  @visibleForTesting
  List<KnownDevice> get runOrder {
    final rest = _known.where((k) => !k.isPreferred).toList()
      ..sort((a, b) {
        final ta = a.lastUsedAt;
        final tb = b.lastUsedAt;
        if (ta != null && tb != null) return tb.compareTo(ta);
        if (ta != null) return -1;
        if (tb != null) return 1;
        return b.addedAt.compareTo(a.addedAt);
      });
    return [..._known.where((k) => k.isPreferred), ...rest];
  }

  /// Verbindet beim Öffnen der Morgenmessung genau ein bekanntes Gerät, ohne
  /// Rückfrage: das zuletzt genutzte ([KnownDevice.lastUsedAt]), sonst das
  /// bevorzugte. Es passiert nichts, wenn schon ein Gerät verbunden ist oder
  /// verbindet (auch von Hand), wenn ein Lauf offen ist (dessen Pulsquelle
  /// bleibt unberührt), wenn ein anderes Auto-Verbinden läuft oder die Rechte
  /// fehlen oder Bluetooth aus ist. Fragt nie nach Rechten und wirft nie.
  /// Endet, wenn der Versuch verbunden, gescheitert oder abgebrochen ist.
  Future<void> connectBestKnown() async {
    if (_autoConnecting || _disposed || _known.isEmpty) return;
    if (_runs.isNotEmpty || _anyLinkActive) return;
    _autoConnecting = true;
    _notify();
    try {
      if (!await _hasPermissions()) return;
      if (_disposed) return;
      _permitted = true;
      const source = AutoConnectSource.morning;
      _heldAuto.remove(source);
      if (!await _bluetoothOn()) {
        _holdAuto(source);
        return;
      }
      // Währenddessen von Hand verbunden, Lauf gestartet oder beendet.
      if (_disposed || _runs.isNotEmpty || _anyLinkActive) return;
      final k = _bestKnown();
      if (k == null) return;
      await _connect(
        k.deviceId,
        name: k.displayName,
        silent: true,
        exclusive: true,
        source: source,
        bluetoothChecked: true,
      );
      await _awaitAttempt(k.deviceId);
    } catch (_) {
      // Stilles Verbinden: Fehler zeigt höchstens die Verwaltung.
    } finally {
      _autoConnecting = false;
      _notify();
    }
  }

  void _holdAuto(AutoConnectSource source) {
    _bluetoothOff = true;
    _heldAuto.add(source);
    _notify();
  }

  /// Ein Auto-Verbinden (Lauf-Bildschirm oder Morgenmessung) läuft gerade.
  bool get autoConnecting => _autoConnecting;

  bool get _anyLinkActive =>
      _conns.values.any((c) => c.state != SensorLinkState.idle);

  KnownDevice? _bestKnown() {
    KnownDevice? last;
    for (final k in _known) {
      final t = k.lastUsedAt;
      if (t != null && (last == null || t.isAfter(last.lastUsedAt!))) last = k;
    }
    if (last != null) return last;
    for (final k in _known) {
      if (k.isPreferred) return k;
    }
    // Bestandsgeräte ohne Vermerk (vor der Migration): das zuletzt hinzugefügte.
    KnownDevice? newest;
    for (final k in _known) {
      if (newest == null || k.addedAt.isAfter(newest.addedAt)) newest = k;
    }
    return newest;
  }

  /// Vermerkt die erfolgreiche Verbindung als „zuletzt genutzt“.
  Future<void> _markUsed(String id) async {
    final store = _store;
    if (store == null) return;
    try {
      await store.markUsed(id, at: clock.now());
      await reloadKnown();
    } catch (_) {
      // Nur Komfort der Auto-Verbindung; Fehler bleibt still.
    }
  }

  Completer<void>? _attemptWait;
  String? _attemptWaitId;

  /// Wartet, bis der Versuch zu [id] verbunden oder beendet ist.
  Future<void> _awaitAttempt(String id) {
    final c = _conns[id];
    if (_disposed || c == null || _attemptEnded(c)) return Future.value();
    final w = _attemptWait = Completer<void>();
    _attemptWaitId = id;
    return w.future.whenComplete(() {
      if (identical(_attemptWait, w)) _attemptWait = null;
    });
  }

  bool _attemptEnded(_Conn c) =>
      c.state == SensorLinkState.connected || c.state == SensorLinkState.idle;

  void _checkAttemptWait() {
    final w = _attemptWait;
    if (w == null || w.isCompleted) return;
    final c = _conns[_attemptWaitId];
    if (c == null || _attemptEnded(c)) w.complete();
  }

  /// Der Nutzer hat von Hand eine Quelle gewählt: Das Warten auf das
  /// bevorzugte Gerät endet, die übrigen werden jetzt verbunden.
  void manualSelection() {
    final w = _attemptWait;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<bool> _hasPermissions() async {
    if (_permitted) return true;
    final read = bluetoothGranted;
    if (read == null) return requestPermissions == null;
    try {
      return await read();
    } catch (_) {
      return false;
    }
  }

  /// Merkt das Gerät als bekannt (FR-0013) und verbindet es. Eine laufende
  /// Suche von „Automatisch“ endet still (FR-0227).
  Future<void> connect(String id, {String? name}) {
    _stopRunSearch();
    return _connect(id, name: name, silent: false);
  }

  /// Reihenfolge: Rechte, Speicher, Bluetooth (FR-0226), erst dann
  /// „verbindet“ und Frist PAR-250. Bei ausgeschaltetem Bluetooth wartet der
  /// Versuch auf das Einschalten; der Sensor wird nicht gefragt.
  Future<void> _connect(
    String id, {
    String? name,
    required bool silent,
    bool exclusive = false,
    AutoConnectSource? source,
    bool bluetoothChecked = false,
  }) async {
    assert(!silent || bluetoothChecked, 'stille Auslöser lesen selbst');
    final existing = _conns[id];
    if (existing != null &&
        (existing.state != SensorLinkState.idle || existing.starting)) {
      return;
    }
    if (!silent) {
      _problem = null;
      _notFound = false;
    }
    // Vor dem ersten await als beginnend markieren: ein Doppeltipp startet
    // keinen zweiten Versuch. „Trennen“ erhöht [_Conn.gen].
    final c = existing ?? (_conns[id] = _Conn());
    final gen = ++c.gen;
    c
      ..starting = true
      ..hold = null
      ..silent = silent
      ..source = source;
    _notify();
    try {
      if (!await _ensurePermissions()) return;
      if (_disposed || c.gen != gen) return;
      final store = _store;
      if (store != null) {
        await store.upsert(
          id,
          displayName: name ?? _found[id],
          at: clock.now(),
        );
        await reloadKnown();
      }
      // Währenddessen getrennt oder gelöscht: nicht doch noch verbinden.
      if (_disposed || c.gen != gen) return;
      // Automatische Auslöser lesen Bluetooth selbst ([bluetoothChecked]) und
      // halten bei „aus“ ihre Seite zurück; hier bleibt nur „von Hand“.
      if (!bluetoothChecked && !await _bluetoothOn()) {
        if (_disposed || c.gen != gen) return;
        _bluetoothOff = true;
        c.hold = _Hold.manual;
        return;
      }
      if (_disposed || c.gen != gen) return;
      // Auto-Verbinden: Hat der Nutzer währenddessen von Hand ein anderes
      // Gerät gestartet, entsteht keine zweite Verbindung.
      if (exclusive &&
          _conns.entries.any(
            (e) =>
                e.key != id &&
                (e.value.state != SensorLinkState.idle || e.value.starting),
          )) {
        return;
      }
      c.state = SensorLinkState.connecting;
      _notFound = false;
      _startDeadline(c, id);
      _open(c, id);
    } finally {
      c.starting = false;
      _notify();
    }
  }

  void _open(_Conn c, String id) {
    c
      ..wanted = true
      ..hold = null
      ..state = c.everConnected
          ? SensorLinkState.reconnecting
          : SensorLinkState.connecting
      ..timer?.cancel();
    c.timer = null;
    c.sub?.cancel();
    late final StreamSubscription<HeartRateEvent> sub;
    sub = sensor
        .connect(id)
        .listen(
          (e) => _onEvent(c, id, e),
          onError: (Object _) => _onFailure(c, id, sub),
          onDone: () => _onEnded(c, id, sub),
        );
    c.sub = sub;
    _notify();
  }

  void _onEvent(_Conn c, String id, HeartRateEvent e) {
    if (e is HeartRateConnected) {
      unawaited(_markUsed(id));
      _clearDeadline(c);
      _notFound = false;
      c
        ..state = SensorLinkState.connected
        ..everConnected = true
        ..bpm = null
        ..battery = null;
    } else if (e is HeartRateReading) {
      c.bpm = e.beatsPerMinute;
    } else if (e is HeartRateBattery) {
      c.battery = e.percent;
    } else if (e is HeartRateDisconnected) {
      if (e.lost) {
        _lost(c, id, alreadyReported: true);
      }
      return _feed(e);
    }
    _feed(e);
  }

  void _feed(HeartRateEvent e) {
    final r = selector.handle(e, clock.now());
    if (r != null && !_readings.isClosed) _readings.add(r);
    _feedRuns(e);
    _notify();
  }

  void _feedRuns(HeartRateEvent e) {
    for (final run in List.of(_runs)) {
      run.handle(e);
    }
  }

  /// Verbindung verloren (Strom meldete es oder endete ohne Abschluss).
  void _lost(_Conn c, String id, {required bool alreadyReported}) {
    final wasLive = c.state == SensorLinkState.connected;
    c.bpm = null;
    c.battery = null;
    c.sub?.cancel();
    c.sub = null;
    if (!c.wanted) {
      c.state = SensorLinkState.idle;
      _clearDeadline(c);
      return;
    }
    if (wasLive && !alreadyReported) {
      final lost = HeartRateDisconnected(id, lost: true);
      selector.handle(lost, clock.now());
      _feedRuns(lost);
    }
    c.state = SensorLinkState.reconnecting;
    // Ohne offene Aufzeichnung endet das Neuverbinden nach PAR-250 ab dem
    // Abbruch; ein weiterer gescheiterter Versuch verlängert die Frist nicht.
    if (_runs.isEmpty) _startDeadline(c, id);
    c.timer?.cancel();
    c.timer = Timer(reconnectDelay, () => unawaited(_reopen(c, id)));
  }

  /// Nächster Versuch des Neuverbindens; bei ausgeschaltetem Bluetooth wartet
  /// er auf das Einschalten, die Frist ruht (FR-0226).
  Future<void> _reopen(_Conn c, String id) async {
    c.timer = null;
    if (_disposed || !c.wanted) return;
    final gen = c.gen;
    final on = await _bluetoothOn();
    if (_disposed ||
        !c.wanted ||
        c.gen != gen ||
        c.state != SensorLinkState.reconnecting ||
        c.sub != null) {
      return;
    }
    if (on) return _open(c, id);
    _bluetoothOff = true;
    _clearDeadline(c);
    c
      ..state = SensorLinkState.idle
      ..hold = _Hold.reconnect;
    _notify();
  }

  void _onFailure(_Conn c, String id, StreamSubscription<void> sub) {
    if (!identical(c.sub, sub)) return;
    if (c.everConnected) {
      _lost(c, id, alreadyReported: false);
    } else {
      _clearDeadline(c);
      c
        ..wanted = false
        ..state = SensorLinkState.idle
        ..sub = null;
      if (!c.silent) _problem = SensorProblem.connectFailed;
      unawaited(_failedWhileOff(c, id));
    }
    _notify();
  }

  /// Ist Bluetooth nach einem gescheiterten Versuch aus, ist das der Grund:
  /// der Versuch wartet auf das Einschalten statt „fehlgeschlagen“ (FR-0226).
  Future<void> _failedWhileOff(_Conn c, String id) async {
    final b = bluetooth;
    if (b == null) return;
    final gen = c.gen;
    final silent = c.silent;
    final source = c.source;
    if (await _bluetoothOn()) return;
    if (_disposed ||
        c.gen != gen ||
        c.starting ||
        c.state != SensorLinkState.idle) {
      return;
    }
    _bluetoothOff = true;
    if (silent) {
      if (source != null) _heldAuto.add(source);
    } else {
      if (_problem == SensorProblem.connectFailed) _problem = null;
      c.hold = _Hold.manual;
    }
    _notify();
  }

  void _onEnded(_Conn c, String id, StreamSubscription<void> sub) {
    if (!identical(c.sub, sub)) return;
    if (c.state == SensorLinkState.connected ||
        c.state == SensorLinkState.reconnecting) {
      _lost(c, id, alreadyReported: false);
    } else {
      _clearDeadline(c);
      c
        ..state = SensorLinkState.idle
        ..wanted = false
        ..sub = null;
    }
    _notify();
  }

  /// Trennt bewusst (FR-0012): danach keine Werte, kein Neuverbinden.
  /// Ein auf Bluetooth wartender Versuch verfällt (FR-0226).
  void disconnect(String id) {
    final c = _conns[id];
    if (c == null ||
        !c.wanted &&
            c.state == SensorLinkState.idle &&
            c.hold == null &&
            !c.starting) {
      return;
    }
    final wasLive = c.state == SensorLinkState.connected;
    c
      ..wanted = false
      ..hold = null
      ..gen += 1
      ..timer?.cancel();
    c.timer = null;
    _clearDeadline(c);
    final sub = c.sub;
    c.sub = null;
    c
      ..state = SensorLinkState.idle
      ..bpm = null
      ..battery = null
      ..everConnected = false;
    unawaited(sub?.cancel());
    if (wasLive) _feed(HeartRateDisconnected(id));
    _notify();
  }

  /// Macht das Gerät zum bevorzugten oder hebt die Festlegung auf (FR-0014).
  Future<void> setPreferred(String? id) async {
    final store = _store;
    if (store == null) return;
    await store.setPreferred(id);
    await reloadKnown();
  }

  void _notify() {
    _checkAttemptWait();
    _updateWatch();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    manualSelection();
    final search = _search;
    if (search != null) _endSearch(search, _SearchEnd.stopped);
    _scanSub?.cancel();
    _bluetoothSub?.cancel();
    _bluetoothSub = null;
    for (final c in _conns.values) {
      c.wanted = false;
      c.timer?.cancel();
      c.deadline?.cancel();
      c.sub?.cancel();
    }
    for (final run in List.of(_runs)) {
      run.close();
    }
    _readings.close();
    super.dispose();
  }
}

class _Conn {
  SensorLinkState state = SensorLinkState.idle;
  bool wanted = false;
  bool everConnected = false;

  /// Automatischer Versuch (Teil E): ein Scheitern setzt keinen Hinweis.
  bool silent = false;

  /// Auslösende Seite eines automatischen Versuchs.
  AutoConnectSource? source;

  /// Rechte, Speicher und Bluetooth werden gerade geprüft.
  bool starting = false;

  /// Zählt Trennen und Abbrüche; ein Versuch, der vorher begann, endet still.
  int gen = 0;

  /// Wartet auf eingeschaltetes Bluetooth (FR-0226).
  _Hold? hold;
  int? bpm;
  int? battery;
  StreamSubscription<HeartRateEvent>? sub;

  /// Pause bis zum nächsten Versuch des Neuverbindens.
  Timer? timer;

  /// Frist PAR-250 des Versuchs bzw. des Neuverbindens.
  Timer? deadline;
}

/// Art eines auf Bluetooth wartenden Versuchs.
enum _Hold { manual, reconnect }

/// Wie die Suche von „Automatisch“ endete.
enum _SearchEnd {
  /// Ein gespeichertes Gerät gefunden ([_RunSearch.best]).
  found,

  /// Frist PAR-250 ohne gespeichertes Gerät.
  notFound,

  /// Fehler oder vorzeitiges Ende des Stroms ohne Fund.
  failed,

  /// Still beendet (Wahl, Suche oder Verbinden von Hand, Seite geschlossen).
  stopped,

  /// Bluetooth ging aus; der Auslöser ist zurückgehalten.
  bluetoothOff,
}

/// Laufende Suche von „Automatisch“ (FR-0227).
class _RunSearch {
  _RunSearch(this.rank);

  /// Platz jedes gespeicherten Geräts in der Reihenfolge, 0 = erstes.
  final Map<String, int> rank;
  final done = Completer<(_SearchEnd, String?)>();
  StreamSubscription<HeartRateDevice>? sub;
  Timer? deadline;

  /// Wartezeit PAR-256 ab dem ersten Fund eines späteren Geräts.
  Timer? wait;

  /// Frühestes gefundenes Gerät der Reihenfolge.
  String? best;
}
