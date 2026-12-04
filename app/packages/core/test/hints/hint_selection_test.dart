import 'package:core/core.dart';
import 'package:test/test.dart';

/// Hinweise der Basisstufe (PAR-174 bis PAR-184, FR-0106, FR-0107): jeder
/// Hinweis aus den Eingangsdaten belegt, ohne Auslöser nichts, Sperre PAR-175.
void main() {
  pauseQuestionTests();
  strengthTests();
  legTrainingTests();
  final today = DateTime.utc(2030, 3, 1);
  DateTime ago(int n) => today.subtract(Duration(days: n));

  PlanUnit unit(PlanUnitKind kind, {int? runId, DateTime? day}) => PlanUnit(
    id: 1,
    day: day ?? today,
    kind: kind,
    phase: PlanPhase.build,
    weekIndex: 0,
    minutes: 40,
    runId: runId,
    segments: const [],
  );

  HintTraining run(int daysAgo, {int? rpe, int? wellbeing, int minutes = 30}) =>
      HintTraining(
        day: ago(daysAgo),
        minutes: minutes,
        rpe: rpe,
        wellbeing: wellbeing,
        isRun: true,
      );

  HintInputs inputs({
    PlanUnit? planned,
    List<HintTraining> trainings = const [],
    List<EasyPlanFeedback> easy = const [],
    bool allRecorded = false,
    PauseAnswer? answer,
    List<ShownHint> shown = const [],
    DateTime? warning,
    PauseRestartMark? mark,
  }) => HintInputs(
    today: today,
    plannedToday: planned,
    trainings: trainings,
    easyPlanned: easy,
    allRecorded: allRecorded,
    pauseAnswer: answer,
    pauseRestart: mark,
    shown: shown,
    warningReportedOn: warning,
  );

  HintCode? code(HintInputs i) => selectHint(i).hint?.code;

  group('PAR-184: ohne Auslöser kein Hinweis', () {
    test('keine Daten: nichts, keine positive Meldung', () {
      final s = selectHint(inputs());
      expect(s.hint, isNull);
      expect(s.locked, isEmpty);
    });

    test('regelmäßiges Training ohne Auslöser: nichts', () {
      expect(
        code(
          inputs(
            planned: unit(PlanUnitKind.intervals),
            trainings: [run(2, rpe: 5), run(4, rpe: 4), run(6, rpe: 5)],
            allRecorded: true,
          ),
        ),
        isNull,
      );
    });
  });

  group('PAR-179 kurzer Abstand', () {
    final planned = unit(PlanUnitKind.intervals);
    test(
      'intensive Einheit heute, gestern RPE 7: Hinweis mit Beleg, Knopf',
      () {
        final h = selectHint(
          inputs(planned: planned, trainings: [run(1, rpe: 7)]),
        ).hint!;
        expect(h.code, HintCode.shortInterval);
        expect(h.action, HintAction.easyRun);
        expect(h.evidenceOf(EvidenceKey.lastIntensiveDaysAgo), 1);
        expect(h.evidenceOf(EvidenceKey.lastIntensiveRpe), 7);
        expect(h.evidenceOf(EvidenceKey.plannedKind), 'intervals');
      },
    );

    test('heute bereits absolviert zählt (Abstand 0)', () {
      final h = selectHint(
        inputs(planned: planned, trainings: [run(0, rpe: 8)]),
      ).hint!;
      expect(h.evidenceOf(EvidenceKey.lastIntensiveDaysAgo), 0);
    });

    test('Grenzfälle: RPE 6, vorgestern, locker geplant: kein Hinweis', () {
      expect(
        code(inputs(planned: planned, trainings: [run(1, rpe: 6)])),
        isNull,
      );
      expect(
        code(inputs(planned: planned, trainings: [run(2, rpe: 9)])),
        isNull,
      );
      expect(
        code(
          inputs(planned: unit(PlanUnitKind.easy), trainings: [run(1, rpe: 9)]),
        ),
        isNull,
      );
    });

    test('langer Lauf zählt als intensiv (PAR-058); RPE ohne Angabe nicht', () {
      expect(
        code(
          inputs(planned: unit(PlanUnitKind.long), trainings: [run(1, rpe: 7)]),
        ),
        HintCode.shortInterval,
      );
      expect(code(inputs(planned: planned, trainings: [run(1)])), isNull);
    });

    test('Einheit schon gelaufen oder Ruhetag: kein Hinweis', () {
      expect(
        code(
          inputs(
            planned: unit(PlanUnitKind.intervals, runId: 3),
            trainings: [run(1, rpe: 7)],
          ),
        ),
        isNull,
      );
      expect(
        code(
          inputs(planned: unit(PlanUnitKind.rest), trainings: [run(1, rpe: 7)]),
        ),
        isNull,
      );
    });

    test('Nachtrag (kein Lauf) zählt als absolviert', () {
      final t = HintTraining(day: ago(1), minutes: 40, rpe: 8, isRun: false);
      expect(code(inputs(planned: planned, trainings: [t])), isNotNull);
    });
  });

  group('PAR-178 Anstieg vor Tag 126', () {
    // Erster Lauf vor 40 Tagen; 21 Tage davor: 3 Läufe à 60 min = 60 min je
    // Woche; letzte 7 Tage: Summe in Minuten.
    List<HintTraining> base({required int last7}) => [
      run(40, minutes: 10),
      run(15, minutes: 60),
      run(18, minutes: 60),
      run(21, minutes: 60),
      run(2, minutes: last7),
    ];

    test('genau 1,5-fach (90 von 60): Hinweis, mit Belegen, ohne Knopf', () {
      final h = selectHint(
        inputs(trainings: base(last7: 90), allRecorded: true),
      ).hint!;
      expect(h.code, HintCode.steepIncrease);
      expect(h.action, isNull);
      expect(h.evidenceOf(EvidenceKey.activeMinutes7d), 90);
      expect(h.evidenceOf(EvidenceKey.weeklyAverageMinutes21d), 60.0);
    });

    test('knapp darunter: kein Hinweis', () {
      // Wochenschnitt 60: 1,5-fach = 90, also 89 zu wenig.
      expect(
        code(inputs(trainings: base(last7: 89), allRecorded: true)),
        isNull,
      );
    });

    test('ohne Zusage und ohne bestätigte Pause: kein Hinweis', () {
      expect(code(inputs(trainings: base(last7: 200))), isNull);
      expect(
        code(
          inputs(
            trainings: base(last7: 200),
            answer: PauseAnswer(paused: false, on: ago(1)),
          ),
        ),
        isNull,
      );
    });

    test('bestätigte Pause genügt statt der Zusage', () {
      expect(
        code(
          inputs(
            trainings: base(last7: 200),
            answer: PauseAnswer(paused: true, on: ago(10)),
          ),
        ),
        HintCode.steepIncrease,
      );
    });

    test('eine alte bestätigte Pause (vor über 27 Tagen) genügt nicht', () {
      expect(
        code(
          inputs(
            trainings: base(last7: 200),
            answer: PauseAnswer(paused: true, on: ago(28)),
          ),
        ),
        isNull,
      );
    });

    test('unter 28 Tagen Daten und ab Tag 126: kein Hinweis', () {
      final young = [run(27, minutes: 60), run(2, minutes: 500)];
      expect(code(inputs(trainings: young, allRecorded: true)), isNull);
      final old = [run(126, minutes: 60), ...base(last7: 500)];
      expect(code(inputs(trainings: old, allRecorded: true)), isNull);
      final edge = [run(125, minutes: 10), ...base(last7: 500)];
      expect(
        code(inputs(trainings: edge, allRecorded: true)),
        HintCode.steepIncrease,
      );
    });

    test('Wochenschnitt 0: kein Hinweis', () {
      final t = [run(40, minutes: 5), run(2, minutes: 500)];
      expect(code(inputs(trainings: t, allRecorded: true)), isNull);
    });

    // Grenzen der Fenster: 0 = heute, 0 bis 6 sind die letzten 7 Tage,
    // 7 bis 27 die 21 Tage davor, ab 28 zählt nichts mehr.
    (num, num) windows(int probeAgo) {
      final h = selectHint(
        inputs(
          trainings: [...base(last7: 200), run(probeAgo, minutes: 30)],
          allRecorded: true,
        ),
      ).hint!;
      expect(h.code, HintCode.steepIncrease);
      return (
        h.evidenceOf(EvidenceKey.activeMinutes7d) as num,
        h.evidenceOf(EvidenceKey.weeklyAverageMinutes21d) as num,
      );
    }

    test('Training vor 6 Tagen zählt zu den letzten 7 Tagen', () {
      expect(windows(6), (230, 60.0));
    });

    test('Training vor 7 Tagen zählt zum Vergleichsfenster', () {
      expect(windows(7), (200, 70.0));
    });

    test('Training vor 27 Tagen zählt noch zum Vergleichsfenster', () {
      expect(windows(27), (200, 70.0));
    });

    test('Training vor 28 Tagen zählt zu keinem Fenster', () {
      expect(windows(28), (200, 60.0));
    });
  });

  group('PAR-180/181 Pause', () {
    test('7 Tage mit Zusage: Pause, Belege', () {
      final h = selectHint(inputs(trainings: [run(7)], allRecorded: true))
          .hint!;
      expect(h.code, HintCode.pause);
      expect(h.evidenceOf(EvidenceKey.daysSinceTraining), 7);
      expect(h.evidenceOf(EvidenceKey.lastTrainingDay), ago(7));
      expect(h.action, isNull);
    });

    test('6 Tage: nichts; 55 Tage Pause, 56 Tage lange Pause', () {
      expect(code(inputs(trainings: [run(6)], allRecorded: true)), isNull);
      expect(
        code(inputs(trainings: [run(55)], allRecorded: true)),
        HintCode.pause,
      );
      expect(
        code(inputs(trainings: [run(56)], allRecorded: true)),
        HintCode.longPause,
      );
    });

    test(
      'Beleg planRestarted: nur mit Merker „restart“ zum letzten Training',
      () {
        Object? restarted(PauseRestartMark? mark, {int days = 10}) =>
            selectHint(
              inputs(trainings: [run(days)], allRecorded: true, mark: mark),
            ).hint!.evidenceOf(EvidenceKey.planRestarted);
        expect(restarted(null), false);
        expect(
          restarted(PauseRestartMark(day: ago(10), restarted: true)),
          true,
        );
        expect(
          restarted(PauseRestartMark(day: ago(10), restarted: false)),
          false,
        );
        expect(
          restarted(PauseRestartMark(day: ago(30), restarted: true)),
          false,
        );
      },
    );

    test('ab 56 Tagen bietet der Hinweis den neuen Einstieg an (PAR-181)', () {
      HintAction? action(int days, {PauseRestartMark? mark}) => selectHint(
        inputs(trainings: [run(days)], allRecorded: true, mark: mark),
      ).hint!.action;
      expect(action(55), isNull);
      expect(action(56), HintAction.newStart);
      expect(
        action(56, mark: PauseRestartMark(day: ago(56), restarted: true)),
        isNull,
      );
      expect(
        action(56, mark: PauseRestartMark(day: ago(80), restarted: true)),
        HintAction.newStart,
      );
    });

    test('ohne Zusage und ohne Bestätigung: nichts (Pause unbekannt)', () {
      expect(code(inputs(trainings: [run(20)])), isNull);
      expect(
        code(
          inputs(
            trainings: [run(20)],
            answer: PauseAnswer(paused: false, on: ago(1)),
          ),
        ),
        isNull,
      );
    });

    test(
      'bestätigte Pause zählt nur, wenn sie nach dem letzten Training kam',
      () {
        expect(
          code(
            inputs(
              trainings: [run(20)],
              answer: PauseAnswer(paused: true, on: ago(5)),
            ),
          ),
          HintCode.pause,
        );
        expect(
          code(
            inputs(
              trainings: [run(20)],
              answer: PauseAnswer(paused: true, on: ago(30)),
            ),
          ),
          isNull,
        );
      },
    );

    test('kein Training überhaupt: nichts', () {
      expect(code(inputs(allRecorded: true)), isNull);
    });
  });

  group('PAR-182 Anstrengung über Plan', () {
    final planned = unit(PlanUnitKind.tempo);
    EasyPlanFeedback e(int daysAgo, int? rpe) =>
        EasyPlanFeedback(day: ago(daysAgo), rpe: rpe);

    test('2 von 3 mit RPE 6: Hinweis mit Beleg und Knopf', () {
      final h = selectHint(
        inputs(planned: planned, easy: [e(2, 6), e(4, 3), e(6, 8)]),
      ).hint!;
      expect(h.code, HintCode.effortAbovePlan);
      expect(h.action, HintAction.easyRun);
      expect(h.evidenceOf(EvidenceKey.easyRunsConsidered), 3);
      expect(h.evidenceOf(EvidenceKey.easyRunsAboveRpe), 2);
    });

    test('nur 1 von 3, RPE 5, fehlende RPE: kein Hinweis', () {
      expect(
        code(inputs(planned: planned, easy: [e(2, 6), e(4, 5), e(6, 5)])),
        isNull,
      );
      expect(
        code(inputs(planned: planned, easy: [e(2, 6), e(4, null), e(6, 7)])),
        HintCode.effortAbovePlan,
      );
      expect(
        code(inputs(planned: planned, easy: [e(2, 6), e(4, null), e(6, null)])),
        isNull,
      );
    });

    test('nur die letzten 3 zählen', () {
      expect(
        code(
          inputs(
            planned: planned,
            easy: [e(2, 6), e(4, 3), e(6, 3), e(8, 9), e(10, 9)],
          ),
        ),
        isNull,
      );
    });

    group('PAR-242 Einheit an einem Abstandstag', () {
      ManualTraining legs(
        int daysAgo,
        LegTrainingLevel? level, {
        ManualTrainingKind kind = ManualTrainingKind.strengthLegs,
      }) => ManualTraining(
        day: ago(daysAgo),
        kind: kind,
        duration: const Duration(minutes: 45),
        rpe: 7,
        legLevel: level,
      );
      HintCode? withLegs(
        List<EasyPlanFeedback> easy,
        List<ManualTraining> legTrainings, {
        PlanAdaptationMode mode = PlanAdaptationMode.fixed,
      }) => code(
        HintInputs(
          today: today,
          plannedToday: planned,
          easyPlanned: easy,
          legRest: legRestDays(legTrainings),
          adaptation: mode,
        ),
      );
      // RPE 6 vor 2 Tagen, RPE 7 vor 4 Tagen, RPE 3 vor 6 Tagen.
      final easy = [e(2, 6), e(4, 7), e(6, 3)];

      test('2 von 3 mit RPE ≥ 6, eine am Abstandstag: kein Hinweis, in '
          'beiden Modi', () {
        for (final mode in PlanAdaptationMode.values) {
          expect(
            withLegs(easy, [legs(3, LegTrainingLevel.moderate)], mode: mode),
            isNull,
            reason: 'mittel, ${mode.name}',
          );
          expect(
            withLegs(easy, [legs(5, LegTrainingLevel.hard)], mode: mode),
            isNull,
            reason: 'hart, erster Tag, ${mode.name}',
          );
          expect(
            withLegs(easy, [legs(6, LegTrainingLevel.hard)], mode: mode),
            isNull,
            reason: 'hart, zweiter Tag, ${mode.name}',
          );
        }
      });

      test('beide außerhalb der Abstandstage: Hinweis wie heute, in beiden '
          'Modi', () {
        for (final mode in PlanAdaptationMode.values) {
          expect(
            withLegs(easy, const [], mode: mode),
            HintCode.effortAbovePlan,
          );
          // „mittel“ vor 7 Tagen: Abstandstag ist der mit RPE 3.
          expect(
            withLegs(easy, [legs(7, LegTrainingLevel.moderate)], mode: mode),
            HintCode.effortAbovePlan,
          );
          // „mittel“ vor 6 Tagen: Abstandstag vor 5 Tagen; die Einheit vor
          // 4 Tagen (zweiter Tag danach) zählt wieder.
          expect(
            withLegs(easy, [legs(6, LegTrainingLevel.moderate)], mode: mode),
            HintCode.effortAbovePlan,
          );
          // „hart“ vor 7 Tagen: dritter Tag danach zählt wieder.
          expect(
            withLegs(easy, [legs(7, LegTrainingLevel.hard)], mode: mode),
            HintCode.effortAbovePlan,
          );
          expect(
            withLegs(easy, [legs(3, LegTrainingLevel.light)], mode: mode),
            HintCode.effortAbovePlan,
          );
          expect(
            withLegs(easy, [
              legs(3, null, kind: ManualTrainingKind.strengthUpper),
            ], mode: mode),
            HintCode.effortAbovePlan,
          );
        }
      });

      test('die Einheit am Abstandstag bleibt im Fenster: ältere rücken nicht '
          'nach; RPE 10 am Abstandstag zählt nicht', () {
        final legRest = [legs(2, LegTrainingLevel.moderate)];
        // Letzte 3: RPE 7 (Abstandstag), 6, 3; davor zweimal RPE 9.
        final window = [e(1, 7), e(2, 6), e(4, 3), e(6, 9), e(8, 9)];
        expect(withLegs(window, const []), HintCode.effortAbovePlan);
        expect(withLegs(window, legRest), isNull);
        expect(
          withLegs(
            [e(2, 10), e(4, 3), e(6, 6)],
            [legs(3, LegTrainingLevel.moderate)],
          ),
          isNull,
        );
      });
    });

    test('ohne geplante Einheit heute oder bei Ruhetag: kein Hinweis', () {
      expect(code(inputs(easy: [e(2, 7), e(4, 7), e(6, 7)])), isNull);
      expect(
        code(
          inputs(
            planned: unit(PlanUnitKind.rest),
            easy: [e(2, 7), e(4, 7), e(6, 7)],
          ),
        ),
        isNull,
      );
    });
  });

  group('PAR-183 / PAR-188 Befinden', () {
    test('Befinden 2 beim letzten Lauf, 3 Tage alt: Hinweis', () {
      final h = selectHint(inputs(trainings: [run(3, wellbeing: 2, rpe: 4)]))
          .hint!;
      expect(h.code, HintCode.lowWellbeing);
      expect(h.action, HintAction.easyRun);
      expect(h.evidenceOf(EvidenceKey.wellbeing), 2);
      expect(h.evidenceOf(EvidenceKey.wellbeingDaysAgo), 3);
    });

    test('Grenzfälle: Befinden 3, 4 Tage alt, nicht der letzte Lauf', () {
      expect(code(inputs(trainings: [run(1, wellbeing: 3)])), isNull);
      expect(code(inputs(trainings: [run(4, wellbeing: 1)])), isNull);
      expect(
        code(inputs(trainings: [run(2, wellbeing: 1), run(1, wellbeing: 4)])),
        isNull,
      );
      expect(
        code(inputs(trainings: [run(2, wellbeing: 1), run(1)])),
        isNull,
        reason: 'der letzte Lauf hat keine Angabe',
      );
    });

    test('Nachträge haben kein Befinden und zählen nicht als letzter Lauf', () {
      final manual = HintTraining(day: ago(0), minutes: 30, isRun: false);
      expect(
        code(inputs(trainings: [run(2, wellbeing: 1), manual])),
        HintCode.lowWellbeing,
      );
    });
  });

  group('PAR-175 Auswahl und Sperre', () {
    final planned = unit(PlanUnitKind.intervals);
    // Auslöser von 179 und 183 zugleich.
    final both = [run(1, rpe: 7, wellbeing: 1)];

    test('höchstens ein Hinweis, Vorrang: 179 vor 183', () {
      expect(
        code(inputs(planned: planned, trainings: both)),
        HintCode.shortInterval,
      );
    });

    test('Vorrang 178 vor 180 vor 182 vor 183 (paarweise)', () {
      // 180 vs 182: Pause mit Zusage und Lauf-RPE-Folge kann nicht
      // gleichzeitig; prüfe 182 vs 183 und 178 vs 183.
      final easy = [
        EasyPlanFeedback(day: ago(2), rpe: 7),
        EasyPlanFeedback(day: ago(3), rpe: 7),
      ];
      expect(
        code(
          inputs(
            planned: unit(PlanUnitKind.easy),
            trainings: [run(1, wellbeing: 1)],
            easy: easy,
          ),
        ),
        HintCode.effortAbovePlan,
      );
      final t = [
        run(40, minutes: 10),
        run(15, minutes: 60),
        run(18, minutes: 60),
        run(21, minutes: 60),
        run(1, minutes: 300, wellbeing: 1),
      ];
      expect(
        code(inputs(trainings: t, allRecorded: true)),
        HintCode.steepIncrease,
      );
    });

    test('Vorrang 179 vor 178 und 180 vor 182', () {
      final t = [
        run(40, minutes: 10),
        run(15, minutes: 60),
        run(18, minutes: 60),
        run(21, minutes: 60),
        run(1, minutes: 300, rpe: 8),
      ];
      expect(
        code(inputs(planned: planned, trainings: t, allRecorded: true)),
        HintCode.shortInterval,
      );
      expect(
        code(
          inputs(
            planned: planned,
            trainings: [run(9)],
            allRecorded: true,
            easy: [
              EasyPlanFeedback(day: ago(2), rpe: 7),
              EasyPlanFeedback(day: ago(3), rpe: 7),
            ],
          ),
        ),
        HintCode.pause,
      );
    });

    test('3 Tage in Folge gezeigt: am 4. Tag gesperrt, nächster folgt', () {
      final shown = [
        for (final n in [1, 2, 3]) ShownHint(ago(n), HintCode.shortInterval),
      ];
      final s = selectHint(
        inputs(planned: planned, trainings: both, shown: shown),
      );
      expect(s.locked, [HintCode.shortInterval]);
      expect(s.hint!.code, HintCode.lowWellbeing);
    });

    test('nur 2 Tage in Folge oder Lücke: nicht gesperrt', () {
      expect(
        code(
          inputs(
            planned: planned,
            trainings: both,
            shown: [
              ShownHint(ago(1), HintCode.shortInterval),
              ShownHint(ago(2), HintCode.shortInterval),
            ],
          ),
        ),
        HintCode.shortInterval,
      );
      expect(
        code(
          inputs(
            planned: planned,
            trainings: both,
            shown: [
              ShownHint(ago(1), HintCode.shortInterval),
              ShownHint(ago(3), HintCode.shortInterval),
              ShownHint(ago(4), HintCode.shortInterval),
            ],
          ),
        ),
        HintCode.shortInterval,
      );
    });

    test(
      'Sperre gilt je Hinweis: anderer Code an den Vortagen sperrt nicht',
      () {
        expect(
          code(
            inputs(
              planned: planned,
              trainings: both,
              shown: [
                for (final n in [1, 2, 3])
                  ShownHint(ago(n), HintCode.lowWellbeing),
              ],
            ),
          ),
          HintCode.shortInterval,
        );
      },
    );

    test('gesperrt und nichts sonst: kein Hinweis, locked belegt es', () {
      final s = selectHint(
        inputs(
          trainings: [run(2, wellbeing: 1)],
          shown: [
            for (final n in [1, 2, 3]) ShownHint(ago(n), HintCode.lowWellbeing),
          ],
        ),
      );
      expect(s.hint, isNull);
      expect(s.locked, [HintCode.lowWellbeing]);
    });
  });

  group('Warnsignal: Vorrang, von der Sperre ausgenommen', () {
    test('unterdrückt alle anderen Hinweise', () {
      final s = selectHint(
        inputs(
          warning: ago(2),
          planned: unit(PlanUnitKind.intervals),
          trainings: [run(1, rpe: 8, wellbeing: 1)],
        ),
      );
      expect(s.hint!.code, HintCode.warning);
      expect(s.hint!.evidenceOf(EvidenceKey.warningReportedOn), ago(2));
      expect(s.hint!.action, isNull);
    });

    test('auch nach 3 Tagen und mit voller Hinweissperre noch da', () {
      final shown = [
        for (final n in [1, 2, 3]) ShownHint(ago(n), HintCode.warning),
      ];
      expect(code(inputs(warning: ago(5), shown: shown)), HintCode.warning);
    });
  });
}

