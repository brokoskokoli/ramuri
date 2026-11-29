import 'package:core/core.dart';

import '../../l10n/app_localizations.dart';

/// Text einer verletzten Abschnittsregel (FR-0073). Die eine Zuordnung von
/// [SectionRule] zu Text; ein neuer Enum-Wert macht den `switch` unvollständig.
String sectionRuleText(AppLocalizations l10n, SectionRule rule) =>
    switch (rule) {
      SectionRule.tooShort => l10n.sectionReasonTooShort,
      SectionRule.paceVariation => l10n.sectionReasonPaceVariation,
      SectionRule.paceHalves => l10n.sectionReasonPaceHalves,
      SectionRule.heartRateHalves => l10n.sectionReasonHeartRateHalves,
      SectionRule.heartRateGaps => l10n.sectionReasonHeartRateGaps,
      SectionRule.lateRun => l10n.sectionReasonLateRun,
      SectionRule.gpsMedianAccuracy => l10n.sectionReasonGpsMedianAccuracy,
      SectionRule.gpsAccuracyShare => l10n.sectionReasonGpsAccuracyShare,
      SectionRule.gpsGap => l10n.sectionReasonGpsGap,
      SectionRule.gradient => l10n.sectionReasonGradient,
      SectionRule.intensityLow => l10n.sectionReasonIntensityLow,
      SectionRule.intensityHigh => l10n.sectionReasonIntensityHigh,
      SectionRule.tooSlow => l10n.sectionReasonTooSlow,
      SectionRule.speedUnavailable => l10n.sectionReasonSpeedUnavailable,
      SectionRule.heartRateUnavailable =>
        l10n.sectionReasonHeartRateUnavailable,
      SectionRule.heartRateBasisUnavailable =>
        l10n.sectionReasonHeartRateBasisUnavailable,
      SectionRule.heartRatePaceMismatch => l10n.sectionReasonPaceMismatch,
    };

/// Text eines Verwerfungsgrunds (PAR-032, PAR-033).
String sectionDiscardText(AppLocalizations l10n, EstimateDiscard discard) =>
    switch (discard) {
      EstimateDiscard.implausible => l10n.sectionDiscardImplausible,
      EstimateDiscard.incomplete => l10n.sectionDiscardIncomplete,
      EstimateDiscard.zeroWeight => l10n.sectionDiscardZeroWeight,
    };

final Map<String, SectionRule> _rulesByName = SectionRule.values.asNameMap();

/// Gründe eines nicht verwendeten Abschnitts (FR-0059): die gespeicherten
/// verletzten Regeln in ihrer Reihenfolge, sonst der Verwerfungsgrund.
/// Namen, die keine [SectionRule] sind (Einschränkungen nach [SectionCaveat],
/// unbekannte Namen etwa aus einem neueren Archiv), werden übersprungen.
/// `null`, wenn es nichts zu sagen gibt.
String? sectionReasonsText(
  AppLocalizations l10n,
  ValueSection section, {
  required bool used,
}) {
  if (used) return null;
  final rules = [
    for (final name in section.reasons)
      if (_rulesByName[name] case final rule?) sectionRuleText(l10n, rule),
  ];
  if (rules.isNotEmpty) return l10n.explSectionReasons(rules.join(', '));
  final discard = section.discard;
  if (discard != null) {
    return l10n.explSectionReasons(sectionDiscardText(l10n, discard));
  }
  return null;
}
