import 'package:adapters/adapters.dart';
import 'package:core/core.dart';

import 'error_counter.dart';
import 'features/reminders/reminder_controller.dart';
import 'features/archive/archive_wiring.dart';
import 'features/map/map_services.dart';
import 'features/run/run_ports.dart';
import 'features/sensors/run_heart_rate.dart';
import 'features/sensors/sensor_manager.dart';
import 'features/storage/storage_start.dart';
import 'system_clock.dart';

/// Zusammenbau der Abhängigkeiten der App (ohne DI-Bibliothek).
///
/// Hier werden die Adapter aus `adapters` an die Ports aus `core` gebunden.
/// Tests setzen stattdessen die Fakes aus `core` ein.
class AppDependencies {
  AppDependencies({
    required this.storageStart,
    this.clock = const SystemClock(),
    PermissionStatusPort? permissions,
    RunPorts? runPorts,
    this.heartRateSensor,
    PpgCamera? ppgCamera,
    HealthConnectPort? healthConnect,
    SensorManager? sensors,
    this.offload = isolateOffload,
    FileHandoff? fileHandoff,
    this.archiveExport,
    this.archiveRestore,
    this.archiveVerify,
    this.archiveHeaderCheck = precheckArchiveFile,
    this.mapCache,
    this.map,
    ReminderScheduler? reminders,
    this.reminderDebug,
    ErrorCounter? errors,
    AlgorithmRegistry? algorithms,
  }) : errors = errors ?? ErrorCounter(),
       algorithms = algorithms ?? AlgorithmRegistry.standard(),
       reminders = reminders ?? const _NoReminders(),
       fileHandoff = fileHandoff ?? const _NoFileHandoff(),
       ppgCamera = ppgCamera ?? const _NoPpgCamera(),
       healthConnect = healthConnect ?? const _NoHealthConnect(),
       permissions = permissions ?? const _NoPermissionStatus(),
       runPorts = runPorts ?? const _NoRunPorts(),
       sensors =
           sensors ??
           SensorManager(
             sensor: heartRateSensor ?? const _NoHeartRateSensor(),
             clock: clock,
           ) {
    storageStart.addListener(_bindErrors);
    _bindErrors();
  }

  /// Zähler unbehandelter und still abgefangener Fehler (nur Typ und Ort). Er
  /// speichert in den Einstellungen der jeweils geöffneten Sitzung.
  final ErrorCounter errors;

  void _bindErrors() {
    final state = storageStart.state;
    if (state is StorageReady) {
      errors.attach(state.session.settings, clock);
    } else {
      errors.detach();
    }
  }

  /// Die eine Algorithmen-Registry der App (ADR-0004, NFR-0005), Vorgabe
  /// [AlgorithmRegistry.standard]. Wertberechnung und Neuberechnung jeder
  /// Sitzung rechnen mit ihr (`ReadyRoot.algorithms`); Tests setzen eine
  /// eigene Bestückung ein.
  final AlgorithmRegistry algorithms;

  /// Uhr der App (Tests setzen eine Fake-Uhr).
  final Clock clock;

  /// Stand der Android-Berechtigungen (Tests setzen den Fake aus `core`).
  final PermissionStatusPort permissions;

  /// Standortberechtigung, Standortquelle und Pulsquelle des Laufs.
  final RunPorts runPorts;

  /// Pulssensoren (Suche und Verbindung). `null` in Tests ohne Sensor.
  final HeartRateSensor? heartRateSensor;

  /// Kamera für die Ruhepulsmessung (ADR-0011). Vorgabe ohne Plattform: keine Kamera.
  final PpgCamera ppgCamera;

  /// Health Connect (WP32, nur Lesen). Vorgabe ohne Plattform: nicht verfügbar.
  final HealthConnectPort healthConnect;

  /// Wo die Wiedergabe der Rohdaten rechnet (Zusammenfassung, Historie,
  /// Statistik). Vorgabe: eigener Isolate; Tests setzen den Inline-Offload.
  final Offload offload;

