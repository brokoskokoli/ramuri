import 'package:core/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/readiness/readiness_texts.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/l10n/app_localizations_de.dart';
import 'package:running_app/l10n/app_localizations_en.dart';

import 'arb_language_test.dart' show load;
import 'helpers/local_clock.dart';

// WP34 Teil D1: Sprachregeln der Erholung (PAR-172, PAR-174, PAR-184,
// FR-0118). Kein „erholt“ oder „bereit“ in Sätzen; der Bandname „Gut erholt“
// bleibt (OQ-0029). Werte stehen als Schätzung mit Stufe und Grund (PAR-159).

final _forbidden = RegExp(
  r'erholt|bereit|\bready\b|recovered|rested|\bfit\b|diagnos|krank|\bill\b|'
  r'ermüdet|erholungszustand|verletzungsrisiko|überlastung|sicher|gesichert|'
  r'fatigued|injury|overload|\bsafe',
  caseSensitive: false,
);

/// Das einzige Wort der Liste, das ein Name sein darf, und die Verneinung.
const _allowedKeys = {
  'readinessBandWellRecovered': 'Gut erholt|Well recovered',
  'readinessNumberNote': 'Sie ist keine Diagnose|It is not a diagnosis',
  // Verneinung: die Gewichte sind Annahmen, keine gesicherten Werte.
  'readinessTotalNote': 'keine gesicherten Werte',
};

List<String> violations(Map<String, String> texts) => [
  for (final e in texts.entries)
    if (e.key.startsWith('readiness') &&
        _forbidden.hasMatch(
          _allowedKeys.containsKey(e.key)
              ? e.value.replaceAll(RegExp(_allowedKeys[e.key]!), '')
              : e.value,
        ))
      e.key,
];

