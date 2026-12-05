import '../ppg/validation_status.dart';

/// Markierung des Kamera-RMSSD auf der Seite Tageswerte (K-1, PAR-171K und
/// Validierungssperre). Es gibt einen Stand für das Verfahren, keinen je
/// Haltung (K67). Bei „bestanden“ zählt die Kamera-RMSSD für alle ohne Opt-in
/// und ohne Kennzeichnung (DEC-0079 V2).
enum MorningRmssdMark {
  /// Keine Markierung (lnRMSSD bestanden oder Entwicklermodus).
  none,

  /// „eingeschränkt“ oder „nicht bestanden“: „ungenauer als erwartet“.
  inaccurate,

  /// Validierung nicht gelaufen: „noch nicht geprüft“.
  notChecked,
}

/// Was die Seite je Reihe zeigt.
class MorningTrendMarks {
  const MorningTrendMarks({required this.rmssd, required this.hrInaccurate});

  final MorningRmssdMark rmssd;

  /// Ruhepuls „nicht bestanden“: „ungenauer als erwartet“.
  final bool hrInaccurate;

  /// RMSSD wird gezeigt, geht aber in nichts ein (gesperrt oder ungeprüft):
  /// gedämpft gezeichnet.
  bool get rmssdLocked => rmssd != MorningRmssdMark.none;
}

/// Markierungen aus dem Stand des Verfahrens, für beide Haltungen gleich (K67).
/// Im Entwicklermodus und bei lnRMSSD „bestanden“ keine Markierung (DEC-0079
/// V2); die Zweige für „eingeschränkt“, „nicht bestanden“ und „nicht geprüft“
/// gelten nur für einen übergebenen anderen Stand.
MorningTrendMarks morningTrendMarks({
  required bool developerMode,
  Map<ValidationQuantity, ValidationState> state = ppgValidationState,
}) {
  if (developerMode) {
    return const MorningTrendMarks(
      rmssd: MorningRmssdMark.none,
      hrInaccurate: false,
    );
  }
  final rmssd = switch (state[ValidationQuantity.lnRmssdSupine]) {
    ValidationState.passed => MorningRmssdMark.none,
    ValidationState.limited ||
    ValidationState.failed => MorningRmssdMark.inaccurate,
    _ => MorningRmssdMark.notChecked,
  };
  return MorningTrendMarks(
    rmssd: rmssd,
    hrInaccurate: state[ValidationQuantity.restingHr] == ValidationState.failed,
  );
}
