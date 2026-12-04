import 'package:adapters/adapters.dart';
import 'package:core/core.dart';
import 'package:flutter/material.dart';

import 'camera_finder_gate.dart';
import 'resting_measure_controller.dart';
import 'resting_measure_screen.dart';

/// Kamera für die Ruhepuls-Messung (WP27): in der App `AppDependencies.ppgCamera`,
/// gesetzt über dem Navigator, damit auch normal geöffnete Seiten sie sehen.
/// Ohne Scope (Tests, die sie nicht brauchen) gibt es keinen Einstieg zur Messung.
class PpgCameraScope extends InheritedWidget {
  const PpgCameraScope({
    super.key,
    required this.camera,
    required super.child,
    this.evaluate,
  });

  final PpgCamera camera;

  /// Nur Tests: gescriptete Auswertung statt der Auswertung auf einem Isolate.
  final PpgEvaluate? evaluate;

  static PpgCamera? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PpgCameraScope>()?.camera;

  static PpgEvaluate? evaluateOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PpgCameraScope>()?.evaluate;

  @override
  bool updateShouldNotify(PpgCameraScope old) =>
      camera != old.camera || evaluate != old.evaluate;
}

/// Öffnet die Messung und liefert, wie sie endete. Zurück des Systems auf
/// Einstieg, Ergebnis und Kein Wert ruft im Screen kein `onClose` auf; es
/// zählt als [RestingMeasureOutcome.discarded] (nichts wird übernommen).
/// Während Ruhephase und Messung bricht der Screen dabei selbst ab.
typedef RestingMeasureLauncher = Future<RestingMeasureOutcome> Function(
  BuildContext context,
);

/// Der Einstieg für Formular-Seiten: Messung über [camera], Übernahme über
/// [profile] (bei Profil die Fassung mit Neuberechnung, damit Zonen wie bei
/// manueller Eingabe nachgezogen werden).
RestingMeasureLauncher restingMeasureLauncher({
  required PpgCamera camera,
  required ProfileService profile,
  required SettingsStore settings,
  required Clock clock,
  PpgEvaluate? evaluate,
}) => (context) async {
  final outcome = await Navigator.of(context).push<RestingMeasureOutcome>(
    MaterialPageRoute(
      builder: (_) => RestingMeasureHost(
        camera: camera,
        profile: profile,
        settings: settings,
        clock: clock,
        evaluate: evaluate,
      ),
    ),
  );
  return outcome ?? RestingMeasureOutcome.discarded;
};

/// Hält Controller und Ton-Schalter der Messung: legt sie an, gibt sie frei und
/// schließt die Seite mit dem Ausgang der Messung.
class RestingMeasureHost extends StatefulWidget {
  const RestingMeasureHost({
    super.key,
    required this.camera,
    required this.profile,
    required this.settings,
    required this.clock,
    this.evaluate,
  });

  final PpgCamera camera;
  final ProfileService profile;
  final SettingsStore settings;
  final Clock clock;

  /// Nur Tests: gescriptete Auswertung statt Isolate.
  final PpgEvaluate? evaluate;

  @override
  State<RestingMeasureHost> createState() => _RestingMeasureHostState();
}

class _RestingMeasureHostState extends State<RestingMeasureHost> {
  final _soundOn = ValueNotifier<bool>(true);
  late final RestingMeasureController _controller;

  @override
  void initState() {
    super.initState();
    _controller = RestingMeasureController(
      camera: widget.camera,
      profile: widget.profile,
      settings: widget.settings,
      clock: widget.clock,
      signal: SystemRestingSignal(_soundOn),
      evaluate: widget.evaluate,
      // Kamerasuche vor der Messung, wenn nötig (FR-0220).
      beforeStart: () => runCameraFinderBeforeMeasurement(
        context,
        camera: widget.camera,
        settings: widget.settings,
        clock: widget.clock,
      ),
      // Kamera nach FR-0220 (gleiche Regel wie die Morgenmessung).
      cameraChoice: () => choosePpgCamera(
        camera: widget.camera,
        developerMode: SettingsDeveloperModeStore(
          widget.settings,
          widget.clock,
        ).read,
        choice: SettingsPpgCameraChoiceStore(widget.settings, widget.clock),
      ),
      // Standard der Bildverarbeitung, im Entwicklermodus die Schalter; keine
      // Werte je Bild, nichts zusätzlich gespeichert (FR-0217).
      cameraDiagnostics: () => ppgCameraDiagnosticsFor(
        developerMode: SettingsDeveloperModeStore(
          widget.settings,
          widget.clock,
        ).read,
        store: SettingsPpgCameraDiagnosticsStore(widget.settings, widget.clock),
        ispFrames: false,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _soundOn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RestingMeasureScreen(
    controller: _controller,
    soundOn: _soundOn,
    onClose: (outcome) => Navigator.of(context).pop(outcome),
  );
}