/// Pausenfrage (PAR-202).
void pauseQuestionTests() {
  final today = DateTime.utc(2030, 3, 1);
  DateTime ago(int n) => today.subtract(Duration(days: n));

  HintTraining run(int daysAgo, {int minutes = 30}) =>
      HintTraining(day: ago(daysAgo), minutes: minutes, isRun: true);

  HintInputs inputs({
    List<HintTraining> trainings = const [],
    bool allRecorded = false,
    PauseAnswer? answer,
    DateTime? warning,
    PauseRestartMark? mark,
  }) => HintInputs(
    today: today,
    trainings: trainings,
    allRecorded: allRecorded,
    pauseAnswer: answer,
    pauseRestart: mark,
    warningReportedOn: warning,
  );

  PauseQuestion? ask(HintInputs i) => selectPauseQuestion(i);

  group('Pausenfrage (PAR-202)', () {
    test('ab 7 Tagen ohne Training, letzte volle Woche als Grundlage', () {
      final q = ask(
        inputs(trainings: [run(7), run(9, minutes: 20), run(12, minutes: 99)]),
      )!;
      expect(q.daysSinceTraining, 7);
      expect(q.lastTrainingDay, ago(7));
      // Letztes Training Fr 2030-02-22: angebrochene Woche (50 min) zählt
      // nicht, Basis ist die Woche davor (11.–17.2.: 99 min).
      expect(q.baseWeekMinutes, 99);
    });

    test('Grenze: 6 Tage nein, 7 Tage ja', () {
      expect(ask(inputs(trainings: [run(6)])), isNull);
      expect(ask(inputs(trainings: [run(7)])), isNotNull);
    });

    test('nicht bei Zusage alles erfasst, ohne Training, unter Warnsignal', () {
      expect(ask(inputs(trainings: [run(10)], allRecorded: true)), isNull);
      expect(ask(inputs()), isNull);
      expect(ask(inputs(trainings: [run(10)], warning: ago(1))), isNull);
    });

    test('nach einer Antwort seit dem letzten Training nicht erneut', () {
      final a = PauseAnswer(paused: false, on: ago(2));
      expect(ask(inputs(trainings: [run(10)], answer: a)), isNull);
      final old = PauseAnswer(paused: true, on: ago(20));
      expect(ask(inputs(trainings: [run(10)], answer: old)), isNotNull);
    });
  });

  group('Neustart bei Zusage alles erfasst (PAR-202)', () {
    PauseQuestion? due(HintInputs i) => selectPauseRestart(i);

    test('fällig ab 7 Tagen mit der Zusage, sonst nicht', () {
      final q = due(inputs(trainings: [run(7)], allRecorded: true))!;
      expect(q.lastTrainingDay, ago(7));
      expect(due(inputs(trainings: [run(6)], allRecorded: true)), isNull);
      expect(due(inputs(trainings: [run(10)])), isNull);
      expect(due(inputs(allRecorded: true)), isNull);
      expect(
        due(inputs(trainings: [run(10)], allRecorded: true, warning: ago(1))),
        isNull,
      );
    });

    test('ab 56 Tagen mit der Zusage fällig (vorläufige Vorgabe), ohne sie '
        'nicht; nach dem Merker einmal je Pause', () {
      expect(due(inputs(trainings: [run(55)], allRecorded: true)), isNotNull);
      expect(due(inputs(trainings: [run(56)], allRecorded: true)), isNotNull);
      expect(due(inputs(trainings: [run(60)])), isNull);
      expect(
        due(
          inputs(
            trainings: [run(60)],
            allRecorded: true,
            mark: PauseRestartMark(
              day: ago(60),
              restarted: true,
              provisional: true,
            ),
          ),
        ),
        isNull,
      );
    });

    test('Merker: vorläufig bleibt lesbar; der Einstieg bleibt wählbar, bis '
        'er gewählt ist', () {
      for (final restarted in [true, false]) {
        final m = PauseRestartMark(
          day: ago(60),
          restarted: restarted,
          provisional: true,
        );
        final back = PauseRestartMark.parse(m.format())!;
        expect(back.provisional, isTrue);
        expect(back.restarted, restarted);
      }
      expect(
        PauseRestartMark.parse('2026-01-01 restart')!.provisional,
        isFalse,
      );
      final prov = PauseRestartMark(
        day: ago(60),
        restarted: true,
        provisional: true,
      );
      expect(
        selectNewStart(
          inputs(trainings: [run(60)], allRecorded: true, mark: prov),
        ),
        isNotNull,
      );
      final hint = selectHint(
        inputs(trainings: [run(60)], allRecorded: true, mark: prov),
      );
      expect(hint.hint?.action, HintAction.newStart);
    });

    test('neuer Einstieg ab 56 Tagen: Zusage oder bestätigte Pause', () {
      PauseQuestion? start(HintInputs i) => selectNewStart(i);
      expect(start(inputs(trainings: [run(55)], allRecorded: true)), isNull);
      final q = start(inputs(trainings: [run(56)], allRecorded: true))!;
      expect(q.lastTrainingDay, ago(56));
      expect(start(inputs(trainings: [run(60)])), isNull);
      expect(
        start(
          inputs(
            trainings: [run(60)],
            answer: PauseAnswer(paused: true, on: ago(1)),
          ),
        ),
        isNotNull,
      );
      expect(
        start(inputs(trainings: [run(60)], allRecorded: true, warning: ago(1))),
        isNull,
      );
      expect(
        start(
          inputs(
            trainings: [run(60)],
            allRecorded: true,
            mark: PauseRestartMark(day: ago(60), restarted: true),
          ),
        ),
        isNull,
      );
    });

    test('einmal je Pause: der Merker zum letzten Training sperrt', () {
      final mark = PauseRestartMark(day: ago(10), restarted: false);
      expect(
        due(inputs(trainings: [run(10)], allRecorded: true, mark: mark)),
        isNull,
      );
      final old = PauseRestartMark(day: ago(30), restarted: true);
      expect(
        due(inputs(trainings: [run(10)], allRecorded: true, mark: old)),
        isNotNull,
      );
    });

    test('Merker als Text: Rundlauf und Fehlformen', () {
      final m = PauseRestartMark(
        day: DateTime.utc(2030, 2, 20),
        restarted: true,
      );
      expect(m.format(), '2030-02-20 restart');
      expect(PauseRestartMark.parse(m.format())!.restarted, isTrue);
      expect(PauseRestartMark.parse('2030-02-20 none')!.restarted, isFalse);
      expect(PauseRestartMark.parse('2030-02-20'), isNull);
      expect(PauseRestartMark.parse('x none'), isNull);
      expect(PauseRestartMark.parse(null), isNull);
    });
  });
}