  /// Teilen und Speichern von Exportdateien (FR-0201); Tests setzen den Fake
  /// aus `core`.
  final FileHandoff fileHandoff;

  /// Export des Gesamtarchivs (WP12). `null`: Die Oberfläche bietet ihn nicht
  /// an (Tests ohne Archiv); Tests setzen einen Fake.
  final ArchiveExportFactory? archiveExport;

  /// Wiederherstellung aus einem Archiv (WP12, FR-0198). `null`: nicht
  /// verdrahtet (Tests), dann bietet die Oberfläche den Import nicht an.
  final ArchiveRestoreFactory? archiveRestore;

  /// Prüfung eines Archivs ohne Schreiben (SEC-0009, Weg im Dialog "nicht zu
  /// öffnen"). `null`: nicht verdrahtet.
  final ArchiveVerifier? archiveVerify;

  /// Vorprüfung des Kopfes der gewählten Archivdatei vor der Passwortabfrage
  /// (FR-0198). Standard: die echte Datei; Tests mit Pfaden ohne Datei setzen
  /// einen Fake.
  final ArchiveHeaderCheck archiveHeaderCheck;

  /// Kartenspeicher (WP13). `null` in Tests. Löschen und Größe gibt Teil A3 an die Oberfläche; "Alles löschen" und
  /// der Neubeginn räumen ihn ab.
  final EncryptedMapTileStore? mapCache;

  /// Kartenanbieter für die Oberfläche (Tor, Speichergröße, Löschen). `null`: nicht verdrahtet (Tests), dann bietet die
  /// Oberfläche keine Karte an.
  final MapServices? map;

  /// App-weiter Sensordienst: Verbindungen, bekannte Geräte, Puls (WP07).
  final SensorManager sensors;

  /// Erinnerungen vor geplanten Einheiten (FR-0174); ohne Plattform: keine.
  final ReminderScheduler reminders;

  /// Nur Debug-Einstieg (`main_debug.dart`): Erinnerung sofort über denselben
  /// Weg auslösen (E2E-Test). Im normalen Start `null`.
  final ReminderDebugAdd? reminderDebug;

  /// App-Start der Speicherung: Schlüssel, Datei, Öffnen.
  final StorageStartController storageStart;