void main() {
  test(
    'Textschlüssel `readiness…`: kein „erholt“/„bereit“, keine Diagnose',
    () {
      for (final loc in ['de', 'en']) {
        expect(violations(load(loc)), isEmpty, reason: loc);
      }
    },
  );

  test('die Prüfung erkennt Verstöße', () {
    expect(violations({'readinessX': 'Du bist gut erholt.'}), isNotEmpty);
    expect(violations({'readinessX': 'You are ready to train.'}), isNotEmpty);
    expect(violations({'readinessX': 'Bereit für Tempo'}), isNotEmpty);
    expect(violations({'readinessX': 'Das ist eine Diagnose.'}), isNotEmpty);
    // Der Bandname darf nur als ganzer Name stehen.
    expect(
      violations({'readinessBandWellRecovered': 'Gut erholt, bereit'}),
      isNotEmpty,
    );
    expect(violations({'readinessBandWellRecovered': 'Gut erholt'}), isEmpty);
    expect(violations({'other': 'bereit'}), isEmpty);
    // PAR-174: Zustands-, Risiko- und Sicherheitswörter.
    for (final w in [
      'Du bist ermüdet.',
      'Dein Erholungszustand ist schlecht.',
      'Hohes Verletzungsrisiko.',
      'Überlastung droht.',
      'Das ist sicher.',
      'You are fatigued.',
      'Injury risk is high.',
      'Overload ahead.',
      'It is safe to run.',
    ]) {
      expect(violations({'readinessX': w}), isNotEmpty, reason: w);
    }
    // „gesichert“ nur als Verneinung im Gewichtshinweis.
    expect(
      violations({'readinessTotalNote': 'Annahmen, keine gesicherten Werte.'}),
      isEmpty,
    );
    expect(
      violations({'readinessTotalNote': 'Annahmen, gesicherte Werte.'}),
      isNotEmpty,
    );
    expect(violations({'readinessX': 'keine gesicherten Werte'}), isNotEmpty);
  });

  for (final l in <AppLocalizations>[
    AppLocalizationsDe(),
    AppLocalizationsEn(),
  ]) {
    test('alle erzeugten Texte (${l.localeName}) halten die Regeln', () {
      final texts = <String>[
        for (final b in ReadinessBand.values)
          if (b != ReadinessBand.wellRecovered) readinessBandName(l, b),
        for (final lv in ReadinessLevel.values) readinessLevelWord(l, lv),
        for (final c in ReadinessLevelReasonCode.values)
          readinessReasonText(
            l,
            ReadinessLevelReason(c, count: 15, required: 18),
          ),
        for (final id in ReadinessFactorId.values) ...[
          readinessFactorName(l, id),
          for (final code in ReadinessMissingCode.values)
            for (final later in [false, true])
              readinessMissingText(
                l,
                _withReason(
                  id,
                  ReadinessMissingReason(
                    code,
                    count: 9,
                    required: 14,
                    windowStartHour: 4,
                    windowEndHour: 11,
                    laterIgnored: later,
                  ),
                ),
                id,
              ),
          for (final dir in ReadinessDirection.values)
            for (final cause in [null, ...ReadinessSleepCause.values])
              readinessDriverText(
                l,
                ReadinessDriver(
                  id: id,
                  source: ReadinessFactorSource.camera,
                  direction: dir,
                  impact: 1,
                  estimated: true,
                  fewMeasurements: true,
                  sleepCause: cause,
                ),
              ),
        ],
        for (final s in ReadinessFactorSource.values) readinessSourceName(l, s),
        l.readinessCatchUpStartMorning,
        l.readinessCatchUpEnterSleep,
        l.readinessCatchUpChangeSleep,
        l.readinessCatchUpSleepAtMorning,
        l.readinessCatchUpHealthConnect,
        l.readinessCatchUpWellbeing,
        for (final k in ReadinessFactKind.values)
          for (final z in [-1.0, 0.0, 1.0])
            readinessFactText(
              l,
              ReadinessFact(
                kind: k,
                source: ReadinessFactorSource.healthConnect,
                z: z,
                hours: 6,
              ),
            ),
        for (final k in [
          ReadinessFactKind.hrvDeviation,
          ReadinessFactKind.restingHeartRateDeviation,
        ])
          for (final today in [50.0, 53.0, 47.0])
            readinessFactText(
              l,
              ReadinessFact(
                kind: k,
                source: ReadinessFactorSource.healthConnect,
                z: 1,
                values: ReadinessValues(
                  windowMean: 50,
                  referenceMedian: 50,
                  today: today,
                  todayIsFallback: true,
                  decimals: 0,
                ),
              ),
            ),
        for (final m in MorningRmssdMark.values) ?readinessMarkText(l, m),
        // Detailseite und Verlauf (WP34 Teil D2).
        l.readinessFactorMeans('45,6', '46', '44', 'ms'),
        l.readinessScaleSemantics('a', 'b', 'c', 'd', 64),
        l.readinessHistoryTitle,
        l.readinessHistoryNote,
        l.readinessSeriesTitle('HRV', 'ms'),
        l.readinessSeriesOrigin('app.a'),
        l.readinessSeriesCamera('y'),
        l.readinessSeriesSemantics('HRV', 'Kamera', 12),
        l.readinessSeriesNone,
        l.readinessSectionLevel,
        l.readinessSectionDrivers,
        l.readinessSectionFactors,
        l.readinessSectionMissing,
        l.readinessSectionFacts,
        l.readinessSeriesLink,
        l.readinessMissingNone,
        l.readinessMissingNever,
        l.readinessCappedNote,
        l.readinessLoadOnlyLowers,
        l.readinessTotalNote(64),
        l.readinessWhereFromText,
        l.readinessWhereFromSources,
        l.readinessInsufficientNote,
        l.readinessWeight(25),
        l.readinessPartScore(60),
      ];
      expect(texts, isNotEmpty);
      for (final t in texts) {
        expect(t.trim(), isNotEmpty);
        // Erlaubt ist nur die Verneinung des Gewichtshinweises.
        final rest = t.replaceAll(_allowedKeys['readinessTotalNote']!, '');
        expect(_forbidden.hasMatch(rest), isFalse, reason: t);
      }
    });
  }

  test('Tatsache mit Zahl (PAR-171K), gerundet nach FR-0114', () {
    ReadinessFact fact(
      ReadinessFactKind k, {
      required double today,
      int decimals = 0,
      bool fallback = false,
    }) => ReadinessFact(
      kind: k,
      source: ReadinessFactorSource.healthConnect,
      z: -1,
      values: ReadinessValues(
        windowMean: 58,
        referenceMedian: 56,
        today: today,
        todayIsFallback: fallback,
        decimals: decimals,
      ),
    );
    final de = AppLocalizationsDe(), en = AppLocalizationsEn();
    final rhr = fact(ReadinessFactKind.restingHeartRateDeviation, today: 59);
    expect(
      readinessFactText(de, rhr),
      startsWith('Ruhepuls heute 3/min über deinem üblichen Wert'),
    );
    expect(
      readinessFactText(en, rhr),
      startsWith('Resting heart rate today 3/min above your usual value'),
    );
    expect(
      readinessFactText(
        de,
        fact(ReadinessFactKind.hrvDeviation, today: 52.4, decimals: 1),
      ),
      startsWith('HRV heute 3,6 ms unter deinem üblichen Wert'),
    );
    // Differenz zur Referenz (56) rundet auf 0 (das 7-Tage-Mittel ist 58): „auf deinem üblichen Wert“, keine Scheinpräzision.
    expect(
      readinessFactText(
        de,
        fact(ReadinessFactKind.restingHeartRateDeviation, today: 56),
      ),
      startsWith('Ruhepuls heute auf deinem üblichen Wert'),
    );
    // Ersatzwert (PAR-160) wird genannt.
    expect(
      readinessFactText(
        de,
        fact(
          ReadinessFactKind.restingHeartRateDeviation,
          today: 61,
          fallback: true,
        ),
      ),
      contains('Ersatzwert'),
    );
  });
}

/// Ergebnis ohne Faktoren, dessen einziger Grund [reason] für [id] ist.
ReadinessResult _withReason(
  ReadinessFactorId id,
  ReadinessMissingReason reason,
) {
  final r = computeReadiness(
    ReadinessInputs(
      today: DateTime.utc(2026, 11, 14),
      now: DateTime.utc(2026, 11, 14, 12),
      dayStart: localDayStart(
        DateTime.utc(2026, 11, 14, 12),
        LocalFakeClock(DateTime.utc(2026)),
      ),
    ),
  );
  return ReadinessResult(
    state: r.state,
    value: r.value,
    band: r.band,
    capped: r.capped,
    factors: r.factors,
    missing: r.missing,
    blockers: r.blockers,
    facts: r.facts,
    markedFacts: r.markedFacts,
    hasFreshMeasurement: r.hasFreshMeasurement,
    level: r.level,
    levelReasons: r.levelReasons,
    explanation: r.explanation,
    missingReasons: {id: reason},
  );
}
