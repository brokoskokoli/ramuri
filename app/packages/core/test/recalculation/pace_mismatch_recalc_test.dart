import 'package:core/core.dart';
import 'package:test/test.dart';

import 'recalc_support.dart';

// PAR-247 in der Neuberechnung (NFR-0001): alte Daten, neue Version; je Lauf
// gilt der VO₂max-Langzeitwert, der vor seinem Start galt. Synthetische Läufe.

/// HFRuhe 60, HFmax 190 (profile190): Plateau 6 min bei 0,3 der Reserve
/// (99 bpm), danach 0,75 (157,5 → 158 bpm). 0,3 liegt über der Ersatzregel
/// (0,25), aber weit unter r_erw − 0,15 bei einem Langzeitwert um 55.
int plateauBpm(int s) => s < 360 ? 99 : 158;

Future<ComputedValue> vo2maxRun(RecalcWorld w, int id) async =>
    (await w.session.values.read(ValueOwner.run(id)))
        .firstWhere((p) => p.current.key == vo2maxRunValueKey)
        .current;

Future<ComputedValue> valueOf(RecalcWorld w, int id, String key) async =>
    (await w.session.values.read(ValueOwner.run(id)))
        .firstWhere((p) => p.current.key == key)
        .current;

/// Die Spanne nach PAR-247 (Plateau ab Laufbeginn) fehlt in den Stücken der
/// VO₂max (PAR-252): Das erste gespeicherte Stück beginnt nicht am Ende der
/// Einschwingzeit (180 s), sondern erst nach der Spanne.
bool hasMismatchReason(ComputedValue v) {
  final starts = [
    for (final s in v.sections)
      if (!isSegmentReferenceRow(s)) s.start,
  ];
  if (starts.isEmpty) return false;
  final first = starts.reduce((a, b) => a.isBefore(b) ? a : b);
  return first.isAfter(v.dataFrom!.add(const Duration(seconds: 185)));
}