  /// Verdrahtung für den Produktivbetrieb. Der Pfad (`getNoBackupFilesDir()`)
  /// wird erst beim Start aufgelöst.
  ///
  /// [heartRateSensor]: Vorgabe ist der Bluetooth-Adapter. Nur der Debug-
  /// Einstiegspunkt (`main_debug.dart`) setzt hier den Test-Sensor ein.
  ///
  /// [ppgCamera]: Vorgabe ist Camera2 über den Plattformkanal; nur `main_debug.dart` setzt die Fake-Kamera ein.
  ///
  /// [healthConnect]: Vorgabe ist der Plattformkanal; nur `main_debug.dart` setzt die Debug-Quelle ein.
  factory AppDependencies.create({
    HeartRateSensor? heartRateSensor,
    PpgCamera? ppgCamera,
    HealthConnectPort? healthConnect,
    Clock clock = const SystemClock(),
    bool debugReminders = false,
    ErrorCounter? errors,
  }) {
    final sensor =
        heartRateSensor ??
        BleHeartRateSensor(const UniversalBleLink(), const SystemClock());
    final permissions = MethodChannelPermissionStatus();
    final fileHandoff = MethodChannelFileHandoff();
    final reminders = MethodChannelReminderScheduler();
    final keyStore = SecureKeyStore();
    // WP13: Kartenspeicher mit dem Schlüssel der Datenbank; geöffnet wird er erst beim ersten Zugriff.
    final mapCache = EncryptedMapTileStore(
      directory: noBackupFilesDir,
      key: () => keyStore.read(storageKeyName),
    );
    final sensors = SensorManager(
      sensor: sensor,
      clock: const SystemClock(),
      // Nur der echte Adapter braucht Bluetooth-Rechte; sie werden erst
      // beim Einrichten eines Sensors angefragt.
      requestPermissions: sensor is BleHeartRateSensor
          ? sensor.requestPermissions
          : null,
      // Bluetooth-Zustand, Wechsel und Einschalten (FR-0226): jeder Sensor,
      // der es kennt, auch der Test-Sensor des Debug-Einstiegs.
      bluetooth: sensor is BluetoothSwitch ? sensor as BluetoothSwitch : null,
      // Nur lesen (kein Dialog): Stand aus der Berechtigungsseite (WP05).
      bluetoothGranted: sensor is BleHeartRateSensor
          ? () async =>
                (await permissions.status())[AppPermission.bluetooth] ==
                PermissionState.granted
          : null,
    );
    return AppDependencies(
      clock: clock,
      errors: errors,
      heartRateSensor: sensor,
      ppgCamera: ppgCamera ?? MethodChannelPpgCamera(),
      healthConnect: healthConnect ?? MethodChannelHealthConnect(),
      mapCache: mapCache,
      map: MapServices.production(mapCache),
      sensors: sensors,
      permissions: permissions,
      fileHandoff: fileHandoff,
      reminders: reminders,
      reminderDebug: debugReminders ? reminders.debugAdd : null,
      archiveExport: (session) {
        // Nur die echte Sitzung hat eine Datenbank, die das Archiv liest.
        final exporter = ArchiveExporter(
          source: DriftArchiveSource(
            (session as EncryptedStorageSession).database,
          ),
          handoff: fileHandoff,
          clock: const SystemClock(),
          cipherFactory: createArchiveCipherInWorker,
        );
        return exporter.export;
      },
      archiveRestore: (session, serialize) async {
        final path = await databasePath();
        final files = databaseFilesFor(path, mapCache, fileHandoff);
        final storage = encryptedStorageFor(path, mapCache, fileHandoff);
        final key = await keyStore.read(storageKeyName);
        if (key == null) {
          throw const ArchiveRestoreException(
            ArchiveRestoreFailure.keyUnavailable,
          );
        }
        final service = ArchiveRestoreService(
          session: session,
          sink: DriftArchiveSink(
            storage: EncryptedStorage(files.importPath),
            key: () => key,
            files: files,
          ),
          files: files,
          cipherFactory: createArchiveCipherInWorker,
          reopen: () => storage.open(key),
          clock: const SystemClock(),
          serialize: serialize,
        );
        return service.restore;
      },
      // SEC-0009: Zwischendatenbank mit flüchtigem Zufallsschlüssel (nie im
      // KeyStore), damit auch die Beschränkungen der Datenbank prüfen.
      archiveVerify: ({required path, required password, cancel}) async =>
          verifyArchive(
            path: path,
            password: password,
            files: FileDatabaseFiles(await databasePath()),
            cipherFactory: createArchiveCipherInWorker,
            clock: const SystemClock(),
            cancel: cancel,
          ),
      runPorts: RunPorts(
        access: MethodChannelLocationAccess(),
        location: MethodChannelLocationSource(),
        heartRateRun: sensors.beginRun,
        connectSensors: sensors.connectKnown,
        recordingService: MethodChannelRecordingService(),
        requestNotifications: requestNotificationPermission,
        cadence: MethodChannelCadenceSensor(),
        requestActivityRecognition: requestActivityRecognitionPermission,
        voice: MethodChannelVoice(),
      ),
      storageStart: StorageStartController(
        keyStore: keyStore,
        generateKey: generateStorageKey,
        wire: () async {
          final path = await databasePath();
          return storageWiringFor(path, mapCache, fileHandoff);
        },
      ),
    );
  }
}

/// Die verschlüsselte Datenbank; "Alles löschen" räumt den Kartenspeicher (WP13) und die Ablagen der Übergabe
/// ([FileHandoff.clearExports]) mit ab (SEC-0004).
EncryptedStorage encryptedStorageFor(
  String path,
  EncryptedMapTileStore mapCache,
  FileHandoff exports,
) => EncryptedStorage(
  path,
  onDeleteAll: deleteAllOutsideDatabase(mapCache.delete, exports),
);

