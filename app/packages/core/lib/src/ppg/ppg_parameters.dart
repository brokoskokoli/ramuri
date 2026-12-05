import 'dart:math' as math;

import '../algorithm_category.dart';

/// Kennung und Version des Kamera-PPG-Verfahrens (NFR-0001, NFR-0005).
/// Version 1 = Port von `PpgAnalyzer.kt` im Stand `algo-v0.4-frozen`, festes Fenster 5 bis 65 s.
/// Version 2 (WP37, K66, K72) = zusätzlich wanderndes 60-s-Fenster in bis zu 120 s Aufnahme,
/// Ende beim ersten guten Fenster (ALGORITHMUS.md Abschn. 2); Qualitätsgrenzen unverändert.
/// Version 3 (PAR-230) = Schläge mit uneinigen Bezugspunkten zählen nicht für RMSSD, SDNN und
/// pNN50 (ALGORITHMUS.md Abschn. 8); Puls, Anteil gültiger Intervalle und Fensterwahl unverändert.
/// Version 4 = Aufnahme mit festem Fokus, ohne optische und Videostabilisierung (ADR-0011,
/// Nachtrag 2026-11-21); Auswertung unverändert.
/// Version 5 = wie 4, dazu Antibanding aus und nach der Einschwingzeit die längste Belichtung bei
/// der Bildrate (ADR-0011, Nachtrag 2026-11-22); Auswertung unverändert.
/// Version 6 = wie 5, dazu Neusperre der Belichtung nach einem Helligkeitssprung (PAR-245, PAR-246).
/// Version 7 = wie 6, dazu Aufnahme mit reduzierter Bildverarbeitung als Standard
/// (Rauschunterdrückung aus, Kanten aus, Tonwertkurve linear, Linsenschattierung fest;
/// ADR-0011, Nachtrag 2026-12-04); Auswertung unverändert.
const String ppgMethod = 'camera-ppg';
const int ppgMethodVersion = 7;

/// Stand der Referenz, aus der das Verfahren portiert ist.
const String ppgReference = 'algo-v0.4-frozen';

/// Kategorie des Verfahrens (NFR-0002): B, Heuristik.
const AlgorithmCategory ppgCategory = AlgorithmCategory.heuristic;

// Alle Konstanten stehen in ALGORITHMUS.md (gleicher Ordner), Abschnitt in
// Klammern. Gültigkeit des Messwerts im Alltag: PAR-160K.

/// Abtastrate des gleichmäßigen Rasters nach der Spline-Interpolation (Hz), Abschn. 3.
const double ppgGridRate = 100.0;

/// Bandpass 0,5 bis 4 Hz, Butterworth 2. Ordnung je Seite, phasenfrei, Abschn. 3.
const double ppgBandLowHz = 0.5;
const double ppgBandHighHz = 4.0;
const double ppgButterworthQ = 0.7071067811865476;

/// Länge des gleitenden Mittels für die Rohkurve ohne Drift (s), Abschn. 3.
const double ppgDetrendSeconds = 1.5;

/// Ränder beim Filtern: ungerade Spiegelung über so viele Sekunden, Abschn. 3.
const double ppgFilterPadSeconds = 3.0;

/// Mindestzahl an Bildern im Auswertebereich, sonst „zu wenige Bilder“, Abschn. 2.
const int ppgMinFrames = 50;

/// Konstante Rohwerte (Abschn. 2): Spannweite im Messfenster höchstens 1e-12 des größten
/// Betrags. Numerisch begründet, keine Amplitudenschwelle: Ein Bildmittelwert über N ≤ 2^24
/// Pixeln mit 8 Bit hat Stufen von mindestens 1/N, relativ zu 255 also über 2e-10; 1e-12
/// liegt darunter und über dem Rundungsrauschen von Summe und Mittel in Double (~1e-16 je
/// Operation).
const double ppgFlatRelativeTolerance = 1e-12;

