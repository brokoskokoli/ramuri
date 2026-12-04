import '../goals/training_goal.dart';

/// Kennung und Version der Planerzeugung (NFR-0001, NFR-0005).
const String planMethod = 'weekly-time-course';

/// Steigt bei jeder Änderung der Logik (auch ohne neuen Parameterwert), der
/// Parameterstand bei jeder Änderung eines Werts. 2: Zeitziel mit harter
/// Einheit steigert bis zur Passform (T1, NB4); die Rotation der harten Formen
/// rückt in jeder Woche mit vorgesehener harter Einheit weiter. 3: „30 min
/// am Stück“ ohne Geh-Lauf-Abfolge auch aus der Start-Wochenzeit der
/// Eingaben (Stand aus Läufen, PAR-192; `planCanRunContinuous30`). 4: Anpassung
/// von selbst nur nach unten und Nachfrage (PAR-200, PAR-201), Neustart nach
/// Pause (PAR-202), „keine harte Einheit bis“ und Zählung der leichteren
/// Wochen über einen Neustart hinweg (PAR-194; `PlanInputs.weekCountOffset`),
/// Vorschlag „Woche wiederholen“ in der Geh-Lauf-Phase (PAR-140). 5:
/// Automatische Auslöser geben die gehaltenen Tage an die Rechnung
/// (`generatePlan(heldDays:)`); die Wochenzeit bleibt nach bestätigter
/// Verschiebung und absolviertem Lauf erhalten. 6: Lockerung nach PAR-173
/// bei „adaptiv“ (FR-0216, `applyRecoveryEase`); eine gelockerte Einheit vor
/// heute zählt als harte Einheit ihrer Woche (`generatePlan(easedHardDays:)`).
/// 7: Abweichung von der Einheit (PAR-235): bei „adaptiv“ zählt ein deutlich
/// längerer oder härterer Lauf mit der echten Bewegungszeit
/// (`generatePlan(countedMinutes:)`), ein intensiv gelaufener lockerer Lauf
/// als harte Einheit der Woche (`generatePlan(intensiveRunDays:)`); bei „fix“
/// tauscht die nächste harte Einheit den Tag (`applyRunSpacingSwap`).
/// 8: Eine andere Sportart, die eine lockere Einheit ersetzt (PAR-233), zählt
/// mit Bewegungszeit und RPE für die Wochenprüfung (PAR-201); eine intensive
/// andere Sportart zählt für den Abstand zu harten Einheiten (PAR-059).
/// 9: Abstandstage nach Beintraining (PAR-239): bei „adaptiv“ wird die harte
/// Einheit an jedem Abstandstag ab heute locker (PAR-241, Ursache
/// `legTraining`), bei jeder Rechnung neu bestimmt statt gehalten.
/// 10: Morgenfrage „Beine“ (PAR-244): bei „adaptiv“ und Stufe 5 wird die
/// harte Einheit von heute locker (Ursache `legFeeling`), ebenso neu
/// bestimmt.
const int planMethodVersion = 10;

/// Stand der Parameter (ADR-0010 Punkt 1: `parameter_version`). Steigt, wenn
/// sich ein Wert in [PlanParameters] ändert.
const int planParameterVersion = 5;

