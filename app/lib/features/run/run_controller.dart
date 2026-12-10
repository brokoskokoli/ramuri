import 'dart:async';

import 'package:core/core.dart';
import 'package:flutter/foundation.dart';

import '../sensors/run_heart_rate.dart';
import 'voice_texts.dart';

/// Einordnung der Herzfrequenzzone für die Anzeige (FR-0026, OQ-0012).
enum LiveZoneKind { zone, belowZone1, noHeartRate, noBasis }

class LiveZone {
  const LiveZone(this.kind, {this.zone, this.aboveHint = false});

  final LiveZoneKind kind;

  /// 1-basiert, nur bei [LiveZoneKind.zone].
  final int? zone;

  /// Puls über 100 % der Reserve (FR-0062).
  final bool aboveHint;
}

/// Führt einen Lauf im Vordergrund: verbindet [RunRecorder] mit Standortquelle,
/// Pulsquelle und dem Anzeigetakt. Die Oberfläche liest nur [snapshot],
/// [preprocessing] und die abgeleiteten Getter.
///
/// Es gehen keine Messwerte in Logs; Fehler tragen nur ihre Art.
class RunController extends ChangeNotifier {
  RunController({
    required this.clock,
    required this.storage,
    required this.location,
    required this.algorithms,
    this.sensors,
    this.service,
    this.cadence,
    this.resumeRunId,
    this.initialAutoPause,
    this.mode = RunMode.gps,
    this.sport,
    this.startBeltSpeedMetersPerSecond,
    this.startInclinePercent,
    this.tickEvery = const Duration(seconds: 1),
    this.serialize,
    this.voice,
    this.voiceTexts,
    this.guidedSegments,
    this.guidedKind,
    this.recentEasyRuns = recentEasyRunExposures,
    this.offload = inlineOffload,
    RunRecorder? recorder,
  }) : _recorder =
           recorder ??
           RunRecorder(
             clock: clock,
             runs: storage.runs,
             rawData: storage.rawData,
             markers: storage.markers,
           ) {
    _snapshot = _recorder.snapshot();
  }

  final Clock clock;
  final StorageSession storage;

  /// Algorithmen-Registry der App; die Werte nach dem Lauf rechnen mit ihr
  /// wie die Neuberechnung.
  final AlgorithmLookup algorithms;

  /// Wo die Vorverarbeitung des Laufs bei der Berechnung nach dem Lauf rechnet
  /// ([RunAnalyzer.offload]; in der App der eigene Isolate).
  final Offload offload;
  final LocationSource location;

  /// Pulsquelle dieses Laufs aus der Sensorverwaltung; sie wird mit dem Ende
  /// des Laufs geschlossen. Ohne Quelle `null`.
  final RunHeartRate? sensors;

  /// Sprachausgabe der Ansagen (WP24) und der Wortlaut dazu; ohne eines von
  /// beiden gibt es keine Ansagen. Fehler und Hängen der Sprachausgabe stören
  /// den Lauf nie.
  final VoicePort? voice;
  final VoiceTexts? voiceTexts;

  /// Abschnitte der geführten Einheit eines neuen Laufs (werden beim Start
  /// kopiert, Festlegung 3); `null` oder leer: freier Lauf. Beim Fortsetzen
  /// gilt der gespeicherte Schnappschuss.
  final List<PlanSegment>? guidedSegments;

  /// Art der Einheit eines neuen Laufs (für die Kopfzeile der Live-Seite).
  final PlanUnitKind? guidedKind;

  /// Die letzten lockeren Läufe für den Gehpausen-Hinweis (PAR-107); Vorgabe
  /// liest sie aus dem Speicher, Tests setzen eine Quelle.
  final Future<List<EasyRunExposure>> Function(
    StorageSession session, {
    required DateTime today,
  })
  recentEasyRuns;
  final Duration tickEvery;

  /// Dienst, der den Prozess während des Laufs hält (WP08); `null` ohne Dienst.
  final RecordingServicePort? service;

  /// Schrittsensor des Telefons (FR-0202); `null` ohne Sensor-Anbindung.
  final CadenceSensor? cadence;

  /// Ist gesetzt, setzt [start] diesen unterbrochenen Lauf fort (FR-0193),
  /// statt einen neuen anzulegen.
  final int? resumeRunId;