/// Krafttraining zählt nur für die Belastung (DEC-0077): kein erfasstes
/// Training für Pausenende und Wiedereinstieg (PAR-202, PAR-180, PAR-181),
/// keine Bewegungszeit nach PAR-178. „Sonstiges“ zählt wie bisher.
void strengthTests() {
  final today = DateTime.utc(2030, 3, 1);
  DateTime ago(int n) => today.subtract(Duration(days: n));

  HintTraining run(int daysAgo, {int minutes = 30}) =>
      HintTraining(day: ago(daysAgo), minutes: minutes, isRun: true);
  HintTraining strength(int daysAgo, {int minutes = 50, int rpe = 7}) =>
      HintTraining(
        day: ago(daysAgo),
        minutes: minutes,
        rpe: rpe,
        isRun: false,
        isStrength: true,
      );
  HintTraining other(int daysAgo, {int minutes = 50}) =>
      HintTraining(day: ago(daysAgo), minutes: minutes, rpe: 7, isRun: false);

  HintInputs inputs(
    List<HintTraining> trainings, {
    bool allRecorded = false,
    PauseAnswer? answer,
    PauseRestartMark? mark,
  }) => HintInputs(
    today: today,
    trainings: trainings,
    allRecorded: allRecorded,
    pauseAnswer: answer,
    pauseRestart: mark,
  );

  group('Krafttraining und Pause (DEC-0077)', () {
    test('Lauf vor 10 Tagen, Kraft vor 2 Tagen: Pausenfrage mit 10 Tagen', () {
      final q = selectPauseQuestion(inputs([run(10), strength(2)]))!;
      expect(q.daysSinceTraining, 10);
      expect(q.lastTrainingDay, ago(10));
      final h = selectHint(inputs([run(10), strength(2)], allRecorded: true))
          .hint!;
      expect(h.code, HintCode.pause);
      expect(h.evidenceOf(EvidenceKey.daysSinceTraining), 10);
      expect(h.evidenceOf(EvidenceKey.strengthSinceTraining), true);
    });

    test('dasselbe mit „Sonstiges“: keine Pausenfrage, kein Hinweis', () {
      expect(selectPauseQuestion(inputs([run(10), other(2)])), isNull);
      expect(
        selectHint(inputs([run(10), other(2)], allRecorded: true)).hint,
        isNull,
      );
    });

    test('nur Krafttraining: kein erfasstes Training, keine Pausenfrage', () {
      expect(selectPauseQuestion(inputs([strength(20)])), isNull);
      expect(
        selectPauseRestart(inputs([strength(20)], allRecorded: true)),
        isNull,
      );
    });

    test('Neustart: Minuten der Bezugswoche ohne Krafttraining', () {
      // Letzter Lauf Fr 2030-02-22; Bezugswoche 11.–17.2. mit 99 min Lauf
      // und 300 min Kraft. Kraft in der Pause beendet sie nicht.
      final q = selectPauseRestart(
        inputs([
          run(7),
          run(15, minutes: 99),
          strength(14, minutes: 300),
          strength(1),
        ], allRecorded: true),
      )!;
      expect(q.lastTrainingDay, ago(7));
      expect(q.baseWeekMinutes, 99);
      // Gegenprobe: „Sonstiges“ in der Bezugswoche zählt mit.
      final o = selectPauseRestart(
        inputs([
          run(7),
          run(15, minutes: 99),
          other(14, minutes: 300),
        ], allRecorded: true),
      )!;
      expect(o.baseWeekMinutes, 399);
    });

    test('Grenze ab 7 Tagen: Lauf vor 7 Tagen plus Kraft gestern fragt, '
        'vor 6 Tagen nicht', () {
      expect(selectPauseQuestion(inputs([run(7), strength(1)])), isNotNull);
      expect(selectPauseQuestion(inputs([run(6), strength(1)])), isNull);
      expect(
        selectPauseRestart(inputs([run(7), strength(1)], allRecorded: true)),
        isNotNull,
      );
      expect(
        selectPauseRestart(inputs([run(6), strength(1)], allRecorded: true)),
        isNull,
      );
    });

    test('Grenze ab 8 Wochen: 56 Tage plus Kraft gestern neuer Start '
        '(PAR-181), 55 Tage Neustart (PAR-180)', () {
      expect(
        selectNewStart(inputs([run(56), strength(1)], allRecorded: true)),
        isNotNull,
      );
      expect(
        selectHint(inputs([run(56), strength(1)], allRecorded: true))
            .hint!
            .code,
        HintCode.longPause,
      );
      expect(
        selectNewStart(inputs([run(55), strength(1)], allRecorded: true)),
        isNull,
      );
      final h = selectHint(inputs([run(55), strength(1)], allRecorded: true))
          .hint!;
      expect(h.code, HintCode.pause);
      expect(
        selectPauseRestart(inputs([run(55), strength(1)], allRecorded: true))!
            .daysSinceTraining,
        55,
      );
    });

    test('Beleg strengthSinceTraining nur bei Kraft nach dem letzten Lauf', () {
      Object? ev(List<HintTraining> t) =>
          selectHint(inputs(t, allRecorded: true)).hint!
              .evidenceOf(EvidenceKey.strengthSinceTraining);
      expect(ev([run(10)]), false);
      // Kraft vor oder am Tag des letzten Laufs liegt nicht dazwischen.
      expect(ev([run(10), strength(12)]), false);
      expect(ev([run(10), strength(10)]), false);
      expect(ev([run(10), strength(9)]), true);
      expect(ev([run(10), strength(0)]), true);
      // Kraft „morgen“ (nach heute) zählt nicht.
      expect(ev([run(10), strength(-1)]), false);
      expect(ev([run(60), strength(3)]), true);
    });

    test('Krafttraining ist nie ein Lauf', () {
      expect(
        () => HintTraining(
          day: today,
          minutes: 30,
          isRun: true,
          isStrength: true,
        ),
        throwsArgumentError,
      );
    });
  });

  group('PAR-178 ohne Krafttraining (DEC-0077)', () {
    // Erster Lauf vor 40 Tagen; 21 Tage davor: 3 Läufe à 60 min = 60 min je
    // Woche; letzte 7 Tage: 30 min Lauf plus 60 min Zusatz.
    List<HintTraining> base(HintTraining extra) => [
      run(40, minutes: 10),
      run(15, minutes: 60),
      run(18, minutes: 60),
      run(21, minutes: 60),
      run(2),
      extra,
    ];

    test('mit „Sonstiges“ ausgelöst, mit Kraft nicht', () {
      final h = selectHint(
        inputs(base(other(3, minutes: 60)), allRecorded: true),
      ).hint;
      expect(h?.code, HintCode.steepIncrease);
      expect(h!.evidenceOf(EvidenceKey.activeMinutes7d), 90);
      expect(
        selectHint(inputs(base(strength(3, minutes: 60)), allRecorded: true))
            .hint,
        isNull,
      );
    });

    test('Kraft in den 21 Tagen davor hebt den Wochenschnitt nicht', () {
      // Ohne Kraft: Schnitt 60, 90 in 7 Tagen löst aus; 300 min Kraft vor
      // 10 Tagen würden den Schnitt sonst auf 160 heben.
      final h = selectHint(
        inputs([
          ...base(run(3, minutes: 60)),
          strength(10, minutes: 300),
        ], allRecorded: true),
      ).hint!;
      expect(h.code, HintCode.steepIncrease);
      expect(h.evidenceOf(EvidenceKey.weeklyAverageMinutes21d), 60.0);
    });
  });
}