/// Alle Zahlen des Wochenzeit-Verlaufs, jede mit ihrer Regel. Nichts davon
/// steht außerhalb dieser Klasse. Voreinstellung sind die Werte aus
/// `planning-rules.md`; ändert sich einer, steigen Methodenversion und
/// Parameterstand.
class PlanParameters {
  const PlanParameters({
    this.rateBelowMid = 0.10,
    this.rateMid = 0.07,
    this.rateHigh = 0.05,
    this.midThresholdMinutes = 120,
    this.highThresholdMinutes = 240,
    this.lighterWeekEvery = 4,
    this.lighterWeekReduction = 0.20,
    this.reductionWeeksShort = 1,
    this.reductionShareShort = 0.30,
    this.reductionWeeksHalf = 2,
    this.reductionShareHalf = 0.40,
    this.peakLeadWeeks = 4,
    this.longestRunShareThreePlus = 0.40,
    this.longestRunShareTwo = 0.60,
    this.entryWeeks = 4,
    this.openHorizonWeeks = 26,
    this.dampingIterations = 40,
    this.hardMinContinuousMinutes = 30,
    this.hardLongFromWeeklyMinutes = 180,
    this.intervalsShort = const HardBlocks(
      reps: 4,
      workMinutes: 3,
      pauseMinutes: 3,
    ),
    this.intervalsLong = const HardBlocks(
      reps: 6,
      workMinutes: 3,
      pauseMinutes: 3,
    ),
    this.tempoShort = const HardBlocks(
      reps: 2,
      workMinutes: 8,
      pauseMinutes: 2,
    ),
    this.tempoLong = const HardBlocks(
      reps: 2,
      workMinutes: 12,
      pauseMinutes: 2,
    ),
    this.progressiveBlockShort = 10,
    this.progressiveBlockLong = 15,
    this.warmUpMinutes = 10,
    this.coolDownMinutes = 5,
    this.minGapDays = 2,
    this.completedIntensiveMinRpe = 7,
    this.completedIntensiveMinHighHrMinutes = 10,
    this.deviationTimeFactor = 2.0,
    this.deviationRpeSteps = 3,
    this.replaceMinShare = 2 / 3,
    this.replaceMaxPerWeek = 1,
    this.continuousRunMinutes = 30,
    this.peakFallbackShort = 35,
    this.peakFallbackTen = 65,
    this.peakFallbackHalf = 100,
    this.peakHalfMarathonKm = 16,
    this.peakMaxMinutes = 120,
    this.peakMinEasyRuns = 3,
    this.easyWindowWeeks = 6,
    this.largeChangeShare = 0.10,
    this.feedbackIntervalDays = 14,
    this.feedbackStep = 0.10,
    this.repeatBelowShare = 0.5,
    this.holdBelowShare = 0.8,
    this.fatigueRpe = 6,
    this.fatigueRuns = 2,
    this.fatigueWindowRuns = 3,
    this.fatigueReduction = 0.10,
    this.fatigueMaxWellbeing = 2,
    this.fatigueMaxAgeDays = 3,
    this.underloadRuns = 2,
    this.underloadWindowRuns = 3,
    this.pauseMinDays = 7,
    this.pauseLongDays = 14,
    this.pauseNewStartDays = 56,
    this.pauseShortShare = 0.8,
    this.pauseLongShare = 0.5,
    this.pauseShortNoHardWeeks = 1,
    this.pauseLongNoHardWeeks = 2,
    this.walkRunRepeatRpe = 6,
    this.walkRunRepeatMinDone = 2,
    this.legRestModerateDays = 1,
    this.legRestHardDays = 2,
  });

  /// PAR-193: Steigerung je Woche unter [midThresholdMinutes] (+10 %).
  final double rateBelowMid;

  /// PAR-193: von [midThresholdMinutes] bis unter [highThresholdMinutes]
  /// (+7 %).
  final double rateMid;

  /// PAR-193: ab [highThresholdMinutes] (+5 %).
  final double rateHigh;

  /// PAR-193: 2 h.
  final int midThresholdMinutes;

  /// PAR-193: 4 h.
  final int highThresholdMinutes;

  /// PAR-194: jede 4. Woche leichter.
  final int lighterWeekEvery;

  /// PAR-194: 20 % weniger Wochenzeit.
  final double lighterWeekReduction;

  /// PAR-199: 5 km und 10 km, 1 Woche …
  final int reductionWeeksShort;

  /// PAR-199: … mit 30 % weniger.
  final double reductionShareShort;

  /// PAR-199: Halbmarathon, 2 Wochen …
  final int reductionWeeksHalf;

  /// PAR-199: … mit 40 % weniger.
  final double reductionShareHalf;

  /// PAR-199: Die Zielspitze liegt rund 4 Wochen vor der Reduktion.
  final int peakLeadWeeks;

  /// PAR-195: längster Lauf bei 3 und mehr Lauftagen, Anteil der Wochenzeit.
  final double longestRunShareThreePlus;

  /// PAR-195: bei 2 Lauftagen (bei 1 Lauftag der ganze Lauf, Anteil 1).
  final double longestRunShareTwo;

  /// Dauer der Phase „Einstieg“ in Wochen, wenn keine Geh-Lauf-Abfolge
  /// vorausgeht (FR-0141). Keine PAR-Regel, eigene Wahl (gemeldet).
  final int entryWeeks;

  /// Horizont in Wochen für ein Ziel ohne Datum (PAR-196: „läuft fort“).
  /// Keine PAR-Regel, Annahme (gemeldet).
  final int openHorizonWeeks;

  /// Schritte der Bisektion für die gedämpfte Steigerung (PAR-199). Technisch.
  final int dampingIterations;

  /// PAR-198: harte Einheit nur, wenn 30 min am Stück gehen (und ab 3 Läufen,
  /// siehe [hardMinRunDays]). Zugleich die Mindestdauer des progressiven Laufs
  /// (eigene Wahl, gemeldet).
  final int hardMinContinuousMinutes;

