import 'dart:async';
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/export/file_handoff_scope.dart';
import 'package:running_app/features/settings/developer_settings_screen.dart';
import 'package:running_app/features/settings/ppg_camera_diagnostics_section.dart';
import 'package:running_app/features/settings/ppg_camera_section.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';

void main() {
  pairsTests();
  cameraTests();
  diagnosticsTests();
  pageTests();
}

/// Alle drei Abschnitte: Modus an, Kameras, Morgenmessungen.
Future<DeveloperModeStore> _pumpAll(
  WidgetTester tester, {
  String locale = 'de',
  double scale = 1,
  Size size = const Size(800, 4000),
}) async {
  final s = await _cameraSetup();
  final session = await FakeStorage().open(Uint8List(32));
  final morning = (session as MorningStorage).morning;
  await morning.add(_morning(1));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale(locale),
      theme: RamuriTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: FileHandoffScope(
        handoff: FakeFileHandoff(),
        child: DeveloperSettingsScreen(
          developerMode: s.mode,
          ppgCamera: s.camera,
          cameraChoice: s.choice,
          cameraDiagnostics: s.diagnostics,
          morning: morning,
          clock: () => DateTime.utc(2031, 2, 3),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return s.mode;
}

void pageTests() {
  testWidgets('Seite: Titel, Abschnitte Entwicklermodus, Kamera, Messpaare, '
      'Kamera gegen Gurt, Diagnose in dieser Reihenfolge', (tester) async {
    await _pumpAll(tester);
    expect(find.widgetWithText(AppBar, 'Entwicklereinstellungen'), findsOne);
    expect(find.text('Entwicklermodus'), findsOneWidget);
    // Zweck des Modus nach DEC-0080 V5: Optimierung, nicht Freischaltung.
    expect(
      find.text(
        'Optimierung der Kamera-Messung: Kamerawahl, Bildverarbeitung, '
        'Rohsignal und Gurt-Paare. Beim Ausschalten bleiben alle Messungen '
        'erhalten.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('vor der Freischaltung'), findsNothing);
    final y = [
      key('about_dev_switch'),
      key('about_ppg_camera_card'),
      key('about_pairs'),
      key('dev_compare'),
      key('dev_ppg_diag_card'),
    ].map((f) => tester.getTopLeft(f).dy).toList();
    expect(y[0], lessThan(y[1]));
    expect(y[1], lessThan(y[2]));
    expect(y[2], lessThan(y[3]));
    expect(y[3], lessThan(y[4]));
  });

  testWidgets('Seite: Englisch', (tester) async {
    await _pumpAll(tester, locale: 'en');
    expect(find.widgetWithText(AppBar, 'Developer settings'), findsOne);
    expect(find.text('Developer mode'), findsOneWidget);
    expect(
      find.text(
        'Optimising the camera measurement: camera choice, image processing, '
        'raw signal and strap pairs. Switching it off keeps all measurements.',
      ),
      findsOneWidget,
    );
    expect(find.text('Camera for pulse measurement'), findsOneWidget);
    expect(find.text('Camera image processing (diagnostics)'), findsOneWidget);
    expect(find.text('Camera and strap pairs'), findsOneWidget);
  });

  for (final locale in ['de', 'en']) {
    testWidgets('Seite: große Schrift (200 %) ohne Überlauf, $locale', (
      tester,
    ) async {
      await _pumpAll(
        tester,
        locale: locale,
        scale: 2,
        size: const Size(720, 1280),
      );
      expect(tester.takeException(), isNull);
      // Bis zum letzten Abschnitt scrollen, auch dort kein Überlauf.
      await tester.scrollUntilVisible(
        key('about_pairs_share'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(key('about_pairs_share'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

MorningMeasurement _morning(int day) => MorningMeasurement(
  measuredAt: DateTime.utc(2030, 1, day, 6, 30),
  utcOffset: Duration.zero,
  posture: RestingPosture.lying,
  deviceManufacturer: 'Testhersteller',
  deviceModel: 'Modell',
  method: ppgMethod,
  methodVersion: ppgMethodVersion,
  quality: PpgQuality.good,
  restingHrBpm: 58,
  rmssdMs: 40,
  cameraIntervalsMs: const [1000, 1010],
  beforeValidation: true,
  outsideWindow: false,
);

/// Entwicklereinstellungen mit Morgenmessungen (eine mit Gurt-RR, eine
/// ohne) und Übergabe-Fake.
Future<({FakeFileHandoff handoff, DeveloperModeStore mode})> _pumpPairs(
  WidgetTester tester, {
  bool on = true,
  String locale = 'de',
}) async {
  final session = await FakeStorage().open(Uint8List(32));
  final mode = SettingsDeveloperModeStore(
    session.settings,
    FakeClock(DateTime.utc(2026, 11, 14)),
  );
  await mode.set(on);
  final morning = (session as MorningStorage).morning;
  await morning.add(
    _morning(1),
    beltPackets: [
      RrPacket(
        time: DateTime.utc(2030, 1, 1, 6, 29),
        source: 'gurt-1',
        intervals: const [900],
      ),
    ],
  );
  await morning.add(_morning(2));
  final handoff = FakeFileHandoff();
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale(locale),
      theme: RamuriTheme.light,
      home: FileHandoffScope(
        handoff: handoff,
        child: DeveloperSettingsScreen(
          developerMode: mode,
          morning: morning,
          clock: () => DateTime.utc(2031, 2, 3),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (handoff: handoff, mode: mode);
}

void pairsTests() {
  testWidgets('Messpaare: Zahl, Warnhinweis vor dem Teilen, dann die Datei', (
    tester,
  ) async {
    final r = await _pumpPairs(tester);
    expect(
      find.text(
        '1 Messung mit Gurt-RR, 1 ohne. Gespeichert wird, wenn bei der '
        'Tagesmessung eine Pulsquelle mit RR verbunden ist. Den Vergleich '
        'zeigt der Abschnitt „Kamera gegen Gurt“; er geht in keine Auswertung '
        'ein.',
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(key('about_pairs_share'));
    await tester.tap(key('about_pairs_share'));
    await tester.pumpAndSettle();
    // Warnhinweis zuerst, noch nichts geteilt.
    expect(key('about_pairs_dialog'), findsOneWidget);
    expect(find.text('Unverschlüsselte Datei teilen?'), findsOneWidget);
    expect(r.handoff.shared, isEmpty);
    await tester.tap(key('about_pairs_cancel'));
    await tester.pumpAndSettle();
    expect(r.handoff.shared, isEmpty);
    await tester.tap(key('about_pairs_share'));
    await tester.pumpAndSettle();
    await tester.tap(key('about_pairs_confirm'));
    await tester.pumpAndSettle();
    expect(r.handoff.shared, hasLength(1));
    expect(
      r.handoff.shared.single.fileName,
      'running-morgenpaare-20310203.csv',
    );
    final text = String.fromCharCodes(r.handoff.shared.single.bytes!);
    expect(text, contains(',belt_rr,rr,1,1,'));
    expect(find.text('Datei an das gewählte Ziel übergeben.'), findsOneWidget);
  });

  testWidgets('Messpaare: ohne Entwicklermodus weder Zahl noch Knopf', (
    tester,
  ) async {
    await _pumpPairs(tester, on: false);
    expect(key('about_pairs'), findsNothing);
    expect(key('about_pairs_share'), findsNothing);
  });

  testWidgets('Messpaare: Ausschalten blendet Zahl und Knopf aus', (
    tester,
  ) async {
    await _pumpPairs(tester);
    await tester.ensureVisible(key('about_dev_switch'));
    await tester.tap(key('about_dev_switch'));
    await tester.pumpAndSettle();
    expect(key('about_pairs_share'), findsNothing);
  });

  testWidgets('Messpaare: Englisch', (tester) async {
    await _pumpPairs(tester, locale: 'en');
    expect(find.text('Share pairs as CSV'), findsOneWidget);
    expect(
      find.textContaining('1 measurement with strap RR, 1 without'),
      findsOneWidget,
    );
  });
}

/// Drei erfundene Rückkameras wie die Debug-Quelle: Standard, eine physische
/// Kamera der Standardkamera und eine ohne Blitz; dazu eine ohne feste Bildrate.
const List<PpgCameraInfo> _cameras = [
  PpgCameraInfo(ref: PpgCameraRef('0'), focalLengthMm: 5.4, isDefault: true),
  PpgCameraInfo(ref: PpgCameraRef('0', '2'), focalLengthMm: 2.2),
  PpgCameraInfo(
    ref: PpgCameraRef('1'),
    focalLengthMm: 6.8,
    unusable: PpgCameraUnusable.noFlash,
  ),
];

/// Erfundene Kameras mit Bildrate: 60 (Standard), 30, ohne Bildrate, nicht nutzbar mit
/// bekannter Bildrate und nicht nutzbar ohne feste Bildrate.
const List<PpgCameraInfo> _rateCameras = [
  PpgCameraInfo(
    ref: PpgCameraRef('0'),
    focalLengthMm: 6.4,
    isDefault: true,
    frameRate: 60,
  ),
  PpgCameraInfo(ref: PpgCameraRef('0', '2'), focalLengthMm: 2.2, frameRate: 30),
  PpgCameraInfo(ref: PpgCameraRef('0', '3'), focalLengthMm: 4.0),
  PpgCameraInfo(
    ref: PpgCameraRef('1'),
    focalLengthMm: 6.8,
    frameRate: 60,
    unusable: PpgCameraUnusable.noFlash,
  ),
  PpgCameraInfo(ref: PpgCameraRef('2'), unusable: PpgCameraUnusable.frameRate),
];

typedef _CameraSetup = ({
  SettingsStore settings,
  DeveloperModeStore mode,
  PpgCameraChoiceStore choice,
  PpgCameraDiagnosticsStore diagnostics,
  FakePpgCamera camera,
});

Future<_CameraSetup> _cameraSetup({bool on = true}) async {
  final session = await FakeStorage().open(Uint8List(32));
  final clock = FakeClock(DateTime.utc(2026, 11, 14));
  final mode = SettingsDeveloperModeStore(session.settings, clock);
  await mode.set(on);
  final camera = FakePpgCamera()..cameraList = _cameras;
  return (
    settings: session.settings,
    mode: mode,
    choice: SettingsPpgCameraChoiceStore(session.settings, clock),
    diagnostics: SettingsPpgCameraDiagnosticsStore(session.settings, clock),
    camera: camera,
  );
}

/// Kamera, deren Liste mit [hold] erst auf Zuruf kommt: Jeder Aufruf von `cameras()` legt
/// dann einen eigenen [Completer] in [pending]; ohne [hold] liefert [_inner] sofort. Alles
/// andere geht an [_inner].
class _GatedCamera implements PpgCamera {
  _GatedCamera(this._inner);
  final FakePpgCamera _inner;
  bool hold = false;
  final pending = <Completer<List<PpgCameraInfo>>>[];

  @override
  Future<List<PpgCameraInfo>> cameras() {
    if (!hold) return _inner.cameras();
    final c = Completer<List<PpgCameraInfo>>();
    pending.add(c);
    return c.future;
  }

  @override
  Future<PpgCameraAvailability> availability() => _inner.availability();
  @override
  Future<PpgCameraAvailability> requestPermission() =>
      _inner.requestPermission();
  @override
  Stream<PpgCameraEvent> start({
    PpgCameraRef? camera,
    Set<PpgCameraDiagnostic> diagnostics = const {},
    bool ispFrames = false,
  }) => _inner.start(
    camera: camera,
    diagnostics: diagnostics,
    ispFrames: ispFrames,
  );
  @override
  Future<void> stop() => _inner.stop();
  @override
  Stream<PpgPreviewEvent> preview(
    List<PpgCameraRef> cameras, {
    Set<PpgCameraDiagnostic> diagnostics = ppgCameraDiagnosticsDefault,
  }) => _inner.preview(cameras, diagnostics: diagnostics);
}

/// Zwei erfundene nutzbare Rückkameras.
const List<PpgCameraInfo> _twoCameras = [
  PpgCameraInfo(ref: PpgCameraRef('0'), isDefault: true),
  PpgCameraInfo(ref: PpgCameraRef('0', '2')),
];

/// Wahl von Hand, deren Speichern erst auf [done] fertig wird; mit [readGate] liefert das
/// Lesen den Stand beim Aufruf erst auf Zuruf. Sonst geht alles an [_inner].
class _SlowChoiceStore implements PpgCameraChoiceStore {
  _SlowChoiceStore(this._inner);
  final PpgCameraChoiceStore _inner;
  final done = Completer<void>();
  Completer<void>? readGate;

  @override
  Future<PpgCameraRef?> readAuto() => _inner.readAuto();
  @override
  Future<PpgCameraRef?> readManual() async {
    final value = await _inner.readManual();
    await readGate?.future;
    return value;
  }

  @override
  Future<void> setAuto(PpgCameraRef? camera) => _inner.setAuto(camera);
  @override
  Future<void> setManual(PpgCameraRef? camera) async {
    await done.future;
    await _inner.setManual(camera);
  }
}

/// Wahl von Hand, deren Speichern scheitert; Lesen geht an [_inner].
class _FailingChoiceStore implements PpgCameraChoiceStore {
  _FailingChoiceStore(this._inner);

  final PpgCameraChoiceStore _inner;
  int setCalls = 0;

  @override
  Future<PpgCameraRef?> readManual() => _inner.readManual();

  @override
  Future<void> setManual(PpgCameraRef? camera) async {
    setCalls++;
    throw const StorageException(StorageFailure.failed);
  }

  @override
  Future<PpgCameraRef?> readAuto() => _inner.readAuto();

  @override
  Future<void> setAuto(PpgCameraRef? camera) => _inner.setAuto(camera);
}

/// Diagnose-Schalter, deren Speichern scheitert; Lesen geht an [_inner].
class _FailingDiagnosticsStore implements PpgCameraDiagnosticsStore {
  _FailingDiagnosticsStore(this._inner);

  final PpgCameraDiagnosticsStore _inner;
  int setCalls = 0;

  @override
  Future<Set<PpgCameraDiagnostic>> read() => _inner.read();

  @override
  Future<void> set(PpgCameraDiagnostic diagnostic, {required bool on}) async {
    setCalls++;
    throw const StorageException(StorageFailure.failed);
  }

  @override
  Future<void> reset() async {
    resetCalls++;
    throw const StorageException(StorageFailure.failed);
  }

  int resetCalls = 0;
}

/// Diagnose-Schalter, deren Zurücksetzen scheitert; alles andere geht an
/// [_inner].
class _FailingResetStore implements PpgCameraDiagnosticsStore {
  _FailingResetStore(this._inner);

  final PpgCameraDiagnosticsStore _inner;
  int resetCalls = 0;

  @override
  Future<Set<PpgCameraDiagnostic>> read() => _inner.read();

  @override
  Future<void> set(PpgCameraDiagnostic diagnostic, {required bool on}) =>
      _inner.set(diagnostic, on: on);

  @override
  Future<void> reset() async {
    resetCalls++;
    throw const StorageException(StorageFailure.failed);
  }
}

/// Diagnose-Schalter, deren Zurücksetzen mittendrin scheitert: [reset]
/// stellt zuerst [resetFirst] über [_inner] auf den Standard und wirft dann.
/// Mit [failReadAfterReset] scheitert danach auch das Lesen; mit
/// [readAfterReset] wartet das Lesen danach auf diesen Abschluss.
class _PartialResetStore implements PpgCameraDiagnosticsStore {
  _PartialResetStore(
    this._inner, {
    required this.resetFirst,
    this.failReadAfterReset = false,
    this.readAfterReset,
  });

  final PpgCameraDiagnosticsStore _inner;
  final PpgCameraDiagnostic resetFirst;
  final bool failReadAfterReset;
  final Completer<void>? readAfterReset;
  int resetCalls = 0;
  int readCalls = 0;

  @override
  Future<Set<PpgCameraDiagnostic>> read() async {
    readCalls++;
    if (resetCalls > 0) {
      if (failReadAfterReset) {
        throw const StorageException(StorageFailure.failed);
      }
      await readAfterReset?.future;
    }
    return _inner.read();
  }

  @override
  Future<void> set(PpgCameraDiagnostic diagnostic, {required bool on}) =>
      _inner.set(diagnostic, on: on);

  @override
  Future<void> reset() async {
    resetCalls++;
    await _inner.set(
      resetFirst,
      on: ppgCameraDiagnosticsDefault.contains(resetFirst),
    );
    throw const StorageException(StorageFailure.failed);
  }
}

/// Diagnose-Schalter, deren Lesen scheitert.
class _UnreadableDiagnosticsStore implements PpgCameraDiagnosticsStore {
  @override
  Future<Set<PpgCameraDiagnostic>> read() async =>
      throw const StorageException(StorageFailure.failed);

  @override
  Future<void> set(PpgCameraDiagnostic diagnostic, {required bool on}) async {}

  @override
  Future<void> reset() async {}
}

_CameraSetup _withStores(
  _CameraSetup s, {
  PpgCameraChoiceStore? choice,
  PpgCameraDiagnosticsStore? diagnostics,
}) => (
  settings: s.settings,
  mode: s.mode,
  choice: choice ?? s.choice,
  diagnostics: diagnostics ?? s.diagnostics,
  camera: s.camera,
);

/// Baut die Entwicklereinstellungen neu auf (wie nach einem Neustart: neuer Zustand, dieselben Einstellungen).
Future<void> _pumpCamera(
  WidgetTester tester,
  _CameraSetup s, {
  String locale = 'de',
  PpgCamera? camera,
}) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale(locale),
      theme: RamuriTheme.light,
      home: DeveloperSettingsScreen(
        developerMode: s.mode,
        ppgCamera: camera ?? s.camera,
        cameraChoice: s.choice,
        cameraDiagnostics: s.diagnostics,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Tippt „Auf Standard zurücksetzen“. Die Liste baut ihre Kinder erst beim
/// Scrollen; ein zweites [WidgetTester.ensureVisible] nach dem Aufbau holt den
/// Knopf sicher in den Bildschirm, unabhängig von der Länge der Texte darüber.
Future<void> _tapReset(WidgetTester tester) async {
  final reset = find.byKey(PpgCameraDiagnosticsSection.resetKey);
  await tester.ensureVisible(reset);
  await tester.pumpAndSettle();
  await tester.ensureVisible(reset);
  await tester.tap(reset);
}

Finder _entry(PpgCameraRef? ref) => find.byKey(PpgCameraSection.entryKey(ref));

bool _selected(WidgetTester tester, PpgCameraRef? ref) {
  final tile = tester.widget<RadioListTile<String>>(_entry(ref));
  return RadioGroup.maybeOf<String>(tester.element(_entry(ref)))?.groupValue ==
      tile.value;
}

bool _enabled(WidgetTester tester, PpgCameraRef ref) =>
    tester.widget<RadioListTile<String>>(_entry(ref)).enabled ?? true;

void cameraTests() {
  testWidgets(
    'Kamera: drei Kameras, Standard markiert, ohne Blitz nicht wählbar',
    (tester) async {
      final s = await _cameraSetup();
      await _pumpCamera(tester, s);
      expect(find.text('Kamera für die Pulsmessung'), findsOneWidget);
      expect(find.text('Kamera 0'), findsOneWidget);
      expect(find.text('Kamera 0/2'), findsOneWidget);
      expect(find.text('Kamera 1'), findsOneWidget);
      expect(find.text('5,4 mm · Standard'), findsOneWidget);
      expect(find.text('2,2 mm'), findsOneWidget);
      expect(find.text('6,8 mm · ohne Blitz'), findsOneWidget);
      expect(_enabled(tester, const PpgCameraRef('0')), isTrue);
      expect(_enabled(tester, const PpgCameraRef('0', '2')), isTrue);
      expect(_enabled(tester, const PpgCameraRef('1')), isFalse);
      expect(_selected(tester, null), isTrue);
      expect(key('about_ppg_camera_missing'), findsNothing);

      // Tipp auf die Kamera ohne Blitz ändert nichts.
      await tester.tap(_entry(const PpgCameraRef('1')));
      await tester.pumpAndSettle();
      expect(await s.choice.readManual(), isNull);
      expect(_selected(tester, null), isTrue);
    },
  );

  testWidgets('Kamera suchen: öffnet die Kamerasuche; nach „Als feste Wahl setzen“ zeigt die '
      'Liste die neue Wahl', (tester) async {
    final s = await _cameraSetup();
    await _pumpCamera(tester, s);
    expect(key('about_ppg_camera_find'), findsOneWidget);
    expect(find.text('Kamera suchen'), findsOneWidget);
    await tester.ensureVisible(key('about_ppg_camera_find'));
    await tester.tap(key('about_ppg_camera_find'));
    await tester.pumpAndSettle();
    expect(find.text('Kamera finden'), findsOneWidget);
    // Nur die nutzbaren Kameras (ohne Blitz nicht).
    expect(s.camera.previewWith.single, const [
      PpgCameraRef('0'),
      PpgCameraRef('0', '2'),
    ]);
    expect(s.camera.previewOn, isTrue);
    // Finger auf der zweiten Kamera (erfundene Zahlen).
    for (var i = 0; i < 5; i++) {
      for (final (ref, r, g) in const [
        (PpgCameraRef('0'), 150.0, 140.0),
        (PpgCameraRef('0', '2'), 200.0, 40.0),
      ]) {
        s.camera.emitPreview(
          PpgPreviewFrame(
            camera: ref,
            t: i * 0.1,
            r: r,
            g: g,
            exposureNs: 8333333,
            iso: 100,
          ),
        );
      }
    }
    await tester.pumpAndSettle();
    await tester.tap(key('camera_finder_manual'));
    await tester.pumpAndSettle();
    expect(find.text('Kamera finden'), findsNothing);
    expect(s.camera.previewOn, isFalse);
    expect(await s.choice.readManual(), const PpgCameraRef('0', '2'));
    expect(_selected(tester, const PpgCameraRef('0', '2')), isTrue);
  });

  testWidgets('Kamera suchen: Vorschau mit den Diagnose-Schaltern der Seite, '
      'alle aus → keine (FR-0220, FR-0217)', (tester) async {
    final s = await _cameraSetup();
    for (final d in PpgCameraDiagnostic.values) {
      await s.diagnostics.set(d, on: false);
    }
    await _pumpCamera(tester, s);
    await tester.ensureVisible(key('about_ppg_camera_find'));
    await tester.tap(key('about_ppg_camera_find'));
    await tester.pumpAndSettle();
    expect(find.text('Kamera finden'), findsOneWidget);
    expect(s.camera.previewDiagnosticsWith, [<PpgCameraDiagnostic>{}]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(s.camera.previewOn, isFalse);
  });

  testWidgets('Kamera: Bildrate je nutzbarer Kamera im Untertitel', (
    tester,
  ) async {
    final s = await _cameraSetup();
    s.camera.cameraList = _rateCameras;
    await _pumpCamera(tester, s);
    expect(find.text('6,4 mm · 60 Bilder/s · Standard'), findsOneWidget);
    expect(find.text('2,2 mm · 30 Bilder/s'), findsOneWidget);
    // Ohne Bildrate entfällt das Teilstück.
    expect(find.text('4,0 mm'), findsOneWidget);
    // Nicht nutzbar: Grund, keine Bildrate (auch wenn Kotlin eine kennt).
    expect(find.text('6,8 mm · ohne Blitz'), findsOneWidget);
    expect(find.text('Bildrate'), findsOneWidget);
    expect(find.textContaining('Bilder/s'), findsNWidgets(2));
  });

  testWidgets('Kamera: Bildrate englisch', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = _rateCameras;
    await _pumpCamera(tester, s, locale: 'en');
    expect(find.text('6.4 mm · 60 fps · Default'), findsOneWidget);
    expect(find.text('2.2 mm · 30 fps'), findsOneWidget);
    expect(find.text('4.0 mm'), findsOneWidget);
    expect(find.text('6.8 mm · no flash'), findsOneWidget);
    expect(find.textContaining('fps'), findsNWidgets(2));
  });

  testWidgets('Kamera: Wahl bleibt nach Neuaufbau, „Standard“ löscht sie', (
    tester,
  ) async {
    final s = await _cameraSetup();
    await _pumpCamera(tester, s);
    await tester.tap(_entry(const PpgCameraRef('0', '2')));
    await tester.pumpAndSettle();
    expect(await s.choice.readManual(), const PpgCameraRef('0', '2'));
    expect(await s.settings.get(SettingKeys.ppgCameraManual), '0/2');

    await _pumpCamera(tester, s);
    expect(_selected(tester, const PpgCameraRef('0', '2')), isTrue);
    expect(_selected(tester, null), isFalse);

    await tester.tap(_entry(null));
    await tester.pumpAndSettle();
    expect(await s.choice.readManual(), isNull);
    expect(_selected(tester, null), isTrue);
    await _pumpCamera(tester, s);
    expect(_selected(tester, null), isTrue);
  });

  testWidgets('Kamera: gewählte Kamera verschwunden → Hinweis, Standard gilt', (
    tester,
  ) async {
    final s = await _cameraSetup();
    await s.choice.setManual(const PpgCameraRef('0', '5'));
    await _pumpCamera(tester, s);
    expect(
      find.text('Gewählte Kamera nicht gefunden, es gilt die Standardkamera'),
      findsOneWidget,
    );
    expect(_selected(tester, null), isTrue);
    // Die Wahl bleibt gespeichert, bis man eine andere trifft.
    expect(await s.choice.readManual(), const PpgCameraRef('0', '5'));
  });

  testWidgets('Kamera: ohne Rückkamera „Keine Rückkamera“', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    await _pumpCamera(tester, s);
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    expect(_entry(null), findsNothing);
  });

  testWidgets('Kamera: leere Liste – „Erneut versuchen“ liest neu; bleibt sie '
      'leer, bleibt die Karte, sonst Kameras und „Kamera suchen“', (
    tester,
  ) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    await _pumpCamera(tester, s);
    final reload = find.byKey(const Key('about_ppg_camera_reload'));
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    expect(reload, findsOneWidget);
    expect(
      find.descendant(of: reload, matching: find.text('Erneut versuchen')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('about_ppg_camera_find')), findsNothing);
    final reads = s.camera.camerasCount;
    final height = tester.getSize(find.byKey(const Key('about_ppg_camera')));
    // Die Liste liefert weiter nichts: Karte unverändert.
    await tester.tap(reload);
    await tester.pumpAndSettle();
    expect(s.camera.camerasCount, reads + 1);
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    expect(reload, findsOneWidget);
    expect(_entry(null), findsNothing);
    expect(tester.getSize(find.byKey(const Key('about_ppg_camera'))), height);
    // Geänderte Liste: Kameras und „Kamera suchen“.
    s.camera.cameraList = _cameras;
    await tester.tap(reload);
    await tester.pumpAndSettle();
    expect(s.camera.camerasCount, reads + 2);
    expect(find.text('Keine Rückkamera'), findsNothing);
    expect(reload, findsNothing);
    expect(find.text('Kamera 0/2'), findsOneWidget);
    expect(_selected(tester, null), isTrue);
    expect(find.byKey(const Key('about_ppg_camera_find')), findsOneWidget);
    expect(await s.choice.readManual(), isNull);
  });

  testWidgets('Kamera: leere Liste, Englisch „Try again“', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    await _pumpCamera(tester, s, locale: 'en');
    expect(
      find.descendant(
        of: find.byKey(const Key('about_ppg_camera_reload')),
        matching: find.text('Try again'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Kamera: Rückkehr in den Vordergrund liest Liste und Wahl neu', (
    tester,
  ) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    await _pumpCamera(tester, s);
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    s.camera.cameraList = _cameras;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Keine Rückkamera'), findsNothing);
    expect(find.text('Kamera 0/2'), findsOneWidget);
    expect(find.byKey(const Key('about_ppg_camera_find')), findsOneWidget);
    // Gewählte Kamera verschwindet, während die App im Hintergrund ist.
    await tester.tap(_entry(const PpgCameraRef('0', '2')));
    await tester.pumpAndSettle();
    expect(_selected(tester, const PpgCameraRef('0', '2')), isTrue);
    s.camera.cameraList = [
      for (final c in _cameras)
        if (c.ref != const PpgCameraRef('0', '2')) c,
    ];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Kamera 0/2'), findsNothing);
    expect(
      find.text('Gewählte Kamera nicht gefunden, es gilt die Standardkamera'),
      findsOneWidget,
    );
    expect(_selected(tester, null), isTrue);
  });

  testWidgets('Kamera: Neulesen während des Speicherns überschreibt die neue '
      'Wahl nicht', (tester) async {
    final s = await _cameraSetup();
    final slow = _SlowChoiceStore(s.choice);
    await _pumpCamera(tester, (
      settings: s.settings,
      mode: s.mode,
      choice: slow,
      diagnostics: s.diagnostics,
      camera: s.camera,
    ));
    expect(_selected(tester, null), isTrue);
    await tester.tap(_entry(const PpgCameraRef('0', '2')));
    await tester.pump();
    // Rückkehr in den Vordergrund, während das Speichern noch läuft: Das Lesen sieht die
    // alte Wahl und kommt erst nach dem Speichern zurück.
    slow.readGate = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    slow.done.complete();
    await tester.pump();
    expect(_selected(tester, const PpgCameraRef('0', '2')), isTrue);
    slow.readGate!.complete();
    await tester.pumpAndSettle();
    expect(await s.choice.readManual(), const PpgCameraRef('0', '2'));
    expect(_selected(tester, const PpgCameraRef('0', '2')), isTrue);
  });

  testWidgets('Kamera: älteres Neulesen kommt nach dem neueren an und '
      'überschreibt es nicht', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    final gated = _GatedCamera(s.camera);
    await _pumpCamera(tester, s, camera: gated);
    final reload = find.byKey(const Key('about_ppg_camera_reload'));
    final finder = find.byKey(const Key('about_ppg_camera_find'));
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    expect(reload, findsOneWidget);
    // Rückkehr in den Vordergrund: Die Liste kommt erst später (leer).
    gated.hold = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(gated.pending, hasLength(1));
    // „Erneut versuchen“ liest sofort zwei nutzbare Kameras.
    gated.hold = false;
    s.camera.cameraList = _twoCameras;
    await tester.tap(reload);
    await tester.pumpAndSettle();
    expect(find.text('Keine Rückkamera'), findsNothing);
    expect(_entry(const PpgCameraRef('0')), findsOneWidget);
    expect(_entry(const PpgCameraRef('0', '2')), findsOneWidget);
    expect(finder, findsOneWidget);
    // Erst jetzt kommt das ältere Lesen mit der leeren Liste an.
    gated.pending.single.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('Keine Rückkamera'), findsNothing);
    expect(reload, findsNothing);
    expect(_entry(const PpgCameraRef('0')), findsOneWidget);
    expect(_entry(const PpgCameraRef('0', '2')), findsOneWidget);
    expect(finder, findsOneWidget);
  });

  testWidgets('Kamera: älteres Neulesen kommt vor dem neueren an – '
      'das neuere gilt', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = const [];
    final gated = _GatedCamera(s.camera);
    await _pumpCamera(tester, s, camera: gated);
    final reload = find.byKey(const Key('about_ppg_camera_reload'));
    final finder = find.byKey(const Key('about_ppg_camera_find'));
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    gated.hold = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.tap(reload);
    await tester.pump();
    expect(gated.pending, hasLength(2));
    // Das ältere (leer) kommt zuerst: noch kein neuer Stand.
    gated.pending[0].complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('Keine Rückkamera'), findsOneWidget);
    // Dann das neuere mit zwei Kameras: Es gilt.
    gated.pending[1].complete(_twoCameras);
    await tester.pumpAndSettle();
    expect(find.text('Keine Rückkamera'), findsNothing);
    expect(reload, findsNothing);
    expect(_entry(const PpgCameraRef('0')), findsOneWidget);
    expect(_entry(const PpgCameraRef('0', '2')), findsOneWidget);
    expect(finder, findsOneWidget);
  });

  testWidgets('Kamera: ohne Kamera-Recht bleibt die Liste', (tester) async {
    final s = await _cameraSetup();
    s.camera.availabilityState = PpgCameraAvailability.permissionDenied;
    await _pumpCamera(tester, s);
    expect(find.text('Kamera 0/2'), findsOneWidget);
  });

  testWidgets('Kamera: ohne Entwicklermodus keine Karte', (tester) async {
    final s = await _cameraSetup(on: false);
    await _pumpCamera(tester, s);
    expect(key('about_ppg_camera_card'), findsNothing);
    expect(find.text('Kamera für die Pulsmessung'), findsNothing);
    expect(s.camera.camerasCount, 0);
  });

  testWidgets('Kamera: Ausschalten des Entwicklermodus blendet die Karte aus', (
    tester,
  ) async {
    final s = await _cameraSetup();
    await _pumpCamera(tester, s);
    expect(key('about_ppg_camera_card'), findsOneWidget);
    await tester.tap(key('about_dev_switch'));
    await tester.pumpAndSettle();
    expect(key('about_ppg_camera_card'), findsNothing);
  });

  testWidgets('Kamera: Speichern der Wahl scheitert', (tester) async {
    final base = await _cameraSetup();
    await base.choice.setManual(const PpgCameraRef('0'));
    final failing = _FailingChoiceStore(base.choice);
    final s = _withStores(base, choice: failing);
    await _pumpCamera(tester, s);
    expect(_selected(tester, const PpgCameraRef('0')), isTrue);

    await tester.tap(_entry(const PpgCameraRef('0', '2')));
    await tester.pumpAndSettle();
    expect(failing.setCalls, 1);
    expect(
      find.text('Die Einstellung konnte nicht gespeichert werden.'),
      findsOneWidget,
    );
    expect(_selected(tester, const PpgCameraRef('0')), isTrue);
    expect(_selected(tester, const PpgCameraRef('0', '2')), isFalse);
    expect(tester.takeException(), isNull);
    expect(await base.choice.readManual(), const PpgCameraRef('0'));
  });

  testWidgets('Kamera: Speichern scheitert, Englisch', (tester) async {
    final base = await _cameraSetup();
    final s = _withStores(base, choice: _FailingChoiceStore(base.choice));
    await _pumpCamera(tester, s, locale: 'en');
    await tester.tap(_entry(const PpgCameraRef('0', '2')));
    await tester.pumpAndSettle();
    expect(find.text('The setting could not be saved.'), findsOneWidget);
    expect(_selected(tester, null), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Kamera: Englisch', (tester) async {
    final s = await _cameraSetup();
    s.camera.cameraList = [
      ..._cameras,
      const PpgCameraInfo(
        ref: PpgCameraRef('3'),
        unusable: PpgCameraUnusable.frameRate,
      ),
    ];
    await s.choice.setManual(const PpgCameraRef('9'));
    await _pumpCamera(tester, s, locale: 'en');
    expect(find.text('Camera for pulse measurement'), findsOneWidget);
    expect(find.text('Camera 0/2'), findsOneWidget);
    expect(find.text('5.4 mm · Default'), findsOneWidget);
    expect(find.text('6.8 mm · no flash'), findsOneWidget);
    expect(find.text('frame rate'), findsOneWidget);
    expect(
      find.text('Selected camera not found, the default camera is used'),
      findsOneWidget,
    );
    s.camera.cameraList = const [];
    await _pumpCamera(tester, s, locale: 'en');
    expect(find.text('No rear camera'), findsOneWidget);
  });
}

Finder _diag(PpgCameraDiagnostic d) =>
    find.byKey(PpgCameraDiagnosticsSection.switchKey(d));

bool _diagOn(WidgetTester tester, PpgCameraDiagnostic d) =>
    tester.widget<SwitchListTile>(_diag(d)).value;

Finder _differs(PpgCameraDiagnostic d) =>
    find.byKey(PpgCameraDiagnosticsSection.differsKey(d));

bool _resetEnabled(WidgetTester tester) =>
    tester
        .widget<TextButton>(find.byKey(PpgCameraDiagnosticsSection.resetKey))
        .onPressed !=
    null;

/// Anzeige = Standard: vier Schalter an, „Weißabgleich fest“ aus, kein
/// Hinweis, Zurücksetzen inaktiv.
void _expectStandardShown(WidgetTester tester) {
  for (final d in PpgCameraDiagnostic.values) {
    expect(
      _diagOn(tester, d),
      d != PpgCameraDiagnostic.awbFixed,
      reason: d.wire,
    );
    expect(_differs(d), findsNothing, reason: d.wire);
  }
  expect(find.text('Abweicht vom Standard'), findsNothing);
  expect(_resetEnabled(tester), isFalse);
}

void diagnosticsTests() {
  const titles = {
    PpgCameraDiagnostic.noiseReductionOff: 'Rauschunterdrückung aus',
    PpgCameraDiagnostic.edgeOff: 'Kantenschärfung aus',
    PpgCameraDiagnostic.awbFixed: 'Weißabgleich fest ab Start',
    PpgCameraDiagnostic.tonemapLinear: 'Tonwertkurve linear',
    PpgCameraDiagnostic.shadingOff: 'Linsenschattierung fest',
  };
  const standard = {
    PpgCameraDiagnostic.noiseReductionOff,
    PpgCameraDiagnostic.edgeOff,
    PpgCameraDiagnostic.tonemapLinear,
    PpgCameraDiagnostic.shadingOff,
  };

  testWidgets('Diagnose: fünf Schalter auf dem Standard, kein Hinweis '
      '„Abweicht“, Zurücksetzen inaktiv, Hinweis', (tester) async {
    final s = await _cameraSetup();
    await _pumpCamera(tester, s);
    expect(find.text('Kamera-Bildverarbeitung (Diagnose)'), findsOneWidget);
    expect(
      find.descendant(
        of: key('dev_ppg_diag'),
        matching: find.byType(SwitchListTile),
      ),
      findsNWidgets(5),
    );
    for (final MapEntry(key: d, value: title) in titles.entries) {
      expect(
        find.descendant(of: _diag(d), matching: find.text(title)),
        findsOneWidget,
        reason: d.wire,
      );
    }
    _expectStandardShown(tester);
    expect(find.text('Auf Standard zurücksetzen'), findsOneWidget);
    expect(
      find.text(
        'Standard ist die reduzierte Bildverarbeitung. Die Schalter gelten '
        'im Entwicklermodus für Tagesmessung, Ruhepulsmessung und '
        'Kamerasuche; die Einstellung wird mit der Tagesmessung gespeichert. '
        'Was die Kamera nicht anbietet, bleibt unverändert.',
      ),
      findsOneWidget,
    );
    expect(await s.diagnostics.read(), standard);
  });

  testWidgets('Diagnose: umgestellter Schalter zeigt „Abweicht vom Standard“ '
      'genau unter sich, Zurücksetzen stellt den Standard her', (tester) async {
    for (final d in PpgCameraDiagnostic.values) {
      final s = await _cameraSetup();
      await _pumpCamera(tester, s);
      await tester.ensureVisible(_diag(d));
      await tester.tap(_diag(d));
      await tester.pumpAndSettle();
      expect(_diagOn(tester, d), !standard.contains(d), reason: d.wire);
      expect(
        find.descendant(
          of: _diag(d),
          matching: find.text('Abweicht vom Standard'),
        ),
        findsOneWidget,
        reason: d.wire,
      );
      expect(find.text('Abweicht vom Standard'), findsOneWidget);
      expect(_resetEnabled(tester), isTrue, reason: d.wire);

      // Bleibt nach dem Neuöffnen.
      await _pumpCamera(tester, s);
      expect(_differs(d), findsOneWidget, reason: d.wire);
      expect(_resetEnabled(tester), isTrue);

      await _tapReset(tester);
      await tester.pumpAndSettle();
      _expectStandardShown(tester);
      expect(await s.diagnostics.read(), standard);
      await _pumpCamera(tester, s);
      _expectStandardShown(tester);
    }
  });

  testWidgets(
    'Diagnose: zwei Schalter umgestellt, zwei Hinweise; Zurückstellen '
    'eines Schalters von Hand nimmt seinen Hinweis weg',
    (tester) async {
      final s = await _cameraSetup();
      await _pumpCamera(tester, s);
      for (final d in [
        PpgCameraDiagnostic.edgeOff,
        PpgCameraDiagnostic.awbFixed,
      ]) {
        await tester.ensureVisible(_diag(d));
        await tester.tap(_diag(d));
        await tester.pumpAndSettle();
      }
      expect(await s.diagnostics.read(), {
        PpgCameraDiagnostic.noiseReductionOff,
        PpgCameraDiagnostic.awbFixed,
        PpgCameraDiagnostic.tonemapLinear,
        PpgCameraDiagnostic.shadingOff,
      });
      expect(await s.settings.get(SettingKeys.ppgDiagEdgeOff), '0');
      expect(await s.settings.get(SettingKeys.ppgDiagAwbFixed), '1');
      expect(find.text('Abweicht vom Standard'), findsNWidgets(2));
      expect(_differs(PpgCameraDiagnostic.edgeOff), findsOneWidget);
      expect(_differs(PpgCameraDiagnostic.awbFixed), findsOneWidget);

      await tester.ensureVisible(_diag(PpgCameraDiagnostic.edgeOff));
      await tester.tap(_diag(PpgCameraDiagnostic.edgeOff));
      await tester.pumpAndSettle();
      expect(_differs(PpgCameraDiagnostic.edgeOff), findsNothing);
      expect(_differs(PpgCameraDiagnostic.awbFixed), findsOneWidget);
      expect(_resetEnabled(tester), isTrue);

      await tester.ensureVisible(_diag(PpgCameraDiagnostic.awbFixed));
      await tester.tap(_diag(PpgCameraDiagnostic.awbFixed));
      await tester.pumpAndSettle();
      _expectStandardShown(tester);
    },
  );

  testWidgets(
    'Diagnose: Zurücksetzen scheitert, Snackbar, Anzeige unverändert',
    (tester) async {
      const d = PpgCameraDiagnostic.tonemapLinear;
      final base = await _cameraSetup();
      await base.diagnostics.set(d, on: false);
      final failing = _FailingResetStore(base.diagnostics);
      final s = _withStores(base, diagnostics: failing);
      await _pumpCamera(tester, s);
      expect(_diagOn(tester, d), isFalse);
      expect(_differs(d), findsOneWidget);

      await _tapReset(tester);
      await tester.pumpAndSettle();
      expect(failing.resetCalls, 1);
      expect(
        find.text('Die Einstellung konnte nicht gespeichert werden.'),
        findsOneWidget,
      );
      expect(_diagOn(tester, d), isFalse);
      expect(_differs(d), findsOneWidget);
      expect(_resetEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
      expect(await base.diagnostics.read(), {...standard}..remove(d));
    },
  );

  testWidgets(
    'Diagnose: Zurücksetzen scheitert mittendrin, Snackbar, Anzeige zeigt den '
    'gespeicherten Stand',
    (tester) async {
      const nr = PpgCameraDiagnostic.noiseReductionOff;
      const awb = PpgCameraDiagnostic.awbFixed;
      final base = await _cameraSetup();
      await base.diagnostics.set(nr, on: false);
      await base.diagnostics.set(awb, on: true);
      final failing = _PartialResetStore(base.diagnostics, resetFirst: nr);
      final s = _withStores(base, diagnostics: failing);
      await _pumpCamera(tester, s);
      expect(_diagOn(tester, nr), isFalse);
      expect(_differs(nr), findsOneWidget);
      expect(_diagOn(tester, awb), isTrue);
      expect(_differs(awb), findsOneWidget);

      await _tapReset(tester);
      await tester.pumpAndSettle();
      expect(failing.resetCalls, 1);
      expect(
        find.text('Die Einstellung konnte nicht gespeichert werden.'),
        findsOneWidget,
      );
      expect(_diagOn(tester, nr), isTrue);
      expect(_differs(nr), findsNothing);
      expect(_diagOn(tester, awb), isTrue);
      expect(_differs(awb), findsOneWidget);
      expect(find.text('Abweicht vom Standard'), findsOneWidget);
      expect(_resetEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
      expect(await base.diagnostics.read(), {...standard, awb});
    },
  );

  testWidgets(
    'Diagnose: Zurücksetzen und Neulesen scheitern, eine Snackbar, Anzeige '
    'wie vorher',
    (tester) async {
      const nr = PpgCameraDiagnostic.noiseReductionOff;
      const awb = PpgCameraDiagnostic.awbFixed;
      final base = await _cameraSetup();
      await base.diagnostics.set(nr, on: false);
      await base.diagnostics.set(awb, on: true);
      final failing = _PartialResetStore(
        base.diagnostics,
        resetFirst: nr,
        failReadAfterReset: true,
      );
      final s = _withStores(base, diagnostics: failing);
      await _pumpCamera(tester, s);

      await _tapReset(tester);
      await tester.pumpAndSettle();
      expect(failing.resetCalls, 1);
      expect(failing.readCalls, 2);
      expect(
        find.text('Die Einstellung konnte nicht gespeichert werden.'),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsOneWidget);
      expect(_diagOn(tester, nr), isFalse);
      expect(_differs(nr), findsOneWidget);
      expect(_diagOn(tester, awb), isTrue);
      expect(_differs(awb), findsOneWidget);
      expect(find.text('Abweicht vom Standard'), findsNWidgets(2));
      expect(_resetEnabled(tester), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Diagnose: Zurücksetzen scheitert, Seite vor dem Neulesen geschlossen, '
    'kein Fehler',
    (tester) async {
      const nr = PpgCameraDiagnostic.noiseReductionOff;
      final base = await _cameraSetup();
      await base.diagnostics.set(nr, on: false);
      final readGate = Completer<void>();
      final failing = _PartialResetStore(
        base.diagnostics,
        resetFirst: nr,
        readAfterReset: readGate,
      );
      final s = _withStores(base, diagnostics: failing);
      await _pumpCamera(tester, s);

      await _tapReset(tester);
      await tester.pump();
      expect(failing.resetCalls, 1);
      expect(failing.readCalls, 2);
      await tester.pumpWidget(const SizedBox());
      readGate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Diagnose: Lesen scheitert, Anzeige wie der Standard', (
    tester,
  ) async {
    final base = await _cameraSetup();
    final s = _withStores(base, diagnostics: _UnreadableDiagnosticsStore());
    await _pumpCamera(tester, s);
    _expectStandardShown(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Diagnose: Speichern scheitert', (tester) async {
    const d = PpgCameraDiagnostic.noiseReductionOff;
    final base = await _cameraSetup();
    final failing = _FailingDiagnosticsStore(base.diagnostics);
    final s = _withStores(base, diagnostics: failing);
    await _pumpCamera(tester, s);
    expect(_diagOn(tester, d), isTrue);

    await tester.ensureVisible(
      find.descendant(of: _diag(d), matching: find.text(titles[d]!)),
    );
    await tester.tap(find.text(titles[d]!));
    await tester.pumpAndSettle();
    expect(failing.setCalls, 1);
    expect(
      find.text('Die Einstellung konnte nicht gespeichert werden.'),
      findsOneWidget,
    );
    expect(_diagOn(tester, d), isTrue);
    expect(_differs(d), findsNothing);
    expect(tester.takeException(), isNull);

    await _pumpCamera(tester, s);
    expect(_diagOn(tester, d), isTrue);
    expect(await base.diagnostics.read(), standard);
  });

  testWidgets('Diagnose: Einschalten scheitert, Schalter bleibt aus', (
    tester,
  ) async {
    const d = PpgCameraDiagnostic.awbFixed;
    final base = await _cameraSetup();
    final failing = _FailingDiagnosticsStore(base.diagnostics);
    final s = _withStores(base, diagnostics: failing);
    await _pumpCamera(tester, s);
    expect(_diagOn(tester, d), isFalse);

    await tester.ensureVisible(_diag(d));
    await tester.tap(_diag(d));
    await tester.pumpAndSettle();
    expect(failing.setCalls, 1);
    expect(_diagOn(tester, d), isFalse);
    expect(
      find.text('Die Einstellung konnte nicht gespeichert werden.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    expect(await base.diagnostics.read(), standard);
  });

  testWidgets('Diagnose: Speichern scheitert, Englisch', (tester) async {
    const d = PpgCameraDiagnostic.shadingOff;
    final base = await _cameraSetup();
    final s = _withStores(
      base,
      diagnostics: _FailingDiagnosticsStore(base.diagnostics),
    );
    await _pumpCamera(tester, s, locale: 'en');
    await tester.ensureVisible(_diag(d));
    await tester.tap(_diag(d));
    await tester.pumpAndSettle();
    expect(find.text('The setting could not be saved.'), findsOneWidget);
    expect(_diagOn(tester, d), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Diagnose: ohne Entwicklermodus keine Karte', (tester) async {
    final s = await _cameraSetup(on: false);
    await s.diagnostics.set(PpgCameraDiagnostic.edgeOff, on: true);
    await _pumpCamera(tester, s);
    expect(key('dev_ppg_diag_card'), findsNothing);
    expect(find.text('Kamera-Bildverarbeitung (Diagnose)'), findsNothing);
  });

  testWidgets('Diagnose: Englisch', (tester) async {
    final s = await _cameraSetup();
    await s.diagnostics.set(PpgCameraDiagnostic.awbFixed, on: true);
    await _pumpCamera(tester, s, locale: 'en');
    for (final t in [
      'Camera image processing (diagnostics)',
      'Noise reduction off',
      'Edge enhancement off',
      'White balance fixed from start',
      'Linear tone curve',
      'Lens shading fixed',
      'Differs from default',
      'Reset to default',
      'The default is reduced image processing. In developer mode the '
          'switches apply to the daily measurement, the resting heart rate '
          'measurement and the camera search; the setting is saved with the '
          'daily measurement. Anything the camera does not offer stays '
          'unchanged.',
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
  });
}