/// Goertzel-Suche der Grundfrequenz, Abschn. 4: Raster 0,5 bis 4 Hz in 0,01-Hz-Schritten,
/// Grundton nur zwischen 0,7 und 3,5 Hz, Signalleistung bei f0 ± 0,08 Hz und 2·f0 ± 0,12 Hz.
const double ppgSpectrumStartHz = 0.5;
const double ppgSpectrumEndHz = 4.0;
const double ppgSpectrumStepHz = 0.01;
const double ppgPulseMinHz = 0.7;
const double ppgPulseMaxHz = 3.5;
const double ppgFundamentalHalfWidthHz = 0.08;
const double ppgHarmonicHalfWidthHz = 0.12;

/// Gipfelsuche, Abschn. 5.1: Mindestabstand max(0,27 s, 0,55 Perioden); Gipfel unter
/// 30 % der mittleren Höhe fallen weg.
const double ppgPeakMinDistanceSeconds = 0.27;
const double ppgPeakMinDistancePeriods = 0.55;
const double ppgPeakMinHeightFraction = 0.3;

/// Rückwärtssuche des steilsten Anstiegs vor dem Gipfel in Perioden, Abschn. 5.2.
const double ppgSlopeSearchPeriods = 0.6;

/// Vorlagenabgleich, Abschn. 5.3: Mindestkorrelation eines Schlags (darunter Artefakt),
/// Korrelation für die Vorlagenbildung ab dem zweiten Durchgang, Verschiebung ±0,12 s,
/// drei Durchgänge.
const double ppgMinCorrelation = 0.6;
const double ppgTemplateCorrelation = 0.7;
const double ppgTemplateMaxLagSeconds = 0.12;
const int ppgTemplatePasses = 3;

/// Fenster der Vorlage in Perioden vor und nach dem Anker, Abschn. 5.3:
/// ganzer Schlag (Gipfel als Anker) und Anstieg (steilster Anstieg als Anker).
const double ppgWholeBeatPreFraction = 0.35;
const double ppgWholeBeatPostFraction = 0.55;
const double ppgRiseBeatPreFraction = 0.18;
const double ppgRiseBeatPostFraction = 0.15;

/// Störabschnitte, Abschn. 6: Steigung über 2,5 × typischer Steigung oder Ausschlag über
/// 2 × typischer Gipfelhöhe; Stellen näher als 0,3 s werden verbunden, Rand 0,3 s.
const double ppgArtifactSlopeFactor = 2.5;
const double ppgArtifactAmplitudeFactor = 2.0;
const double ppgArtifactMarginSeconds = 0.3;

/// Ausreißerprüfung der Intervalle (nach Lipponen & Tarvainen 2019, vereinfacht), Abschn. 7:
/// lokaler Median über ±5 Intervalle, Schwelle 5,2 × halber Quartilsabstand, begrenzt auf
/// 8 bis 25 % des Medians; erlaubte Intervalle 0,27 bis 2,0 s.
const int ppgOutlierMedianRadius = 5;
const double ppgOutlierQuartileFactor = 5.2;
const double ppgOutlierMinFraction = 0.08;
const double ppgOutlierMaxFraction = 0.25;
const double ppgIntervalMinSeconds = 0.27;
const double ppgIntervalMaxSeconds = 2.0;

/// Pulsdifferenzen über 50 ms zählen für pNN50, Abschn. 8.
const double ppgPnnThresholdMs = 50.0;

/// Uneinige Schläge für die HRV (PAR-230, ab Version 3), Abschn. 8: Ein Schlag ist uneinig, wenn
/// sein Abstand „Vorlagenbezug Anstieg – lokaler steilster Anstieg“ um mehr als
/// [ppgInconsistentBeatMs] vom Median der Schläge k − [ppgInconsistentMedianRadius] bis
/// k + [ppgInconsistentMedianRadius] abweicht; seine beiden Intervalle zählen dann nicht für RMSSD,
/// SDNN und pNN50. Bleiben weniger als [ppgMinHrvDiffs] Differenzen benachbarter Intervalle, gibt
/// es keinen RMSSD und die Messung ist höchstens „eingeschränkt“ (Abschn. 10).
const double ppgInconsistentBeatMs = 15.0;
const int ppgInconsistentMedianRadius = 5;
const int ppgMinHrvDiffs = 20;