  /// PAR-198: ab 3 h Wochenzeit die längere Form der harten Einheit.
  final int hardLongFromWeeklyMinutes;

  /// PAR-198: Intervalle 4 × 3 min, Trabpause 3 min (kürzere Form).
  final HardBlocks intervalsShort;

  /// PAR-198: Intervalle 6 × 3 min ab 3 h Wochenzeit.
  final HardBlocks intervalsLong;

  /// PAR-198: Tempodauerlauf 2 × 8 min, Trabpause 2 min (kürzere Form).
  final HardBlocks tempoShort;

  /// PAR-198: Tempodauerlauf 2 × 12 min ab 3 h Wochenzeit.
  final HardBlocks tempoLong;

  /// PAR-198: progressiver Lauf mit 10 min Endblock (kürzere Form).
  final int progressiveBlockShort;

  /// PAR-198: 15 min Endblock ab 3 h Wochenzeit.
  final int progressiveBlockLong;

  /// PAR-120: Aufwärmen 10 min locker (die optionalen Steigerungen entfallen).
  final int warmUpMinutes;

  /// PAR-121: Abwärmen 5 bis 10 min; gewählt ist der untere Wert (eigene
  /// Wahl, gemeldet).
  final int coolDownMinutes;

  /// PAR-059: Zwischen zwei intensiven Einheiten liegt ein voller Kalendertag,
  /// der Abstand der Tage ist also mindestens 2.
  final int minGapDays;

  /// PAR-058: Ein absolvierter Lauf gilt ab dieser RPE-Angabe als intensiv
  /// (für den Abstand, PAR-059).
  final int completedIntensiveMinRpe;

  /// PAR-058: Ein absolvierter Lauf gilt auch als intensiv, wenn er
  /// mindestens so viele Minuten bei mindestens 80 % HFmax lag (Laufwert
  /// `high_hr_time`, Verfahren `high-hr-time`).
  final int completedIntensiveMinHighHrMinutes;

  /// PAR-235: „Deutlich mehr“ ab dieser Bewegungszeit als Vielfaches der
  /// geplanten Dauer der Einheit (2,0).
  final double deviationTimeFactor;

  /// PAR-235: „Deutlich mehr“ ab so vielen RPE-Stufen über der Obergrenze der
  /// Vorgabe der Einheit (PAR-105), 3.
  final int deviationRpeSteps;

  /// PAR-239: Abstandstage nach einem Beintraining der Stufe „mittel“
  /// (Kalendertage nach dem Tag des Nachtrags), 1.
  final int legRestModerateDays;

  /// PAR-239: Abstandstage nach einem Beintraining der Stufe „hart“, 2.
  final int legRestHardDays;

  /// PAR-058 für einen absolvierten Lauf: intensiv bei mindestens
  /// [completedIntensiveMinHighHrMinutes] Minuten bei mindestens 80 % HFmax
  /// ODER einer RPE-Angabe ab [completedIntensiveMinRpe]. [highHrMinutes] ist
  /// `null`, wenn der Wert fehlt oder nicht verfügbar ist (ohne Puls oder
  /// HFmax); dann zählt nur die RPE-Angabe.
  bool completedIntensive({int? rpe, double? highHrMinutes}) =>
      (highHrMinutes != null &&
          highHrMinutes >= completedIntensiveMinHighHrMinutes) ||
      (rpe != null && rpe >= completedIntensiveMinRpe);

  /// Kennzeichen eines absolvierten Laufs für die Anzeige (FR-0171): `true`
  /// intensiv, `false` locker nach [completedIntensive]; `null` ohne beide
  /// Angaben (weder Zeit bei mindestens 80 % HFmax noch RPE), dann zeigt die
  /// App kein Kennzeichen.
  bool? completedIntensity({int? rpe, double? highHrMinutes}) =>
      rpe == null && highHrMinutes == null
      ? null
      : completedIntensive(rpe: rpe, highHrMinutes: highHrMinutes);

  /// PAR-192: „30 min am Stück“; Grenze für die Ableitung aus dem Stand.
  final int continuousRunMinutes;

  /// PAR-205: Zielspitze (längster Lauf) ohne lockeres Tempo für 5 km.
  final int peakFallbackShort;

  /// PAR-205: ohne lockeres Tempo für 10 km.
  final int peakFallbackTen;

  /// PAR-205: ohne lockeres Tempo für den Halbmarathon.
  final int peakFallbackHalf;

  /// PAR-205: beim Halbmarathon läuft der längste Lauf 16 km im lockeren Tempo.
  final int peakHalfMarathonKm;

  /// PAR-205: höchstens 2 h.
  final int peakMaxMinutes;