  /// Die auf der Seite „Lauf vorbereiten“ gewählte Autopause (FR-0210). Sie
  /// gilt für diesen Lauf, auch wenn das Merken scheitert. `null`: der
  /// gemerkte Wert aus dem Speicher gilt (Fortsetzen, FR-0193).
  final bool? initialAutoPause;

  /// Art des neuen Laufs (FR-0196). Beim Fortsetzen gilt die gespeicherte Art
  /// des Laufs, nicht dieser Wert.
  final RunMode mode;

  /// Sportart eines neuen Laufs mit [RunMode.sport] (FR-0221, Pflicht dort,
  /// sonst `null`). Beim Fortsetzen gilt die gespeicherte Sportart.
  final OtherSport? sport;

  /// Startgeschwindigkeit des Bands in m/s (Pflicht im Modus `treadmill`,
  /// FR-0196, K57) und optionale Steigung in %.
  final double? startBeltSpeedMetersPerSecond;
  final double? startInclinePercent;

  /// Reiht Schreiben von Werten hinter den Start und andere Neuberechnungen
  /// ein (siehe `RecalculationController.exclusive`); `null` = sofort.
  final Future<void> Function(Future<void> Function() action)? serialize;
  final RunRecorder _recorder;
  bool _calculationFailed = false;
  bool _calculationSettled = false;
  Future<void>? _calculation;

  Timer? _timer;
  StreamSubscription<LocationSample>? _locationSub;
  StreamSubscription<HeartRateReading>? _heartSub;
  StreamSubscription<CadenceReading>? _cadenceSub;
  CadenceAvailability? _cadenceAvailability;
  double? _cadence;
  Duration? _cadenceAt; // Monotonzeit des Empfangs
  bool _disposed = false;
  GuidanceAnnouncer? _announcer;
  bool _guidanceClosed = false;
  GuidedUnitSnapshot? _guided;
  DistanceUnit _distanceUnit = DistanceUnit.kilometers;

  late RecordingSnapshot _snapshot;
  RunPreprocessing? _pre;
  bool _autoPause = false;
  bool _startFailed = false;
  bool _startFailedResume = false;
  bool _startFailedService = false;
  bool _starting = false;
  bool _locationError = false;
  bool _serviceFailed = false;
  bool _voiceUnavailable = false;
  RecordingStartDeniedReason? _startDenied;
  bool _serviceWanted = false;
  bool _heartRateSeen = false;
  ResolvedHeartRate? _basis;
  FitnessParameters _fitness = const FitnessParameters.v5();

  RecordingSnapshot get snapshot => _snapshot;
  RunPreprocessing? get preprocessing => _pre;
  RecordingPhase get phase => _snapshot.phase;

  /// Gewünschter Stand der Autopause (auch vor dem Start gesetzt).
  bool get autoPause => _autoPause;

  /// Anlegen des Laufs scheiterte; ein erneuter [start] ist möglich.
  bool get startFailed => _startFailed;

  /// Das Fortsetzen eines unterbrochenen Laufs scheiterte (gleich an welcher
  /// Stelle): der bisher aufgezeichnete Teil bleibt gespeichert (FR-0193),
  /// ein erneutes Fortsetzen ist möglich.
  bool get startFailedResume => _startFailedResume;

  /// Der Start scheiterte am Hintergrunddienst des Laufbands.
  bool get startFailedService => _startFailedService;

  /// Der Laufbandlauf startete nicht, weil dem Dienst ein Recht fehlt (FR-0196,
  /// K57: ACTIVITY_RECOGNITION). Es wurde kein Lauf angelegt; ein erneuter
  /// [start] ist nach Erteilen des Rechts möglich. Sonst `null`.
  RecordingStartDeniedReason? get startDenied => _startDenied;

  /// Art des Laufs (nach dem Start die gespeicherte Art).
  RunMode get runMode =>
      _snapshot.phase == RecordingPhase.idle ? mode : _snapshot.mode;

  /// Sportart bei [RunMode.sport] (nach dem Start die gespeicherte), sonst
  /// `null`.
  OtherSport? get runSport =>
      _snapshot.phase == RecordingPhase.idle ? sport : _snapshot.sport;

  /// Ändert die Bandgeschwindigkeit (m/s) ab jetzt (FR-0196); gespeichert als
  /// Einstellung des Laufs. Gibt `false` zurück, wenn abgelehnt (kein
  /// Laufbandlauf, nicht aktiv, unzulässiger Wert).
  Future<bool> setBeltSpeed(double metersPerSecond) =>
      _belt(() => _recorder.setBeltSpeed(metersPerSecond));