/// Beintraining (PAR-239 bis PAR-241, PAR-175, PAR-058, FR-0224).
void legTrainingTests() {
  // Donnerstag; das Beintraining liegt am Mittwoch.
  final thu = DateTime.utc(2030, 3, 7);
  final wed = DateTime.utc(2030, 3, 6);
  final fri = DateTime.utc(2030, 3, 8);

  PlanUnit unit(
    PlanUnitKind kind,
    DateTime day, {
    PlanUnitFixed fixed = PlanUnitFixed.none,
  }) => PlanUnit(
    id: 1,
    day: day,
    kind: kind,
    phase: PlanPhase.build,
    weekIndex: 0,
    minutes: 40,
    fixed: fixed,
    segments: const [],
  );

  ManualTraining legs(DateTime d, LegTrainingLevel level, {int rpe = 6}) =>
      ManualTraining(
        day: d,
        kind: ManualTrainingKind.strengthLegs,
        duration: const Duration(minutes: 45),
        rpe: rpe,
        legLevel: level,
      );

  HintInputs inputs({
    required DateTime today,
    PlanUnit? planned,
    List<ManualTraining> legTrainings = const [],
    List<HintTraining> trainings = const [],
    PlanAdaptationMode mode = PlanAdaptationMode.fixed,
    List<ShownHint> shown = const [],
    List<EasyPlanFeedback> easy = const [],
    DateTime? warning,
    bool allRecorded = false,
    LegFeeling? feeling,
  }) => HintInputs(
    today: today,
    plannedToday: planned,
    legFeeling: feeling,
    trainings: [
      ...trainings,
      for (final m in legTrainings)
        HintTraining(
          day: m.day,
          minutes: m.duration.inMinutes,
          rpe: m.rpe,
          isRun: false,
          isStrength: true,
        ),
    ],
    legRest: legRestDays(legTrainings),
    adaptation: mode,
    shown: shown,
    easyPlanned: easy,
    warningReportedOn: warning,
    allRecorded: allRecorded,
  );

  group('PAR-240 lockerer Lauf nach hartem Beintraining', () {
    for (final mode in PlanAdaptationMode.values) {
      test('hart am Mittwoch, Donnerstag locker: Hinweis ohne Knopf '
          '(${mode.name})', () {
        final h = selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.easy, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            mode: mode,
          ),
        ).hint!;
        expect(h.code, HintCode.legTrainingEasyRun);
        expect(h.action, isNull);
        expect(h.evidenceOf(EvidenceKey.legTrainingDay), wed);
        expect(h.evidenceOf(EvidenceKey.legTrainingLevel), 'hard');
        expect(h.evidenceOf(EvidenceKey.legTrainingDaysAgo), 1);
      });
    }

    test('Freitag (zweiter Folgetag) locker: kein Hinweis', () {
      expect(
        selectHint(
          inputs(
            today: fri,
            planned: unit(PlanUnitKind.easy, fri),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
          ),
        ).hint,
        isNull,
      );
    });

    test('mittel am Mittwoch, Donnerstag locker: kein Hinweis', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.easy, thu),
            legTrainings: [legs(wed, LegTrainingLevel.moderate)],
          ),
        ).hint,
        isNull,
      );
    });

    test('ohne Einheit oder mit Ruhetag: kein Hinweis', () {
      for (final planned in [null, unit(PlanUnitKind.rest, thu)]) {
        expect(
          selectHint(
            inputs(
              today: thu,
              planned: planned,
              legTrainings: [legs(wed, LegTrainingLevel.hard)],
            ),
          ).hint,
          isNull,
        );
      }
    });

    test('adaptiv, harte Einheit schon nach PAR-241 gelockert: dieser '
        'Hinweis', () {
      // Die gespeicherte Einheit ist der lockere Lauf der Lockerung.
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.easy, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            mode: PlanAdaptationMode.adaptive,
          ),
        ).hint?.code,
        HintCode.legTrainingEasyRun,
      );
    });
  });

  group('PAR-241 Abstandstag', () {
    test('fix, harte Einheit Donnerstag nach hart: nur PAR-241 mit „Locker '
        'laufen“', () {
      for (final kind in [
        PlanUnitKind.intervals,
        PlanUnitKind.tempo,
        PlanUnitKind.progressive,
      ]) {
        final s = selectHint(
          inputs(
            today: thu,
            planned: unit(kind, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
          ),
        );
        expect(s.hint!.code, HintCode.legTraining, reason: kind.name);
        expect(s.hint!.action, HintAction.easyRun);
        expect(s.hint!.evidenceOf(EvidenceKey.plannedKind), kind.name);
        expect(s.hint!.evidenceOf(EvidenceKey.legTrainingDay), wed);
        expect(s.hint!.evidenceOf(EvidenceKey.legTrainingLevel), 'hard');
        expect(s.locked, isEmpty);
      }
    });

    test('fix, Freitag nach hart mit harter Einheit: vorgestern', () {
      final h = selectHint(
        inputs(
          today: fri,
          planned: unit(PlanUnitKind.intervals, fri),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
        ),
      ).hint!;
      expect(h.code, HintCode.legTraining);
      expect(h.evidenceOf(EvidenceKey.legTrainingDaysAgo), 2);
    });

    test('fix, mittel: Donnerstag Hinweis, Freitag keiner', () {
      final l = [legs(wed, LegTrainingLevel.moderate)];
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.tempo, thu),
            legTrainings: l,
          ),
        ).hint?.code,
        HintCode.legTraining,
      );
      expect(
        selectHint(
          inputs(
            today: fri,
            planned: unit(PlanUnitKind.tempo, fri),
            legTrainings: l,
          ),
        ).hint,
        isNull,
      );
    });

    test('fix, leicht: kein Hinweis', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            legTrainings: [legs(wed, LegTrainingLevel.light, rpe: 9)],
          ),
        ).hint,
        isNull,
      );
    });

    test('adaptiv mit harter Einheit: kein Hinweis (der Plan lockert)', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            mode: PlanAdaptationMode.adaptive,
          ),
        ).hint,
        isNull,
      );
    });

    test('vom Nutzer festgelegte harte Einheit: kein Hinweis', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(
              PlanUnitKind.intervals,
              thu,
              fixed: PlanUnitFixed.kind,
            ),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
          ),
        ).hint,
        isNull,
      );
    });

    for (final mode in PlanAdaptationMode.values) {
      test('langer Lauf Donnerstag nach hart: nur PAR-241 ohne Knopf '
          '(${mode.name})', () {
        final s = selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.long, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            mode: mode,
          ),
        );
        expect(s.hint!.code, HintCode.legTraining);
        expect(s.hint!.action, isNull);
        expect(s.hint!.evidenceOf(EvidenceKey.plannedKind), 'long');
      });
    }
  });

  group('Vorrang (PAR-175)', () {
    test('Reihenfolge: Warnsignal, PAR-179, PAR-241, PAR-244, PAR-240, '
        'PAR-178, PAR-180, PAR-181, PAR-182, PAR-183', () {
      expect(hintPriority, [
        HintCode.warning,
        HintCode.shortInterval,
        HintCode.legTraining,
        HintCode.legFeeling,
        HintCode.legTrainingEasyRun,
        HintCode.steepIncrease,
        HintCode.pause,
        HintCode.longPause,
        HintCode.effortAbovePlan,
        HintCode.lowWellbeing,
      ]);
      expect(hintPriority.toSet(), HintCode.values.toSet());
    });

    test('Warnsignal: nur der feste Text', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            warning: wed,
          ),
        ).hint?.code,
        HintCode.warning,
      );
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.easy, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            warning: wed,
          ),
        ).hint?.code,
        HintCode.warning,
      );
    });

    test('PAR-179 und PAR-241 zusammen: PAR-179', () {
      final s = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.intervals, thu),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
          trainings: [HintTraining(day: wed, minutes: 40, rpe: 8, isRun: true)],
        ),
      );
      expect(s.hint?.code, HintCode.shortInterval);
    });

    test('PAR-241 gesperrt (3 Tage in Folge): dann kein PAR-240 beim langen '
        'Lauf', () {
      final s = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.long, thu),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
          shown: [
            for (final n in [1, 2, 3])
              ShownHint(thu.subtract(Duration(days: n)), HintCode.legTraining),
          ],
        ),
      );
      expect(s.hint, isNull);
      expect(s.locked, [HintCode.legTraining]);
    });

    test('PAR-240 vor PAR-182 (Anstrengung über Plan)', () {
      final s = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.easy, thu),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
          easy: [
            for (final n in [2, 3, 4])
              EasyPlanFeedback(day: thu.subtract(Duration(days: n)), rpe: 7),
          ],
        ),
      );
      expect(s.hint?.code, HintCode.legTrainingEasyRun);
      final locked = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.easy, thu),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
          easy: [
            for (final n in [2, 3, 4])
              EasyPlanFeedback(day: thu.subtract(Duration(days: n)), rpe: 7),
          ],
          shown: [
            for (final n in [1, 2, 3])
              ShownHint(
                thu.subtract(Duration(days: n)),
                HintCode.legTrainingEasyRun,
              ),
          ],
        ),
      );
      expect(locked.hint?.code, HintCode.effortAbovePlan);
      expect(locked.locked, [HintCode.legTrainingEasyRun]);
    });

    test('PAR-240 vor PAR-180 (Pause; Krafttraining beendet sie nicht)', () {
      final s = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.easy, thu),
          legTrainings: [legs(wed, LegTrainingLevel.hard)],
          trainings: [
            HintTraining(
              day: thu.subtract(const Duration(days: 10)),
              minutes: 30,
              isRun: true,
            ),
          ],
          allRecorded: true,
        ),
      );
      expect(s.hint?.code, HintCode.legTrainingEasyRun);
    });
  });

  group('PAR-244 Morgenfrage „Beine“', () {
    const hardKinds = [
      PlanUnitKind.intervals,
      PlanUnitKind.tempo,
      PlanUnitKind.progressive,
    ];

    void onlyLevel(Hint h, int level) {
      expect(h.evidence.map((e) => e.key), [EvidenceKey.legFeelingLevel]);
      expect(h.evidenceOf(EvidenceKey.legFeelingLevel), level);
    }

    test('Stufe 4, harte Einheit, beide Modi: Hinweis mit „Locker '
        'laufen“, Beleg nur die Stufe', () {
      for (final mode in PlanAdaptationMode.values) {
        for (final kind in hardKinds) {
          final s = selectHint(
            inputs(
              today: thu,
              planned: unit(kind, thu),
              mode: mode,
              feeling: LegFeeling.worse,
            ),
          );
          expect(s.hint!.code, HintCode.legFeeling, reason: mode.name);
          expect(s.hint!.action, HintAction.easyRun);
          onlyLevel(s.hint!, 4);
        }
      }
    });

    test('Stufe 4 und 5, langer Lauf, beide Modi: Hinweis ohne Knopf', () {
      for (final mode in PlanAdaptationMode.values) {
        for (final f in [LegFeeling.worse, LegFeeling.muchWorse]) {
          final h = selectHint(
            inputs(
              today: thu,
              planned: unit(PlanUnitKind.long, thu),
              mode: mode,
              feeling: f,
            ),
          ).hint!;
          expect(h.code, HintCode.legFeeling, reason: '${mode.name} $f');
          expect(h.action, isNull);
          onlyLevel(h, f.level);
        }
      }
    });

    test('Stufe 5, harte Einheit: „fix“ Hinweis mit „Locker laufen“; '
        '„adaptiv“ keiner (die Einheit ist schon locker)', () {
      for (final kind in hardKinds) {
        final fixed = selectHint(
          inputs(
            today: thu,
            planned: unit(kind, thu),
            feeling: LegFeeling.muchWorse,
          ),
        ).hint!;
        expect(fixed.code, HintCode.legFeeling);
        expect(fixed.action, HintAction.easyRun);
        onlyLevel(fixed, 5);
        expect(
          selectHint(
            inputs(
              today: thu,
              planned: unit(kind, thu),
              mode: PlanAdaptationMode.adaptive,
              feeling: LegFeeling.muchWorse,
            ),
          ).hint,
          isNull,
        );
      }
    });

    test('Stufe 1 bis 3 oder keine Angabe: kein Hinweis', () {
      for (final mode in PlanAdaptationMode.values) {
        for (final f in <LegFeeling?>[
          null,
          LegFeeling.muchBetter,
          LegFeeling.better,
          LegFeeling.usual,
        ]) {
          for (final kind in [...hardKinds, PlanUnitKind.long]) {
            expect(
              selectHint(
                inputs(
                  today: thu,
                  planned: unit(kind, thu),
                  mode: mode,
                  feeling: f,
                ),
              ).hint,
              isNull,
              reason: '${mode.name} ${f?.level} ${kind.name}',
            );
          }
        }
      }
    });

    test('kein Hinweis bei lockerem Lauf, Ruhetag, gelaufener oder vom '
        'Nutzer festgelegter Einheit', () {
      for (final planned in [
        unit(PlanUnitKind.easy, thu),
        unit(PlanUnitKind.rest, thu),
        unit(PlanUnitKind.intervals, thu, fixed: PlanUnitFixed.kind),
        unit(PlanUnitKind.intervals, thu).copyWith(runId: 7),
      ]) {
        expect(
          selectHint(
            inputs(today: thu, planned: planned, feeling: LegFeeling.worse),
          ).hint,
          isNull,
          reason: '$planned',
        );
      }
    });

    test('Sperre: nach 3 Tagen in Folge nicht mehr', () {
      final s = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.intervals, thu),
          feeling: LegFeeling.worse,
          shown: [
            for (final n in [1, 2, 3])
              ShownHint(thu.subtract(Duration(days: n)), HintCode.legFeeling),
          ],
        ),
      );
      expect(s.hint, isNull);
      expect(s.locked, [HintCode.legFeeling]);
    });

    test('Warnsignal: nur der feste Text', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            feeling: LegFeeling.muchWorse,
            warning: wed,
          ),
        ).hint?.code,
        HintCode.warning,
      );
    });

    test('PAR-179 und PAR-244 zusammen: PAR-179', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            feeling: LegFeeling.worse,
            trainings: [
              HintTraining(day: wed, minutes: 40, rpe: 8, isRun: true),
            ],
          ),
        ).hint?.code,
        HintCode.shortInterval,
      );
    });

    test('PAR-241 und PAR-244 zusammen: PAR-241', () {
      expect(
        selectHint(
          inputs(
            today: thu,
            planned: unit(PlanUnitKind.intervals, thu),
            legTrainings: [legs(wed, LegTrainingLevel.hard)],
            feeling: LegFeeling.muchWorse,
          ),
        ).hint?.code,
        HintCode.legTraining,
      );
    });

    test('PAR-244 vor PAR-182 (Anstrengung über Plan) und PAR-180 (Pause)', () {
      final effort = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.tempo, thu),
          feeling: LegFeeling.worse,
          easy: [
            for (final n in [2, 3, 4])
              EasyPlanFeedback(day: thu.subtract(Duration(days: n)), rpe: 7),
          ],
        ),
      );
      expect(effort.hint?.code, HintCode.legFeeling);
      final pause = selectHint(
        inputs(
          today: thu,
          planned: unit(PlanUnitKind.tempo, thu),
          feeling: LegFeeling.worse,
          trainings: [
            HintTraining(
              day: thu.subtract(const Duration(days: 10)),
              minutes: 30,
              isRun: true,
            ),
          ],
          allRecorded: true,
        ),
      );
      expect(pause.hint?.code, HintCode.legFeeling);
    });
  });

  group('PAR-058 und PAR-179 für Krafttraining', () {
    HintSelection withTraining(HintTraining t, {List<ManualTraining>? legs}) =>
        selectHint(
          HintInputs(
            today: thu,
            plannedToday: unit(PlanUnitKind.intervals, thu),
            trainings: [t],
            legRest: legRestDays(legs ?? const []),
          ),
        );

    test('Kraft gestern RPE 9, Stufe leicht: kein PAR-179, kein '
        'Abstandstag', () {
      final m = legs(wed, LegTrainingLevel.light, rpe: 9);
      final s = withTraining(
        HintTraining(
          day: wed,
          minutes: 45,
          rpe: 9,
          isRun: false,
          isStrength: true,
        ),
        legs: [m],
      );
      expect(s.hint, isNull);
      expect(legRestDays([m]), isEmpty);
    });

    test('Kraft Oberkörper heute RPE 10: kein PAR-179', () {
      expect(
        withTraining(
          HintTraining(
            day: thu,
            minutes: 45,
            rpe: 10,
            isRun: false,
            isStrength: true,
          ),
        ).hint,
        isNull,
      );
    });

    test('Sonstiges gestern RPE 7: PAR-179; RPE 6 nicht', () {
      expect(
        withTraining(HintTraining(day: wed, minutes: 45, rpe: 7, isRun: false))
            .hint
            ?.code,
        HintCode.shortInterval,
      );
      expect(
        withTraining(HintTraining(day: wed, minutes: 45, rpe: 6, isRun: false))
            .hint,
        isNull,
      );
    });
  });
}