/// Was "Alles löschen" bzw. der Neubeginn nach Schlüsselverlust außerhalb der Datenbank entfernt (SEC-0004):
/// Kartenspeicher ([deleteMapCache]) und Export- und Importdateien ([FileHandoff.clearExports], auch während einer
/// offenen Übergabe); mit [exportsOnly] nur die Exportdateien (die gewählte Archivkopie der Wiederherstellung wird
/// danach noch gelesen). Beides läuft, auch wenn das erste scheitert; danach wirft die Funktion, wenn eines nicht sicher
/// entfernt ist (die Sitzung meldet dann [StorageFailure.deletedNotErased], der Neubeginn
/// [StorageResetProblem.filesNotDeleted]). Der Fehler trägt keine Pfade oder Inhalte.
Future<void> Function() deleteAllOutsideDatabase(
  Future<void> Function() deleteMapCache,
  FileHandoff exports, {
  bool exportsOnly = false,
}) => () async {
  Object? failure;
  try {
    await deleteMapCache();
  } on Object catch (e) {
    failure = e;
  }
  if (await exports.clearExports(exportsOnly: exportsOnly) !=
      ExportClearResult.cleared) {
    failure ??= StateError('exports_not_cleared');
  }
  if (failure != null) throw failure;
};

/// Die Dateien der Datenbank; der Neubeginn nach Schlüsselverlust räumt den Kartenspeicher und die Exportdateien
/// ([deleteAllOutsideDatabase] mit `exportsOnly`, SEC-0004) mit ab, ein Tausch durch eine Wiederherstellung verwirft
/// die Miniaturen (ihre Lauf-Nummern gehören danach zu anderen Läufen).
FileDatabaseFiles databaseFilesFor(
  String path,
  EncryptedMapTileStore mapCache,
  FileHandoff exports,
) => FileDatabaseFiles(
  path,
  alsoDelete: deleteAllOutsideDatabase(
    mapCache.delete,
    exports,
    exportsOnly: true,
  ),
  beforeReplace: mapCache.deleteAllThumbnails,
  beforeReplaceFallback: mapCache.delete,
);

/// Verdrahtung der Speicherung beim App-Start.
StorageWiring storageWiringFor(
  String path,
  EncryptedMapTileStore mapCache,
  FileHandoff exports,
) => StorageWiring(
  storage: encryptedStorageFor(path, mapCache, exports),
  files: databaseFilesFor(path, mapCache, exports),
);

/// Vorgabe ohne Plattform (Tests): keine Kamera, Start endet mit Grund.
class _NoHealthConnect implements HealthConnectPort {
  const _NoHealthConnect();

  @override
  Future<HealthSdkStatus> sdkStatus() async => HealthSdkStatus.unavailable;

  @override
  Future<Set<HealthDataKind>> grantedKinds() async => const {};

  @override
  Future<Set<HealthDataKind>> supportedKinds() async =>
      alwaysSupportedHealthKinds;

  @override
  Future<Set<HealthDataKind>> requestPermissions(
    Set<HealthDataKind> kinds,
  ) async => const {};

  @override
  Future<bool> openInstall() async => false;

  @override
  Future<HealthPage> readPage({
    required HealthDataKind kind,
    required DateTime from,
    required DateTime to,
    String? pageToken,
    int? pageSize,
  }) async => throw const HealthReadException(HealthReadError.unavailable);
}

class _NoPpgCamera implements PpgCamera {
  const _NoPpgCamera();

  @override
  Future<PpgCameraAvailability> availability() async =>
      PpgCameraAvailability.noCamera;

  @override
  Future<PpgCameraAvailability> requestPermission() => availability();

  @override
  Future<List<PpgCameraInfo>> cameras() async => const [];

  @override
  Stream<PpgCameraEvent> start({
    PpgCameraRef? camera,
    Set<PpgCameraDiagnostic> diagnostics = const {},
    bool ispFrames = false,
  }) => Stream.value(const PpgCameraStopped(PpgCameraStopReason.noCamera));