  /// Ändert die Steigung (%) ab jetzt; `null` = nicht angegeben.
  Future<bool> setIncline(double? percent) =>
      _belt(() => _recorder.setIncline(percent));

  Future<bool> _belt(Future<CommandResult> Function() change) async {
    var ok = false;
    // Die Sitzung ändert sich synchron beim Aufruf; die Ansicht (und damit der
    // Ausgangswert des nächsten Tipps) darf nicht auf das Speichern warten.
    final pending = change();
    _update();
    try {
      ok = await pending == CommandResult.ok;
    } on StorageException {
      // Nur ein Speicherfehler: die Sitzung hat die Änderung schon, der Fehler
      // steht in writeFailure. Jede andere Ausnahme gilt als nicht ausgeführt.
      ok = true;
    } on Object {
      ok = false;
    }
    _update();
    return ok;
  }

  /// Die Standortquelle meldete einen Fehler und seitdem keinen Punkt mehr.
  bool get locationError => _locationError;

  /// Der Dienst konnte nicht starten. Der Lauf zeichnet weiter auf, aber nur,
  /// solange die App sichtbar ist; die Oberfläche weist darauf hin.
  bool get serviceFailed => _serviceFailed;

  /// Die Sprachausgabe fehlt (keine Engine oder Sprache): Die Ansagen der
  /// geführten Einheit bleiben still, die Oberfläche weist einmal darauf hin.
  bool get voiceUnavailable => _voiceUnavailable;

  /// Stand des Schrittsensors; `null`, solange er noch nicht geprüft ist oder
  /// es keinen Anschluss gibt. Ohne [CadenceAvailability.available] ist die
  /// Schrittfrequenz „nicht verfügbar“ und der Lauf läuft normal.
  CadenceAvailability? get cadenceAvailability => _cadenceAvailability;

  /// Aktuelle Schrittfrequenz (Schritte je Minute) oder `null`. Ein Wert, der
  /// länger als das Fenster des Schätzers zurückliegt, zählt nicht mehr (Stillstand).
  double? get cadenceStepsPerMinute {
    final at = _cadenceAt;
    if (_cadence == null || at == null) return null;
    return clock.monotonic() - at > CadenceEstimator.defaultWindow
        ? null
        : _cadence;
  }

  /// Von der Pulsquelle kam in diesem Lauf schon ein Wert.
  bool get heartRateSourceSeen => _heartRateSeen;

  /// Abschnitte der geführten Einheit dieses Laufs (neuer Lauf: Übergabe,
  /// Wiederanlauf: gespeicherter Schnappschuss); `null` im freien Lauf. Nur
  /// zum Lesen für die Live-Seite (WP24 C).
  List<PlanSegment>? get guidedUnitSegments {
    final stored = _guided?.segments;
    if (stored != null && stored.isNotEmpty) return stored;
    final given = guidedSegments;
    if (resumeRunId == null && given != null && given.isNotEmpty) return given;
    return null;
  }

  /// Bewegungszeiten, an denen der Nutzer übersprungen hat (FR-0218); leer im
  /// freien Lauf und ohne Sprung.
  List<Duration> get guidedSkips => _guided?.skips ?? const [];

  /// Stand der geführten Einheit jetzt (Abschnitte, Sprünge, Bewegungszeit);
  /// `null` im freien Lauf.
  GuidedPosition? get guidedUnitPosition {
    final segments = guidedUnitSegments;
    if (segments == null) return null;
    return guidedPosition(
      segments,
      _snapshot.movingTime ?? Duration.zero,
      skips: guidedSkips,
    );
  }

  /// Der laufende Abschnitt lässt sich überspringen (FR-0218): geführte
  /// Einheit mit Schnappschuss, Lauf aktiv oder pausiert, Einheit nicht fertig.
  bool get canSkipSegment {
    if (_guided == null || _guidanceClosed) return false;
    final phase = _snapshot.phase;
    if (phase != RecordingPhase.running &&
        phase != RecordingPhase.paused &&
        phase != RecordingPhase.autoPaused) {
      return false;
    }
    return !(guidedUnitPosition?.finished ?? true);
  }

