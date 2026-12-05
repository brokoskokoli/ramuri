import 'ppg_parameters.dart';

/// Stand der Validierung einer Größe des Verfahrens (WP33, K62 Punkt 1).
enum ValidationState { notChecked, passed, limited, failed }

/// Größen, die die Validierung einzeln bewertet. Es gibt einen Stand für das
/// Verfahren, keinen je Haltung (K67); `lnRmssdSupine` heißt weiter so, weil die
/// Validierung liegend gemessen wird.
enum ValidationQuantity { restingHr, lnRmssdSupine }

/// Validierungsstand von `camera-ppg` (E7c: am Verfahren, nicht am Gerät).
/// Bestanden nach Entscheidung des Maintainers 2026-12-04 (DEC-0080), nicht
/// nach der Messreihe des Validierungsplans. Der Stand gilt für das Verfahren
/// und bleibt bei neuen Versionen ([ppgMethodVersion]) bestehen (DEC-0080 V3).
const Map<ValidationQuantity, ValidationState> ppgValidationState = {
  ValidationQuantity.restingHr: ValidationState.passed,
  ValidationQuantity.lnRmssdSupine: ValidationState.passed,
};

/// Ist die Tagesmessung erreichbar (FR-0217, K62 Punkt 1, DEC-0080)? Im
/// Entwicklermodus immer; sonst, wenn lnRMSSD liegend „bestanden“ ist – mit dem
/// Standardstand also für alle. Ein gemischtes Ergebnis (etwa Ruhepuls
/// bestanden, lnRMSSD nicht) schaltet nicht frei.
bool morningMeasurementReachable({
  required bool developerMode,
  Map<ValidationQuantity, ValidationState> state = ppgValidationState,
}) =>
    developerMode ||
    state[ValidationQuantity.lnRmssdSupine] == ValidationState.passed;
