import '../morning/morning_marks.dart';
import '../ppg/validation_status.dart';
import 'readiness_deviation.dart';

/// Freigabe eines Kamerafaktors für die Readiness samt Markierung.
class CameraFactorRelease {
  const CameraFactorRelease({required this.released, required this.mark});

  /// Darf die Kamerareihe als Faktor zählen?
  final bool released;

  /// Markierung für Wert und Tatsache (dieselbe Quelle wie auf der Seite
  /// Morgenwerte, [morningTrendMarks]). Ändert nie einen Faktor.
  final MorningRmssdMark mark;
}

/// Validierungssperre für die Readiness (docs/phase-2-3-rules.md Abschnitt 7,
/// PAR-171K, K65). Die Regel selbst steht in [morningTrendMarks]; hier wird
/// nur daraus abgeleitet, ob ein Faktor zählt.
///
/// Entwicklermodus: Ruhepuls und RMSSD immer freigegeben, ohne Markierung; das
/// Merkmal „vor der Validierung gemessen“ spielt keine Rolle. Sonst: RMSSD bei
/// Stand „bestanden“, ohne Opt-in (DEC-0079 V2), für beide Haltungen gleich
/// (K67); Ruhepuls bei „nicht geprüft“, „bestanden“ und „eingeschränkt“, nur
/// bei „nicht bestanden“ gesperrt (Markierung „ungenauer als erwartet“). Mit
/// dem Standardstand (bestanden, DEC-0079) ist die Sperre aufgehoben.
class CameraRelease {
  const CameraRelease({
    required this.developerMode,
    this.state = ppgValidationState,
  });

  final bool developerMode;
  final Map<ValidationQuantity, ValidationState> state;

  /// Gehen Kamerawerte überhaupt ein, auch als Tatsache (K62 Punkt 1)? Im
  /// Entwicklermodus immer, sonst erst bei freigeschalteter Morgenmessung.
  bool get cameraValuesAllowed =>
      developerMode ||
      morningMeasurementReachable(developerMode: false, state: state);

  CameraFactorRelease forFactor(ReadinessFactor factor) {
    // Fail-closed (K62 Punkt 1, WP34 Teil B): Ohne Entwicklermodus zählen
    // Kamerawerte erst, wenn die Morgenmessung freigeschaltet ist; sonst
    // blieben im Entwicklermodus gespeicherte Messungen wirksam. Weder
    // Faktor noch Tatsache.
    if (!cameraValuesAllowed) {
      return const CameraFactorRelease(
        released: false,
        mark: MorningRmssdMark.notChecked,
      );
    }
    final marks = morningTrendMarks(developerMode: developerMode, state: state);
    switch (factor) {
      case ReadinessFactor.hrv:
        return CameraFactorRelease(
          released: marks.rmssd == MorningRmssdMark.none,
          mark: marks.rmssd,
        );
      case ReadinessFactor.restingHeartRate:
        if (developerMode) {
          return const CameraFactorRelease(
            released: true,
            mark: MorningRmssdMark.none,
          );
        }
        final failed =
            state[ValidationQuantity.restingHr] == ValidationState.failed;
        return CameraFactorRelease(
          released: !failed,
          mark: failed ? MorningRmssdMark.inaccurate : MorningRmssdMark.none,
        );
    }
  }

  /// Zählt die Kamerareihe [r] (Faktor der Reihe)? Reihen anderer Herkunft
  /// sind nicht Sache der Sperre.
  bool isReleased(DeviationResult r) {
    if (r.source != ReadinessSource.camera) return true;
    if (r.cameraSeries == null) return false;
    return forFactor(r.factor).released;
  }
}