  /// Überspringt den laufenden Abschnitt (FR-0218): Der nächste beginnt jetzt
  /// mit voller Dauer und wird angesagt; der Sprung steht sofort im
  /// Schnappschuss, damit ein Wiederanlauf am erreichten Abschnitt fortsetzt.
  /// Gibt `false` zurück, wenn nichts zu überspringen ist.
  bool skipSegment() {
    _update();
    if (!canSkipSegment) return false;
    final t = _snapshot.movingTime ?? Duration.zero;
    _guided = _guided!.withSkips([...guidedSkips, t]);
    unawaited(_saveGuided());
    final a = _announcer;
    if (a != null && !_disposed) {
      try {
        for (final e in a.skip(t)) {
          _say(e);
        }
      } on Object {
        // Keine Ansage, der Sprung gilt trotzdem.
      }
    }
    _update();
    return true;
  }

  /// Nimmt den letzten Sprung zurück (FR-0218): Der Abschnitt steht wieder mit
  /// der Restzeit, die er ohne Sprung jetzt hätte; ohne Ansage. Der Eintrag
  /// verschwindet aus dem Schnappschuss. `false` ohne Sprung.
  bool undoSkipSegment() {
    final g = _guided;
    if (g == null || g.skips.isEmpty || _guidanceClosed) return false;
    _update();
    final t = _snapshot.movingTime ?? Duration.zero;
    _guided = g.withSkips(g.skips.sublist(0, g.skips.length - 1));
    unawaited(_saveGuided());
    try {
      _announcer?.undoSkip(t);
    } on Object {
      // Der Stand gilt aus dem Schnappschuss.
    }
    _update();
    return true;
  }

  /// Art der geführten Einheit (Schnappschuss oder Übergabe), `null` unbekannt.
  PlanUnitKind? get guidedUnitKind {
    final name =
        _guided?.kind ?? (resumeRunId == null ? guidedKind?.name : null);
    for (final k in PlanUnitKind.values) {
      if (k.name == name) return k;
    }
    return null;
  }

  /// Die Pulsansagen sind zugunsten des Gehpausen-Hinweises abgeschaltet
  /// (PAR-107); dann zeigt auch die Live-Seite keinen Pulshinweis.
  bool get guidedPulseHintsSuppressed =>
      _announcer?.suppressHeartRateForWalkBreaks ?? false;

  /// Der Pulshinweis der Live-Seite ist fällig (PAR-107): seit 30 s über der
  /// Grenze, im Lauf, ohne Gehpausen-Umstellung. Rechnet der Ereignisgeber.
  bool get guidedPulseHintDue =>
      !guidedPulseHintsSuppressed &&
      (_announcer?.pulseOverrunSustained ?? false);
  bool _hintDue = false;

  /// Die Werte des beendeten Laufs konnten nicht berechnet werden. Der Lauf
  /// ist gespeichert; die Berechnung wird beim nächsten Start nachgeholt.
  /// Trägt keine Gesundheitsdaten.
  bool get calculationFailed => _calculationFailed;

  /// Id des angelegten Laufs, `null` vor dem Start.
  int? get runId => _recorder.runId;

  /// Das Beenden ist durch, einschließlich der Berechnung der Werte (auch wenn
  /// sie scheiterte): Die Zusammenfassung kann gelesen werden.
  bool get calculationSettled => _calculationSettled;

  /// Die Berechnung nach dem Ende bis [calculationSettled]; `null` vor dem
  /// Ende.
  Future<void>? get calculation => _calculation;

  /// Die Abschlussansicht zeigt noch keine Zusammenfassung, solange die
  /// Frage nach einem kurzen Lauf offen ist (PAR-255).
  bool get summaryHeld => _summaryHeld;
  bool _summaryHeld = false;

  set summaryHeld(bool held) {
    if (_summaryHeld == held) return;
    _summaryHeld = held;
    _update();
  }

  /// Der kurze Lauf wird gelöscht (PAR-255): Die Abschlussansicht lässt sich
  /// bis zum Ende nicht verlassen, damit sie danach ihre eigene Seite schließt
  /// und niemand den Lauf vorher weiterverwendet (Zuordnung zum Plan).
  bool get deletingShortRun => _deletingShortRun;
  bool _deletingShortRun = false;

  set deletingShortRun(bool deleting) {
    if (_deletingShortRun == deleting) return;
    _deletingShortRun = deleting;
    _update();
  }

  /// Art des letzten Speicherfehlers (nie Inhalte), `null` ohne Fehler.
  StorageFailure? get writeFailure => _recorder.lastWriteFailure;

