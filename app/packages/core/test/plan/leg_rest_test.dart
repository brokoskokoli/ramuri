import 'package:core/core.dart';
import 'package:test/test.dart';

/// Abstandstage nach Beintraining (PAR-239, FR-0224): eine Rechnung in `core`.
void main() {
  // Mittwoch, 2030-03-06.
  final wed = DateTime.utc(2030, 3, 6);
  DateTime day(int n) => DateTime.utc(wed.year, wed.month, wed.day + n);

  ManualTraining legs(DateTime d, LegTrainingLevel level, {int rpe = 6}) =>
      ManualTraining(
        day: d,
        kind: ManualTrainingKind.strengthLegs,
        duration: const Duration(minutes: 45),
        rpe: rpe,
        legLevel: level,
      );

  group('Stufen (PAR-239)', () {
    test('mittel am Mittwoch: nur Donnerstag', () {
      final r = legRestDays([legs(wed, LegTrainingLevel.moderate)]);
      expect(r.keys, [day(1)]);
      expect(r[day(1)]!.cause.trainingDay, wed);
      expect(r[day(1)]!.cause.level, LegTrainingLevel.moderate);
      expect(r[day(1)]!.firstAfterHard, isFalse);
    });

    test('hart am Mittwoch: Donnerstag und Freitag', () {
      final r = legRestDays([legs(wed, LegTrainingLevel.hard)]);
      expect(r.keys.toSet(), {day(1), day(2)});
      expect(r[day(1)]!.firstAfterHard, isTrue);
      expect(r[day(2)]!.firstAfterHard, isFalse);
      expect(r[day(2)]!.cause.level, LegTrainingLevel.hard);
      expect(r[day(2)]!.cause.trainingDay, wed);
    });

    test('leicht: keiner, auch als erstes Beintraining überhaupt', () {
      expect(legRestDays([legs(wed, LegTrainingLevel.light, rpe: 9)]), isEmpty);
    });

    test('leicht nach langer Pause: keiner (keine Automatik)', () {
      final r = legRestDays([
        legs(day(-120), LegTrainingLevel.moderate),
        legs(wed, LegTrainingLevel.light),
      ]);
      expect(r.keys, [day(-119)]);
    });

    test('der Tag des Beintrainings ist nie Abstandstag', () {
      for (final level in LegTrainingLevel.values) {
        expect(legRestDays([legs(wed, level)]).containsKey(wed), isFalse);
      }
    });

    test('andere Arten zählen nicht', () {
      final r = legRestDays([
        ManualTraining(
          day: wed,
          kind: ManualTrainingKind.strengthUpper,
          duration: const Duration(minutes: 45),
          rpe: 9,
        ),
        ManualTraining(
          day: wed,
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 45),
          rpe: 9,
        ),
      ]);
      expect(r, isEmpty);
    });
  });

  group('Mehrere Beintrainings', () {
    test('Mo mittel und Di hart: Di, Mi, Do mit der Ursache des jüngsten', () {
      final mon = day(-2);
      final tue = day(-1);
      final r = legRestDays([
        legs(mon, LegTrainingLevel.moderate),
        legs(tue, LegTrainingLevel.hard),
      ]);
      expect(r.keys.toSet(), {tue, wed, day(1)});
      expect(
        r[tue]!.cause,
        LegRestCause(trainingDay: mon, level: LegTrainingLevel.moderate),
      );
      expect(
        r[wed]!.cause,
        LegRestCause(trainingDay: tue, level: LegTrainingLevel.hard),
      );
      expect(
        r[day(1)]!.cause,
        LegRestCause(trainingDay: tue, level: LegTrainingLevel.hard),
      );
      expect(r[wed]!.firstAfterHard, isTrue);
      expect(r[tue]!.firstAfterHard, isFalse);
    });

    test(
      'jüngeres mittleres Training löst ab, erster Tag nach hart bleibt',
      () {
        final r = legRestDays([
          legs(wed, LegTrainingLevel.hard),
          legs(day(1), LegTrainingLevel.moderate),
        ]);
        expect(r[day(2)]!.cause.trainingDay, day(1));
        expect(r[day(2)]!.cause.level, LegTrainingLevel.moderate);
        expect(r[day(1)]!.firstAfterHard, isTrue);
        expect(r[day(2)]!.firstAfterHard, isFalse);
      },
    );

    test('zwei Nachträge am selben Tag, mittel und hart: hart', () {
      for (final order in [
        [LegTrainingLevel.moderate, LegTrainingLevel.hard],
        [LegTrainingLevel.hard, LegTrainingLevel.moderate],
      ]) {
        final r = legRestDays([for (final l in order) legs(wed, l)]);
        expect(r.keys.toSet(), {day(1), day(2)});
        expect(r[day(1)]!.cause.level, LegTrainingLevel.hard);
        expect(r[day(1)]!.firstAfterHard, isTrue);
      }
    });
  });

  group('Kalender', () {
    test('hart am Samstag 27.03.2027: Sonntag (Zeitumstellung) und Montag', () {
      final r = legRestDays([
        legs(DateTime.utc(2027, 3, 27), LegTrainingLevel.hard),
      ]);
      expect(r.keys.toSet(), {
        DateTime.utc(2027, 3, 28),
        DateTime.utc(2027, 3, 29),
      });
    });

    test('Monats- und Jahreswechsel', () {
      final r = legRestDays([
        legs(DateTime.utc(2030, 12, 31), LegTrainingLevel.hard),
      ]);
      expect(r.keys.toSet(), {
        DateTime.utc(2031, 1, 1),
        DateTime.utc(2031, 1, 2),
      });
    });
  });

  test('Startwerte als benannte Parameter (PAR-239)', () {
    const p = PlanParameters(legRestModerateDays: 2, legRestHardDays: 3);
    final r = legRestDays([
      legs(wed, LegTrainingLevel.moderate),
    ], parameters: p);
    expect(r.keys.toSet(), {day(1), day(2)});
    expect(
      legRestDays([legs(wed, LegTrainingLevel.hard)], parameters: p).length,
      3,
    );
  });
}
