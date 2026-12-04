import 'dart:async';

import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../sensors/sensor_manager.dart' show AutoConnectSource;
import 'camera_finder_gate.dart';
import 'morning_belt.dart';
import 'morning_measure_controller.dart';
import 'morning_measure_screen.dart';
import 'resting_measure_controller.dart';

/// Hält Controller und Ton-Schalter der Morgenmessung und schließt die Seite
/// am Ende. Kamera und Speicher kommen vom Aufrufer.
/// Markierungen für das Ergebnis aus Entwicklermodus, Opt-in und Validierungsstand
/// (dieselben wie auf der Seite Morgenwerte, [morningTrendMarks]).
Future<MorningTrendMarks> Function(RestingPosture) morningMarksReader(
  SettingsStore settings,
  Clock clock,
  Map<ValidationQuantity, ValidationState> state,
) =>
    (posture) async => morningTrendMarks(
      developerMode: await SettingsDeveloperModeStore(settings, clock).read(),
      optIn: await settings.get(SettingKeys.morningCameraRmssdOptIn) == '1',
      state: state,
    );

class MorningMeasureHost extends StatefulWidget {
  const MorningMeasureHost({
    super.key,
    required this.camera,
    required this.store,
    required this.settings,
    required this.clock,
    this.evaluate,
    this.evaluateBest,
    this.check,
    this.device = readDeviceInfo,
    this.hooks = const MorningMeasureHooks(),
    this.belt,
    this.validationState = ppgValidationState,
    this.autoTick = true,
  });

  final PpgCamera camera;
  final MorningStore store;
  final SettingsStore settings;
  final Clock clock;

  /// Nur Tests: gescriptete Auswertung statt Isolate.
  final PpgEvaluate? evaluate;
  final PpgBestEvaluate? evaluateBest;
  final PpgRecordingCheckRun? check;
  final DeviceInfoReader device;

  /// Stellen für Teil E (Gurt-RR): Beginn der Ruhephase, Ende der Messung.
  final MorningMeasureHooks hooks;

  /// Gurt-RR im Entwicklermodus (Teil E); `null` ohne Pulsquelle der App.
  final MorningBelt? belt;
  final Map<ValidationQuantity, ValidationState> validationState;

  /// Nur Tests: Sekundentakt der Ruhephase aus.
  final bool autoTick;

  @override
  State<MorningMeasureHost> createState() => _MorningMeasureHostState();
}

class _MorningMeasureHostState extends State<MorningMeasureHost> {
  final _soundOn = ValueNotifier<bool>(true);
  late final MorningMeasureController _controller;

  @override
  void initState() {
    super.initState();
    // Bekannten Gurt ohne Rückfrage verbinden (WP37 C2); wirft nie. Erst
    // nach dem Aufbau: der Dienst meldet den Versuch sofort, und andere
    // Zuhörer (etwa die Gurtzeile eines darunterliegenden Einstiegs) dürfen
    // nicht während des Aufbaus neu gebaut werden.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.belt?.sensors?.connectBestKnown());
    });
    widget.belt?.init().then((_) {
      if (mounted) setState(() {});
    });
    _controller = MorningMeasureController(
      camera: widget.camera,
      store: widget.store,
      clock: widget.clock,
      device: widget.device,
      hooks: widget.hooks,
      belt: widget.belt,
      signal: SystemRestingSignal(_soundOn),
      evaluate: widget.evaluate,
      evaluateBest: widget.evaluateBest,
      check: widget.check,
      // Kamerasuche vor der Messung, wenn nötig (FR-0220).
      beforeStart: () => runCameraFinderBeforeMeasurement(
        context,
        camera: widget.camera,
        settings: widget.settings,
        clock: widget.clock,
      ),
      developerMode: SettingsDeveloperModeStore(
        widget.settings,
        widget.clock,
      ).read,
      // Kamera nach FR-0220 (gleiche Regel wie der Ruhepuls).
      cameraChoice: () => choosePpgCamera(
        camera: widget.camera,
        developerMode: SettingsDeveloperModeStore(
          widget.settings,
          widget.clock,
        ).read,
        choice: SettingsPpgCameraChoiceStore(widget.settings, widget.clock),
      ),
      // Standard der Bildverarbeitung, im Entwicklermodus die Schalter und die
      // Werte je Bild (FR-0217).
      cameraDiagnostics: () => ppgCameraDiagnosticsFor(
        developerMode: SettingsDeveloperModeStore(
          widget.settings,
          widget.clock,
        ).read,
        store: SettingsPpgCameraDiagnosticsStore(widget.settings, widget.clock),
        ispFrames: true,
      ),
      autoTick: widget.autoTick,
      validationState: widget.validationState,
      marksFor: morningMarksReader(
        widget.settings,
        widget.clock,
        widget.validationState,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    // Einstieg zu: Ein auf Bluetooth wartendes Auto-Verbinden verfällt, wenn
    // keine Aufzeichnung offen ist (FR-0226).
    widget.belt?.sensors?.releaseAutoConnect(AutoConnectSource.morning);
    widget.belt?.dispose();
    _soundOn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MorningMeasureScreen(
    controller: _controller,
    soundOn: _soundOn,
    sensors: widget.belt?.sensors,
    onClose: () => Navigator.of(context).pop(),
  );
}