  /// Mindestens ein akzeptierter Punkt liegt vor (Strecke bekannt).
  bool get hasFix => _snapshot.distanceMeters != null;

  LiveZone get zone {
    final bpm = _snapshot.heartRateBpm;
    if (bpm == null) return const LiveZone(LiveZoneKind.noHeartRate);
    final basis = _basis;
    if (basis == null) return const LiveZone(LiveZoneKind.noBasis);
    final r = const ReserveZones(reserve: HeartRateReserve())
        .zoneFor(basis.basis, bpm, _fitness);
    if (r is! FitnessAvailable<ReserveZonePlacement>) {
      return const LiveZone(LiveZoneKind.noBasis);
    }
    final p = r.value;
    return switch (p) {
      InReserveZone() => LiveZone(
        LiveZoneKind.zone,
        zone: p.zone,
        aboveHint: p.aboveHint,
      ),
      BelowReserveZone1() => const LiveZone(LiveZoneKind.belowZone1),
    };
  }

  /// Lädt Einstellungen und Profil, legt den Lauf an und beginnt, Punkte und
  /// Puls anzunehmen. Scheitert das Anlegen, bleibt [startFailed] gesetzt.
  Future<void> start() async {
    if (_starting || phase != RecordingPhase.idle) return;
    _starting = true;
    _startFailed = false;
    _startFailedResume = false;
    _startFailedService = false;
    _startDenied = null;
    notifyListeners();
    try {
      final chosen = initialAutoPause;
      if (chosen != null) {
        _autoPause = chosen;
      } else {
        try {
          _autoPause = await storage.settings.get(SettingKeys.autoPause) == '1';
        } on Object {
          _autoPause = false;
        }
      }
      try {
        _fitness = await ReserveZoneSettings.loadParameters(storage.settings);
      } on Object {
        _fitness = const FitnessParameters.v5();
      }
      try {
        _basis = resolveHeartRate(
          await storage.profile.read(),
          currentYear: clock.now().year,
        );
      } on Object {
        _basis = null;
      }
      _recorder.setAutoPause(_autoPause);
      final resume = resumeRunId;
      var runMode = mode;
      if (resume != null) {
        try {
          runMode = (await storage.runs.get(resume))?.mode ?? RunMode.gps;
        } on Object {
          // Art unbekannt: nicht GPS annehmen (der Dienst passte nicht zur
          // Sitzung), sondern abbrechen; ein erneutes Fortsetzen ist möglich.
          _startFailed = true;
          _startFailedResume = true;
          return;
        }
      }
      // Laufband und andere Sportart: der Dienst zuerst, denn ohne sein Recht
      // startet der Lauf nicht (K57) und es soll kein leerer Lauf entstehen.
      if (runMode != RunMode.gps) {
        await _startService(runMode);
        if (_startDenied != null) return;
        if (_serviceFailed) {
          // Ohne Dienst endet der Bandlauf im Hintergrund unbemerkt: lieber
          // gar kein Lauf als einer ohne Schutz. Erneut starten ist möglich.
          _serviceFailed = false;
          _serviceWanted = false;
          _startFailed = true;
          _startFailedResume = resume != null;
          _startFailedService = true;
          return;
        }
      }
      try {
        final r = resume == null
            ? await _recorder.start(
                mode: runMode,
                sport: runMode == RunMode.sport ? sport : null,
                beltSpeedMetersPerSecond: startBeltSpeedMetersPerSecond,
                inclinePercent: startInclinePercent,
              )
            : await _recorder.restore(resume);
        if (r == CommandResult.rejected) {
          _startFailed = true;
          _startFailedResume = resume != null;
          if (runMode != RunMode.gps) _stopService();
          return;
        }
      } on Object {
        _startFailed = true;
        _startFailedResume = resume != null;
        if (runMode != RunMode.gps) _stopService();
        return;
      }
      // Der Schnappschuss der geführten Einheit sofort, vor Dienst und
      // Einstellungen, ohne Warten: ein Absturz danach führt trotzdem weiter
      // (Review 2, S4).
      final id = _recorder.runId;
      final given = guidedSegments;
      if (resume == null && given != null && given.isNotEmpty && id != null) {
        _guided = GuidedUnitSnapshot(
          runId: id,
          segments: given,
          kind: guidedKind?.name,
        );
        unawaited(_saveGuided());
      }
      // Laufband und andere Sportart haben keine Positionen und brauchen
      // keinen Standort.
      if (runMode == RunMode.gps) {
        _locationSub = location.samples().listen(
          (s) {
            _locationError = false;
            _recorder.addPosition(s);
          },
          onError: (Object _) {
            _locationError = true;
            _update();
          },
        );
      }
      final hrStream = sensors?.readings;
      if (hrStream != null) {
        _heartSub = hrStream.listen((r) {
          if (!_heartRateSeen) _sensorConnected();
          _heartRateSeen = true;
          _recorder.addHeartRate(r);
        }, onError: (Object _) {});
      }
      _timer = Timer.periodic(tickEvery, (_) {
        _recorder.tick();
        _update();
        _guide();
      });
      // Eine andere Sportart hat keine Schritte und keine Kadenz (FR-0221).
      if (runMode != RunMode.sport) unawaited(_startCadence());
      if (runMode == RunMode.gps) await _startService(runMode);
      // Zuletzt und ohne Warten: Die Vorbereitung liest den Speicher und darf
      // den Start der Aufzeichnung nie aufhalten (Review 1, M1).
      unawaited(_prepareGuidance(resume));
    } finally {
      _starting = false;
      _update();
    }
  }