  /// PAR-205: lockeres Tempo = Median aus mindestens 3 lockeren Läufen.
  final int peakMinEasyRuns;

  /// PAR-205: Fenster für lockere Läufe und (PAR-192) für den Stand aus
  /// vorhandenen Läufen, in Wochen.
  final int easyWindowWeeks;

  /// PAR-204: größere Änderung ab diesem Anteil Änderung der Wochenzeit.
  final double largeChangeShare;

  /// PAR-200: Nachfrage alle 14 Tage ab der letzten Antwort bzw. Anlage.
  final int feedbackIntervalDays;

  /// PAR-200: „zu leicht“ +10 %, „zu schwer“ −10 %.
  final double feedbackStep;

  /// PAR-201: unter der Hälfte geschafft: Woche wiederholen.
  final double repeatBelowShare;

  /// PAR-201: von der Hälfte bis unter 80 %: keine Steigerung.
  final double holdBelowShare;

  /// PAR-201: Ermüdung, wenn mindestens [fatigueRuns] der letzten
  /// [fatigueWindowRuns] lockeren Läufe RPE >= [fatigueRpe] hatten; dann
  /// −[fatigueReduction] und keine harte Einheit in der nächsten Woche.
  final int fatigueRpe;
  final int fatigueRuns;
  final int fatigueWindowRuns;
  final double fatigueReduction;

  /// PAR-188: gemeldete Ermüdung, wenn das Befinden beim letzten Lauf
  /// höchstens [fatigueMaxWellbeing] war und der Lauf höchstens
  /// [fatigueMaxAgeDays] Tage zurückliegt (Folge nach PAR-201).
  final int fatigueMaxWellbeing;
  final int fatigueMaxAgeDays;

  /// PAR-233: Die Bewegungszeit einer Sporteinheit, die eine lockere Einheit
  /// ersetzt, ist mindestens dieser Anteil der geplanten Dauer (zwei Drittel).
  final double replaceMinShare;

  /// PAR-233: höchstens so viele ersetzte Einheiten je Planwoche (Montag bis
  /// Sonntag).
  final int replaceMaxPerWeek;

  /// PAR-236: so viele der letzten [underloadWindowRuns] lockeren Läufe mit
  /// Puls und RPE sind „hart nach Puls, leicht empfunden“ (2 von 3).
  final int underloadRuns;

  /// PAR-236: Fenster der lockeren Läufe mit Puls und RPE (die letzten 3).
  final int underloadWindowRuns;

  /// PAR-202: Pause ab 7 Tagen; ab 14 Tagen die zweite Stufe; ab 56 Tagen
  /// neuer Start (PAR-192).
  final int pauseMinDays;
  final int pauseLongDays;
  final int pauseNewStartDays;

  /// PAR-202: Anteil der gelaufenen Woche und Wochen ohne harte Einheit.
  final double pauseShortShare;
  final double pauseLongShare;
  final int pauseShortNoHardWeeks;
  final int pauseLongNoHardWeeks;

  /// PAR-140: Wiederholung vorschlagen bei RPE >= 6 oder weniger als 2
  /// absolvierten Einheiten der Woche.
  final int walkRunRepeatRpe;
  final int walkRunRepeatMinDone;

  /// PAR-198: harte Einheit ab 3 Läufen je Woche.
  int get hardMinRunDays => 3;

  /// Reduktionswochen vor dem Termin (PAR-199).
  int reductionWeeks(GoalDistance d) =>
      d == GoalDistance.halfMarathon ? reductionWeeksHalf : reductionWeeksShort;

  /// Anteil, um den die Reduktionswochen unter der Wochenzeit liegen.
  double reductionShare(GoalDistance d) =>
      d == GoalDistance.halfMarathon ? reductionShareHalf : reductionShareShort;

  /// PAR-195: Anteil des längsten Laufs an der Wochenzeit.
  double longestRunShare(int runDays) => runDays <= 1
      ? 1
      : runDays == 2
      ? longestRunShareTwo
      : longestRunShareThreePlus;
}

/// Aufbau einer harten Einheit aus gleichen Blöcken (PAR-198): [reps]
/// Wiederholungen zu [workMinutes], dazwischen [pauseMinutes] Trabpause
/// (zwischen den Wiederholungen, nicht danach; Annahme, gemeldet).
class HardBlocks {
  const HardBlocks({
    required this.reps,
    required this.workMinutes,
    required this.pauseMinutes,
  });

  final int reps;
  final int workMinutes;
  final int pauseMinutes;

  /// Hauptteil in Minuten.
  int get mainMinutes => reps * workMinutes + (reps - 1) * pauseMinutes;
}