  @override
  Stream<PpgPreviewEvent> preview(List<PpgCameraRef> cameras) =>
      Stream.value(const PpgPreviewStopped(PpgCameraStopReason.noCamera));

  @override
  Future<void> stop() async {}
}

/// Vorgabe ohne Sensor (Tests): nichts zu finden, Verbinden scheitert.
class _NoHeartRateSensor implements HeartRateSensor {
  const _NoHeartRateSensor();

  @override
  Stream<HeartRateDevice> scan() => const Stream.empty();

  @override
  Stream<HeartRateEvent> connect(String deviceId) =>
      Stream.error(StateError('kein Sensor'));
}

/// Vorgabe ohne Plattform (Tests, die nichts exportieren): Jede Übergabe
/// scheitert. Produktiv setzt `create` den Plattformkanal.
class _NoFileHandoff implements FileHandoff {
  const _NoFileHandoff();

  @override
  Future<FileHandoffResult> share(ExportFile file) async =>
      FileHandoffResult.failed;

  @override
  Future<FileHandoffResult> save(ExportFile file) async =>
      FileHandoffResult.failed;

  @override
  Future<String?> exportDirectory() async => null;

  @override
  Future<FilePickResult> pickFile() async => const FilePickResult.failed();

  @override
  Future<void> discardPicked() async {}

  /// Ohne Plattform gibt es keine Ablage, also nichts zu leeren.
  @override
  Future<ExportClearResult> clearExports({
    bool unlessSharing = false,
    bool exportsOnly = false,
  }) async => ExportClearResult.cleared;
}

/// Vorgabe ohne Plattform: Der Stand ist unbekannt (Tests, die ihn nicht
/// brauchen). Produktiv setzt `create` den Plattformaufruf.
class _NoPermissionStatus implements PermissionStatusPort {
  const _NoPermissionStatus();

  @override
  Future<Map<AppPermission, PermissionState>> status() async => {
    for (final p in AppPermission.values) p: PermissionState.unknown,
  };

  @override
  Future<Set<AppPermission>> requested() async => {...AppPermission.values};

  @override
  Future<void> openSystemSettings() async {}
}

/// Vorgabe ohne Plattform (Tests, die keinen Lauf brauchen): kein Standort
/// erteilt, keine Punkte. Produktiv setzt `create` die Adapter.
class _NoRunPorts implements RunPorts {
  const _NoRunPorts();

  @override
  LocationAccessPort get access => _DeniedAccess();

  @override
  LocationSource get location => _EmptySource();

  @override
  RunHeartRate Function()? get heartRateRun => null;

  @override
  Future<void> Function()? get connectSensors => null;

  @override
  RecordingServicePort? get recordingService => null;

  @override
  Future<void> Function()? get requestNotifications => null;

  @override
  CadenceSensor? get cadence => null;

  @override
  Future<void> Function(bool treadmill)? get requestActivityRecognition => null;

  @override
  VoicePort? get voice => null;
}

class _DeniedAccess implements LocationAccessPort {
  @override
  Future<LocationAccess> access() async => LocationAccess.denied;
  @override
  Future<LocationAccess> request() async => LocationAccess.denied;
  @override
  Future<bool> gpsEnabled() async => false;
  @override
  Future<bool> openLocationSettings() async => false;
}

class _EmptySource implements LocationSource {
  @override
  Stream<LocationSample> samples() => const Stream.empty();
}

class _NoReminders implements ReminderScheduler {
  const _NoReminders();

  @override
  Future<bool> permitted() async => false;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> replaceAll(
    List<ScheduledReminder> reminders, {
    required ReminderLabels labels,
  }) async {}

  @override
  Future<void> cancelAll() async {}

  @override
  Future<void> scheduleMorning(
    DateTime at, {
    required MorningReminderLabels labels,
  }) async {}

  @override
  Future<void> cancelMorning() async {}

  @override
  Future<String?> takeLaunchTarget() async => null;
}