  /// Baut den Ereignisgeber der Ansagen: Schalter und Einheit aus `settings`,
  /// Abschnitte aus [guidedSegments] (neuer Lauf, Schnappschuss wird
  /// gespeichert) oder dem gespeicherten Schnappschuss (Wiederanlauf,
  /// Festlegung 3). Scheitert etwas, läuft der Lauf ohne Ansagen oder mit den
  /// Vorgaben weiter; nie ein Fehler für den Start.
  Future<void> _prepareGuidance(int? resume) async {
    try {
      if (_guidanceClosed) return;
      var switches = const GuidanceSwitches();
      try {
        switches = await GuidanceSettings(storage.settings).load();
      } on Object {
        // Vorgabe: alles an.
      }
      try {
        _distanceUnit = DistanceUnit.fromStorage(
          await storage.settings.get(SettingKeys.distanceUnit),
        );
      } on Object {
        _distanceUnit = DistanceUnit.kilometers;
      }
      var segments = const <PlanSegment>[];
      var hintGiven = false;
      if (resume == null) {
        segments = guidedSegments ?? const [];
      } else {
        try {
          final stored = GuidedUnitSnapshot.decode(
            await storage.settings.get(SettingKeys.guidedUnitSnapshot),
          );
          if (stored != null && stored.runId == resume) {
            _guided = stored;
            segments = stored.segments;
            hintGiven = stored.walkBreakHintGiven;
          }
        } on Object {
          // Ohne Schnappschuss: nur die Kilometer-Ansagen.
        }
      }
      var suppress = false;
      if (segments.isNotEmpty) {
        try {
          final now = clock.now().toUtc();
          suppress = easyRunsMostlyAboveUpper(
            await recentEasyRuns(
              storage,
              today: now.add(clock.utcOffsetAt(now)),
            ),
          );
        } on Object {
          suppress = false;
        }
      }
      if (_guidanceClosed) return; // Lauf schon beendet: nichts mehr anlegen.
      _announcer = GuidanceAnnouncer(
        segments: segments,
        switches: switches,
        suppressHeartRateForWalkBreaks: suppress,
        walkBreakHintGiven: hintGiven,
        // Sprünge vor dem Anlegen des Gebers bzw. aus dem Schnappschuss.
        skips: _guided?.skips ?? const [],
      );
      // Nur wenn eine geführte Einheit (neu oder nach Absturz fortgesetzt)
      // wirklich Ansagen spricht, sonst wäre der Hinweis ohne Nutzen.
      if (segments.isNotEmpty &&
          switches.enabled &&
          (switches.kilometer || switches.heartRate || switches.segments)) {
        unawaited(_checkVoice());
      }
    } on Object {
      _announcer = null;
    }
  }

  /// Laufende: Schnappschuss (hält Pulsgrenzen) leeren, wie
  /// `PlanStartedUnitStore.forget`; danach legt nichts mehr einen an (Review 1, S5).
  Future<void> _closeGuidance() async {
    _guidanceClosed = true;
    _announcer = null;
    _guided = null;
    try {
      await storage.settings.set(
        SettingKeys.guidedUnitSnapshot,
        '',
        at: clock.now().toUtc(),
      );
    } on Object {
      // Der Lauf ist gespeichert; ein liegengebliebener Schnappschuss ist harmlos.
    }
  }

