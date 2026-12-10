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

/// Text einer Regel, nach der ein 100-m-Stück nicht verwertbar ist (PAR-252).
/// Die eine Zuordnung von [SegmentRule] zu Text; ein neuer Enum-Wert macht den
/// `switch` unvollständig.
String segmentRuleText(AppLocalizations l10n, SegmentRule rule) =>
    switch (rule) {
      SegmentRule.tooSlow => l10n.sectionReasonTooSlow,
      SegmentRule.heartRateUnavailable =>
        l10n.sectionReasonHeartRateUnavailable,
      SegmentRule.heartRateGaps => l10n.sectionReasonHeartRateGaps,
      SegmentRule.gpsGap => l10n.sectionReasonGpsGap,
      SegmentRule.gpsMedianAccuracy => l10n.sectionReasonGpsMedianAccuracy,
      SegmentRule.lateRun => l10n.sectionReasonLateRun,
      SegmentRule.loadNotPositive => l10n.segmentReasonLoadNotPositive,
      SegmentRule.implausible => l10n.sectionDiscardImplausible,
    };

/// Text eines Verwerfungsgrunds (PAR-032; `incomplete` und `zeroWeight` nur in
/// gespeicherten Werten bis Parameterversion 5).
String sectionDiscardText(AppLocalizations l10n, EstimateDiscard discard) =>
    switch (discard) {
      EstimateDiscard.implausible => l10n.sectionDiscardImplausible,
      EstimateDiscard.incomplete => l10n.sectionDiscardIncomplete,
      EstimateDiscard.zeroWeight => l10n.sectionDiscardZeroWeight,
    };

/// Text einer Einschränkung eines verwendeten Abschnitts (PAR-027, PAR-031).
/// Die eine Zuordnung von [SectionCaveat] zu Text; ein neuer Enum-Wert macht
/// den `switch` unvollständig.
String sectionCaveatText(AppLocalizations l10n, SectionCaveat caveat) =>
    switch (caveat) {
      SectionCaveat.limitedSpeed => l10n.sectionCaveatLimitedSpeed,
      SectionCaveat.noAltitude => l10n.sectionCaveatNoAltitude,
      SectionCaveat.noVerticalAccuracy => l10n.sectionCaveatNoVerticalAccuracy,
    };

final Map<String, SectionRule> _rulesByName = SectionRule.values.asNameMap();
final Map<String, SectionCaveat> _caveatsByName = SectionCaveat.values
    .asNameMap();

/// Zweite Zeile eines Abschnitts in der Erklärung (FR-0059).
///
/// Nicht verwendet: „Gründe: …“ mit den gespeicherten verletzten Regeln in
/// ihrer Reihenfolge, sonst dem Verwerfungsgrund; Einschränkungen werden hier
/// nicht genannt.
///
/// Verwendet: „Hinweise: …“ mit den gespeicherten Einschränkungen
/// ([SectionCaveat]) in ihrer Reihenfolge; Regelnamen und Verwerfungsgrund
/// zählen hier nicht.
///
/// Unbekannte Namen (etwa aus einem neueren Archiv) werden übersprungen.
/// `null`, wenn es nichts zu sagen gibt.
String? sectionReasonsText(
  AppLocalizations l10n,
  ValueSection section, {
  required bool used,
}) {
  if (used) {
    final notes = [
      for (final name in section.reasons)
        if (_caveatsByName[name] case final caveat?)
          sectionCaveatText(l10n, caveat),
    ];
    return notes.isEmpty ? null : l10n.explSectionNotes(notes.join(', '));
  }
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