void main() {
  test('alte Daten, neue Version: je Lauf der Langzeitwert vor seinem Start, '
      'nie aus dem Lauf selbst', () async {
    final w = await RecalcWorld.create();
    // Reihenfolge der IDs absichtlich nicht nach Startzeit: der späte
    // Plateau-Lauf zuerst, der früheste zuletzt.
    final late = await w.seedRun(
      DateTime.utc(2030, 2, 20, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    final normal = [
      for (final d in [
        DateTime.utc(2030, 1, 20, 8),
        DateTime.utc(2030, 1, 25, 8),
        DateTime.utc(2030, 2, 1, 8),
        DateTime.utc(2030, 2, 8, 8),
      ])
        await w.seedRun(d),
    ];
    final early = await w.seedRun(
      DateTime.utc(2030, 1, 10, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    // Alte Daten: mit Parameterversion 4 gerechnet.
    final old = w.calc(
      fitness: const FitnessParameters(parameterVersion: 4),
      pre: const PreprocessingParameters(parameterVersion: 4),
    );
    for (final id in [late, ...normal, early]) {
      await old.calculateAfterRun(id);
    }
    final offer = await w.recalc().checkVersions();
    expect(offer!.causes, contains(RecalculationCause.algorithmVersion));
    await w.recalc().confirm(offer);
    expect(await w.recalc().checkVersions(), isNull);

    final lateValue = await vo2maxRun(w, late);
    final earlyValue = await vo2maxRun(w, early);
    expect(lateValue.parameterVersion, currentParameterVersion);
    // Vor dem frühen Lauf gibt es keinen Langzeitwert: Ersatzregel, 0,3 der
    // Reserve passt. Mit dem eigenen Wert (oder dem späterer Läufe) wäre der
    // Anfang abgelehnt.
    expect(hasMismatchReason(earlyValue), isFalse);
    // Vor dem späten Lauf gilt der Langzeitwert der normalen Läufe.
    expect(hasMismatchReason(lateValue), isTrue);
    for (final id in normal) {
      expect(hasMismatchReason(await vo2maxRun(w, id)), isFalse);
    }
    // TRIMP der Neuberechnung ohne die Spanne: kleiner als derselbe Lauf
    // ohne Spanne (früher Lauf, Ersatzregel; gleiche Rohdaten).
    final lateTrimp = (await valueOf(w, late, trimpRunValueKey)).value!;
    final earlyTrimp = (await valueOf(w, early, trimpRunValueKey)).value!;
    expect(lateTrimp, lessThan(earlyTrimp));
  });

  test(
    'Stücke nach der Spanne rechnen mit dem bereinigten Puls (PAR-248)',
    () async {
      final w = await RecalcWorld.create();
      for (final d in [
        DateTime.utc(2030, 1, 20, 8),
        DateTime.utc(2030, 1, 25, 8),
        DateTime.utc(2030, 2, 1, 8),
      ]) {
        await w.calc().calculateAfterRun(await w.seedRun(d));
      }
      // Plateau wie oben, danach ein unruhiger echter Puls um 152 bpm
      // (abwechselnd 130 und 175). Das 30-s-Fenster der Vorverarbeitung enthält
      // nach Spannenende noch Plateauwerte, sein Median bleibt bei 130: PAR-009
      // verwirft dort jeden Wert 175 (45 bpm Abstand, 45 bpm/s). Ohne die
      // Spannenwerte liegt der Median bei rund 152 und alle Werte gelten.
      final id = await w.seedRun(
        DateTime.utc(2030, 2, 20, 8),
        speed: 2.8,
        bpmOf: (s) => s < 360 ? 99 : (s.isEven ? 130 : 175),
      );
      await w.calc().calculateAfterRun(id);
      final v = await vo2maxRun(w, id);
      expect(hasMismatchReason(v), isTrue);
      final first = ([
        for (final s in v.sections)
          if (!isSegmentReferenceRow(s)) s,
      ]..sort((a, b) => a.start.compareTo(b.start))).first;
      // Erstes Stück direkt nach der Spanne: mit der Fitnesssicht verwertbar,
      // ohne sie hätte es eine Pulslücke (PAR-010).
      expect(
        first.start.difference(v.dataFrom!),
        lessThan(const Duration(seconds: 400)),
      );
      expect(first.reasons, isEmpty);
      expect(first.status, SectionStatus.eligible);
    },
  );

  test('spätere Läufe zählen nicht für den Langzeitwert davor', () async {
    final w = await RecalcWorld.create();
    for (final d in [
      DateTime.utc(2030, 2, 1, 8),
      DateTime.utc(2030, 2, 8, 8),
      DateTime.utc(2030, 2, 15, 8),
    ]) {
      await w.calc().calculateAfterRun(await w.seedRun(d));
    }
    // Nachgetragen: Plateau-Lauf vor allen anderen.
    final id = await w.seedRun(
      DateTime.utc(2030, 1, 25, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    await w.calc().calculateAfterRun(id);
    expect(hasMismatchReason(await vo2maxRun(w, id)), isFalse);
  });

  test('Berechnung nach dem Lauf: Langzeitwert der früheren Läufe; TRIMP '
      'ohne die Spanne', () async {
    final w = await RecalcWorld.create();
    for (final d in [
      DateTime.utc(2030, 1, 20, 8),
      DateTime.utc(2030, 1, 25, 8),
      DateTime.utc(2030, 2, 1, 8),
    ]) {
      await w.calc().calculateAfterRun(await w.seedRun(d));
    }
    final id = await w.seedRun(
      DateTime.utc(2030, 2, 20, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    await w.calc().calculateAfterRun(id);
    expect(hasMismatchReason(await vo2maxRun(w, id)), isTrue);
    // Derselbe Lauf ohne frühere Läufe (Ersatzregel, keine Spanne).
    final lone = await RecalcWorld.create();
    final loneId = await lone.seedRun(
      DateTime.utc(2030, 2, 20, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    await lone.calc().calculateAfterRun(loneId);
    final with_ = await valueOf(w, id, trimpRunValueKey);
    final without = await valueOf(lone, loneId, trimpRunValueKey);
    expect(with_.value, isNotNull);
    expect(with_.value!, lessThan(without.value!));
    // Zonen bleiben (Vorverarbeitung unverändert).
    for (final key in [
      zoneBelowValueKey,
      for (var z = 1; z <= zoneValueCount; z++) zoneTimeValueKey(z),
    ]) {
      expect(
        (await valueOf(w, id, key)).value,
        (await valueOf(lone, loneId, key)).value,
        reason: key,
      );
    }
  });

  test('erster Lauf ohne frühere Läufe: Ersatzregel', () async {
    final w = await RecalcWorld.create();
    final id = await w.seedRun(
      DateTime.utc(2030, 2, 20, 8),
      speed: 2.8,
      bpmOf: plateauBpm,
    );
    await w.calc().calculateAfterRun(id);
    expect(hasMismatchReason(await vo2maxRun(w, id)), isFalse);
  });

  group(
    'Aerobe Effizienz der Tage (PAR-044): andere Läufe mit ihrer Spanne',
    () {
      // Plateau 200 s bei 0,3 der Reserve, danach 0,7 (151 bpm, im Bereich der
      // Effizienz). Ohne Spanne verwirft PAR-009 den Anstieg, und ein Abschnitt
      // nach dem Sprung fehlt; das verschiebt hier den Median des Fensters.
      int shortPlateauBpm(int s) => s < 200 ? 99 : 151;

      // Gespeicherte Effizienz aller Tage gegen eine volle Neuberechnung
      // (buildSnapshot): Jeder Weg, der einen anderen Lauf für die Tageswerte
      // neu analysiert, muss dessen Langzeitwert davor und damit seine Spanne
      // nach PAR-247 sehen.
      Future<void> expectEfficiencyAsSnapshot(RecalcWorld w) async {
        final stored = await w.session.values.readDayValues({
          aerobicEfficiencyValueKey,
        });
        final snapshot = await w.calc().buildSnapshot();
        for (final MapEntry(key: day, value: values) in stored.entries) {
          final mine = values[aerobicEfficiencyValueKey];
          if (mine == null) continue;
          final fresh = snapshot.dayValues[ValueOwner.day(day)]!.firstWhere(
            (v) => v.key == aerobicEfficiencyValueKey,
          );
          expect(mine.value, fresh.value, reason: day);
        }
        expect(
          stored['2030-02-20']?[aerobicEfficiencyValueKey]?.value,
          isNotNull,
          reason: 'Tag des Plateau-Laufs',
        );
      }

      /// Bezugsfenster: drei Läufe im Januar (auch für den Langzeitwert vor dem
      /// Plateau-Lauf); im Fenster des 20.02. ein schnellerer Lauf von 20 min
      /// und der Plateau-Lauf. Gibt die ID des Plateau-Laufs zurück.
      Future<int> seed(RecalcWorld w) async {
        for (final d in [
          DateTime.utc(2030, 1, 5, 8),
          DateTime.utc(2030, 1, 12, 8),
          DateTime.utc(2030, 1, 15, 8),
        ]) {
          await w.calc().calculateAfterRun(await w.seedRun(d));
        }
        await w.calc().calculateAfterRun(
          await w.seedRun(
            DateTime.utc(2030, 2, 1, 8),
            speed: 3.15,
            minutes: 20,
          ),
        );
        final plateau = await w.seedRun(
          DateTime.utc(2030, 2, 20, 8),
          speed: 2.8,
          bpmOf: shortPlateauBpm,
        );
        await w.calc().calculateAfterRun(plateau);
        expect(hasMismatchReason(await vo2maxRun(w, plateau)), isTrue);
        return plateau;
      }

      /// Kurzer Lauf ohne eigene Abschnitte: löst nur die Rechnung aus.
      Future<int> shortRun(RecalcWorld w, DateTime start) =>
          w.seedRun(start, speed: 3.15, minutes: 4);

      test('nach dem Lauf: Plateau-Lauf am selben Tag', () async {
        final w = await RecalcWorld.create();
        await seed(w);
        await w.calc().calculateAfterRun(
          await shortRun(w, DateTime.utc(2030, 2, 20, 10)),
        );
        await expectEfficiencyAsSnapshot(w);
      });

      test('nach dem Lauf: Plateau-Lauf an einem späteren Tag', () async {
        final w = await RecalcWorld.create();
        await seed(w);
        // Nachgetragen vor dem Plateau-Lauf: dessen Tag wird mitgerechnet.
        final now = w.clock.now();
        final earlier = await shortRun(w, DateTime.utc(2030, 2, 10, 8));
        w.clock.set(now);
        await w.calc().calculateAfterRun(earlier);
        await expectEfficiencyAsSnapshot(w);
      });

      test('nach dem Löschen: Plateau-Lauf in den übrigen Tagen', () async {
        final w = await RecalcWorld.create();
        await seed(w);
        // Ein Lauf des Bezugsfensters: der Tageswert des Plateau-Tags enthält
        // ihn und entsteht nach dem Löschen neu.
        final gone = (await w.session.runs.list()).firstWhere(
          (r) => r.startedAt == DateTime.utc(2030, 1, 15, 8),
        );
        await w.session.deleteRun(gone.id);
        await w.calc().refreshAfterDelete();
        await expectEfficiencyAsSnapshot(w);
      });
    },
  );
}