  Future<void> _saveGuided() async {
    final g = _guided;
    if (g == null || _guidanceClosed || _disposed) return;
    try {
      await storage.settings.set(
        SettingKeys.guidedUnitSnapshot,
        g.encode(),
        at: clock.now().toUtc(),
      );
    } on Object {
      // Ohne Schnappschuss führt ein Wiederanlauf nicht weiter; der Lauf läuft.
    }
  }

  /// Ansagen je Tick. Alles hier ist gekapselt: Der Takt der Aufzeichnung darf
  /// an der Sprachausgabe nie scheitern, und es geht kein Wert in ein Log.
  void _guide() {
    final a = _announcer;
    if (a == null || _disposed) return;
    try {
      final s = _snapshot;
      final events = a.onTick(
        GuidanceTick(
          movingTime: s.movingTime ?? Duration.zero,
          phase: s.phase,
          distanceMeters: s.distanceMeters,
          heartRateBpm: s.heartRateBpm,
        ),
      );
      for (final e in events) {
        _say(e);
      }
      final due = guidedPulseHintDue;
      if (due != _hintDue) {
        _hintDue = due;
        notifyListeners();
      }
      final g = _guided;
      if (g != null && a.walkBreakHintGiven && !g.walkBreakHintGiven) {
        _guided = g.withWalkBreakHintGiven();
        unawaited(_saveGuided());
      }
    } on Object {
      // Keine Ansage, der Lauf geht weiter.
    }
  }

  /// Fragt einmal beim Start (oder Fortsetzen) der geführten Einheit, ob die Sprachausgabe
  /// sprechen kann. Nur ein klares „nein“ setzt den Hinweis; Fehler und
  /// Hängen sind folgenlos (die Aufzeichnung läuft weiter).
  Future<void> _checkVoice() async {
    final v = voice;
    final t = voiceTexts;
    if (v == null || t == null) return;
    try {
      final ok = await v.available(languageTag: t.languageTag);
      if (!ok && !_disposed) {
        _voiceUnavailable = true;
        notifyListeners();
      }
    } on Object {
      // Unbekannt: kein Hinweis.
    }
  }

  void _say(GuidanceEvent e) {
    final v = voice;
    final t = voiceTexts;
    if (v == null || t == null) return;
    try {
      unawaited(
        v
            .speak(t.text(e, _distanceUnit), languageTag: t.languageTag)
            .then((_) {}, onError: (Object _) {}),
      );
    } on Object {
      // Die Sprachausgabe warf sofort: ohne Ansage weiter.
    }
  }

  /// Startet den Dienst nach dem Anlegen des Laufs. Scheitert er, geht der Lauf
  /// nicht verloren: Er läuft im Vordergrund weiter und [serviceFailed] meldet es.
  Future<void> _startService(RunMode runMode) async {
    final s = service;
    if (s == null) return;
    _serviceWanted = true;
    try {
      await s.start(mode: RecordingServiceMode.of(runMode));
      _serviceFailed = false;
    } on RecordingStartDenied catch (e) {
      // Kein Lauf ohne das Recht (Laufband): eigener Zustand statt Fehler.
      _startDenied = e.reason;
      _serviceWanted = false;
      return;
    } on Object {
      _serviceFailed = true;
    }
    // Der Lauf endete oder der Controller wurde verworfen, während der Start lief.
    if (!_serviceWanted) _callStop(s);
  }

  /// Ein Sensor lieferte den ersten Wert: Der Dienst zieht `connectedDevice`
  /// nach, falls er ohne startete (BLUETOOTH_CONNECT erst im Lauf erteilt).
  void _sensorConnected() {
    final s = service;
    if (s == null || !_serviceWanted) return;
    unawaited(s.updateType().then((_) {}, onError: (Object _) {}));
  }

  /// FR-0202: ohne Berechtigung oder Sensor bleibt es bei „nicht verfügbar“.
  Future<void> _startCadence() async {
    final c = cadence;
    if (c == null) return;
    try {
      final a = await c.availability();
      if (_disposed || _timer == null) return;
      _cadenceAvailability = a;
      if (a == CadenceAvailability.available) {
        _cadenceSub = c.readings().listen(
          (r) {
            _cadence = r.stepsPerMinute;
            _cadenceAt = clock.monotonic();
            // Gespeichert als Zähler des Laufs (`raw_steps`), auch im Bandlauf.
            _recorder.addSteps(r.steps);
            _update();
          },
          onError: (Object _) => _cadenceEnded(),
          onDone: _cadenceEnded,
        );
      }
    } on Object {
      _cadenceAvailability = CadenceAvailability.noSensor;
    }
    _update();
  }