/// Auswahl der Signalquelle, Abschn. 9: brauchbar ab Q 0,25 und 60 % gültigen Intervallen;
/// Teilbereiche mit Q ab 70 % des besten gehen in die Kombination ein.
const double ppgSourceMinQuality = 0.25;
const double ppgSourceMinValidFraction = 0.6;
const double ppgBlockQualityFraction = 0.7;

/// Bewertung, Abschn. 10 (PAR-160K): unbrauchbar bei Q unter 0,25 oder unter 50 % gültigen
/// Intervallen; eingeschränkt bei Q unter 0,3, unter 70 % gültigen Intervallen oder
/// Zeitrauschen über 25 ms.
const double ppgUnusableQuality = 0.25;
const double ppgUnusableValidFraction = 0.5;
const double ppgLimitedQuality = 0.3;
const double ppgLimitedValidFraction = 0.7;
const double ppgLimitedTimingNoiseMs = 25.0;

/// Laufende Signalstufe (PAR-234): „gut“ nur mit höchstens so vielen ungültigen Schlagabständen im
/// Live-Fenster (nur Anzeige, keine Schwelle der Auswertung).
const int ppgLiveMaxInvalidIntervals = 1;

/// Messfenster der Referenz in Sekunden seit Aufnahmebeginn, Abschn. 2: Filter ab 3 s
/// (Einschwingen), Auswertung von 5 bis 65 s, Daten bis 66,5 s (Filterrand).
const PpgWindow ppgStandardWindow = PpgWindow(
  filterStart: 3.0,
  start: 5.0,
  end: 65.0,
  dataEnd: 66.5,
);

/// Fenstersuche der Morgenmessung (WP37, PAR-160K Auslegung (K66), ALGORITHMUS.md Abschn. 2):
/// Die Aufnahme dauert bis höchstens [ppgSearchMaxRecordSeconds] (einschließlich Filterrand);
/// ausgewertet wird das beste zusammenhängende Fenster von [ppgSearchWindowSeconds], dessen
/// Beginn frühestens bei `ppgStandardWindow.start` liegt und in Schritten von
/// [ppgSearchStepSeconds] wandert. Die Qualitätsgrenzen bleiben die aus Abschn. 10.
/// Werte: PAR-211 (120 s), PAR-212 (60 s), PAR-213 (1 s), docs/phase-2-3-rules.md Abschn. 7.1.
const double ppgSearchMaxRecordSeconds = 120.0;
const double ppgSearchWindowSeconds = 60.0;
const double ppgSearchStepSeconds = 1.0;

/// Filterrand eines Kandidatenfensters: Bilder ab Fensterbeginn minus [ppgSearchFilterLeadSeconds]
/// bis Fensterende plus [ppgSearchFilterTailSeconds] (wie `ppgStandardWindow`: 3 und 66,5 s bei 5 bis
/// 65 s). Die Aufnahme endet frühestens, wenn der Filterrand des Fensters vorliegt.
/// Werte: PAR-214 (2 s), PAR-215 (1,5 s).
const double ppgSearchFilterLeadSeconds = 2.0;
const double ppgSearchFilterTailSeconds = 1.5;

/// Einschwingzeit der Belichtung in s: Die Kamera sperrt sie so lange nach Aufnahmebeginn und nach
/// jedem Neu-Einschwingen (PAR-246; Kotlin `PpgCameraLogic.AE_LOCK_AT_SECONDS`).
const double ppgExposureLockSeconds = 2.5;

/// Frühester Fensterbeginn der Fenstersuche (ALGORITHMUS.md Abschn. 2): `ppgStandardWindow.start`,
/// nach einer Neusperre der Belichtung bei Sensorzeit [relockedAt] (PAR-246) so lange nach ihr wie
/// beim ersten Mal (`ppgStandardWindow.start - ppgExposureLockSeconds`, also 2,5 s), nie früher.
double ppgSearchStartMin({double? relockedAt}) => relockedAt == null
    ? ppgStandardWindow.start
    : math.max(
        ppgStandardWindow.start,
        relockedAt + (ppgStandardWindow.start - ppgExposureLockSeconds),
      );