  /// Der Schrittstrom endete von sich aus (Sensor oder Recht fiel weg): ab
  /// jetzt „nicht verfügbar“ statt eines Werts, der nur verfällt.
  void _cadenceEnded() {
    if (_disposed || _timer == null) return;
    // Der Strom ist nicht endgültig beendet, wenn der Port nach einem Fehler weiterliefert.
    unawaited(_cadenceSub?.cancel());
    _cadenceSub = null;
    _cadence = null;
    _cadenceAvailability = CadenceAvailability.noSensor;
    _update();
  }

  void _stopService() {
    final s = service;
    if (s == null || !_serviceWanted) return;
    _serviceWanted = false;
    _callStop(s);
  }

  void _callStop(RecordingServicePort s) =>
      unawaited(s.stop().then((_) {}, onError: (Object _) {}));

  Future<void> pause() => _command(_recorder.pause);
  Future<void> resume() => _command(_recorder.resume);
  Future<void> lap() => _command(_recorder.lap);

  /// Beendet den Lauf und wartet auf die Berechnung der Werte danach.
  Future<void> finish() async {
    await finishRecording();
    await _calculation;
  }

  /// Beendet den Lauf und stößt die Berechnung der Werte an, ohne auf sie zu
  /// warten ([calculation], [calculationSettled]). So kann die Oberfläche
  /// schon fragen, während gerechnet wird (kurzer Lauf, PAR-255).
  Future<void> finishRecording() async {
    await _command(_recorder.finish);
    if (phase != RecordingPhase.finished) return;
    _stopInputs();
    _stopVoice();
    await _closeGuidance();
    _calculation ??= _settle(_recorder.runId);
  }

  Future<void> _settle(int? runId) async {
    if (runId != null) await _calculate(runId);
    _calculationSettled = true;
    _update();
  }

  /// Berechnet nach erfolgreichem Ende die Werte des Laufs. Scheitert das, ist
  /// der Lauf trotzdem gespeichert ([calculationFailed], Merker für später).
  Future<void> _calculate(int runId) async {
    Future<void> run() async {
      // Nach dem tatsächlichen Zustand im Speicher entscheiden, nicht nach
      // einem früheren Schreibfehler im Lauf: ist der Lauf nicht als beendet
      // gespeichert, gibt es nichts zu berechnen.
      final stored = await storage.runs.get(runId);
      if (stored == null || stored.state != RunState.finished) return;
      await ValueCalculationService(
        session: storage,
        clock: clock,
        algorithms: algorithms,
        offload: offload,
      ).calculateAfterRunTracked(runId);
    }

    try {
      final s = serialize;
      await (s == null ? run() : s(run));
    } on Object {
      _calculationFailed = true;
    }
    _update();
  }

  Future<void> _command(Future<CommandResult> Function() run) async {
    try {
      await run();
    } on Object {
      // Der Zustand der Sitzung gilt; der Speicherfehler steht in
      // [writeFailure] und wird angezeigt.
    }
    _update();
  }

  void _stopInputs() {
    _timer?.cancel();
    _timer = null;
    unawaited(_locationSub?.cancel());
    _locationSub = null;
    unawaited(_heartSub?.cancel());
    _heartSub = null;
    unawaited(_cadenceSub?.cancel());
    _cadenceSub = null;
    sensors?.close();
    _stopService();
  }

  void _update() {
    if (_disposed) return;
    final o = _recorder.observe();
    _snapshot = o.snapshot;
    _pre = o.preprocessing;
    notifyListeners();
  }

  /// Bricht eine laufende Ansage samt Warteschlange ab (Beenden, Schließen).
  /// Eine Pause tut das nicht. Fehler der Sprachausgabe sind folgenlos.
  void _stopVoice() {
    final v = voice;
    if (v == null) return;
    try {
      unawaited(v.stop().then((_) {}, onError: (Object _) {}));
    } on Object {
      // Folgenlos.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopInputs();
    _stopVoice();
    super.dispose();
  }
}