/// Längen der jüngsten Abschnitte (s), die für die Anzeige des guten Stücks zusätzlich einzeln
/// analysiert werden (ALGORITHMUS.md Abschn. 2).
const List<double> ppgGoodStretchRecentSeconds = [ppgSearchWindowSeconds, 30.0];

/// Untergrenze der Anzeige des guten Stücks (s). Bei reinem Rauschen gewinnt aus sehr vielen
/// Teilstücken zufällig eines mit 70 % gültigen Intervallen (Auswahleffekt, A3: 40 Seeds, bis
/// 25,9 s); darunter zeigt die Anzeige 0. Wert: PAR-220.
const double ppgGoodStretchDisplayMinSeconds = 30.0;

/// Messfenster (Sekunden seit Aufnahmebeginn).
class PpgWindow {
  const PpgWindow({
    required this.filterStart,
    required this.start,
    required this.end,
    required this.dataEnd,
  });

  /// Bilder davor werden ignoriert (Einschwingen von Belichtung und Finger).
  final double filterStart;

  /// Beginn und Ende des Auswertefensters.
  final double start;
  final double end;

  /// Bilder danach werden ignoriert; Rand für das Filter.
  final double dataEnd;
}

/// Größte erlaubte Lücke zwischen zwei Bildern in Sekunden (Maintainer 2026-11-11, WP27,
/// PAR-218). Wer länger kein Bild bekommt, dessen Messung ist unbrauchbar: `evaluatePpg` meldet
/// `PpgQualityReason.frameGap` (geprüft zwischen den Bildern ab `filterStart` bis `dataEnd`).
const double ppgMaxFrameGapSeconds = 1.0;

/// Fingerprüfung (Maintainer 2026-11-11, WP27, Evidenz niedrig: 10 Messungen eines Handys einer
/// Person und eine Emulator-Szene, PAR-219): Mittel von Rot geteilt durch Mittel von Grün
/// über die Bilder im Messfenster (Mitte) unter diesem Wert ergibt „unbrauchbar, kein Finger“
/// (`PpgQualityReason.noFinger`). Mit Blitz auf der Haut absorbiert das Blut Grün weit stärker
/// als Rot; eine freie Szene hat Rot/Grün um 1 und darunter. Die Referenz prüft nur die Anzeige.
const double ppgMinRedGreenRatio = 1.5;

/// Kennung und Version der Kamerasuche (FR-0220, NFR-0001): Fingerprüfung und Lichtmenge je
/// Kamera aus den Vorschaubildern und die Empfehlung (PAR-227, PAR-228). Keine Pulsauswertung,
/// nur Anzeige und Vorschlag; gespeichert wird nur die gewählte Kamera.
/// Version 2 = Vorschau mit der Bildverarbeitung der Messung (Standard bzw. Diagnose-Schalter,
/// ADR-0011 Nachtrag 2026-12-04).
const String ppgCameraFinderMethod = 'camera-finder';
const int ppgCameraFinderMethodVersion = 2;

/// Kamerasuche im Wechsel (PAR-227): so lange ist jede Kamera nacheinander offen (Sekunden).
const double ppgCameraFinderTurnSeconds = 1.5;

/// Kamerasuche (PAR-227): gleitendes Mittel für Fingerprüfung und Lichtmenge über die Bilder
/// der letzten so vielen Sekunden Sensorzeit je Kamera (im Wechsel: der letzte Durchgang).
const double ppgCameraFinderWindowSeconds = 1.5;

/// Lichtmenge (PAR-228): Bezug der Empfindlichkeit; Lichtmenge = Rot / (Belichtungszeit in s ×
/// ISO / [ppgCameraFinderIsoReference]).
const double ppgCameraFinderIsoReference = 100;

/// Empfehlung (PAR-228): Liegt die zweitbeste Lichtmenge weniger als dieser Anteil unter der
/// besten, gilt die frühere der beiden in der Reihenfolge von `cameras()` (gegen Springen).
const double ppgCameraFinderLightTieRelative = 0.10;
