import 'package:adapters/adapters.dart';
import 'package:adapters/src/storage/goal_access.dart';
import 'package:adapters/src/storage/prediction_access.dart';
import 'package:core/core.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// Gespeicherte Tage ohne Uhrzeit (Zieldatum FR-0136, Tag einer
/// Referenzleistung FR-0129): Text `JJJJ-MM-TT` in der Datenbank, in `core` ein
/// Datumswert (UTC-Mitternacht). Ein Tag, den eine frühere Version geschrieben
/// hat, ist nach dem Lesen in jeder Zone derselbe Kalendertag und wird
/// unverändert zurückgeschrieben. Läuft im Gate unter `TZ=America/Los_Angeles`,
/// `Pacific/Auckland` und `UTC` (Zeitzonen-Stufe).
final _today = DateTime.utc(2026, 11, 1);

TrainingGoal _goal(DateTime targetDate) => TrainingGoal(
  type: GoalType.distance,
  distance: GoalDistance.tenKilometers,
  targetDate: targetDate,
  runDays: const {2, 4, 6},
  maxSessionSeconds: 7200,
  weeklyCapSeconds: 240 * 60.0,
  createdAt: DateTime.utc(2026, 11, 1, 9),
  hardSessionEnabled: false,
  canRun30: ContinuousRun30.yes,
);

ReferencePerformance _reference(DateTime date) => ReferencePerformance(
  kind: ReferenceKind.race,
  distanceMeters: 10000,
  seconds: 3000,
  date: date,
  createdAt: DateTime.utc(2026, 11, 20, 9),
);

void main() {
  late AppDatabase db;
  late DriftGoalStore goals;
  late DriftPredictionStore prediction;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    goals = DriftGoalStore(db);
    prediction = DriftPredictionStore(db);
  });
  tearDown(() => db.close());

  Future<String?> storedGoalDay() async =>
      (await db.select(db.goals).getSingle()).targetDate;

  Future<List<String>> storedReferenceDays() async => [
    for (final r in await db.select(db.referencePerformances).get())
      r.performedOn,
  ];

  group('Zieldatum', () {
    test('Bestand 2026-11-14 wird als 14.11. (UTC-Mitternacht) gelesen und '
        'unverändert zurückgeschrieben', () async {
      await goals.save(_goal(DateTime.utc(2026, 12, 1)), today: _today);
      // Wie von einer früheren Version geschrieben: nur der Text zählt.
      await db
          .update(db.goals)
          .write(const GoalsCompanion(targetDate: Value('2026-11-14')));

      final loaded = (await goals.goal())!;
      expect(loaded.targetDate, DateTime.utc(2026, 11, 14));
      expect(loaded.targetDate!.isUtc, isTrue);

      await goals.save(loaded, today: _today);
      expect(await storedGoalDay(), '2026-11-14');
    });

    test(
      'in der App gewählter 14.11. wird als 2026-11-14 gespeichert',
      () async {
        // Die Kalenderwahl liefert lokale Mitternacht; die App übergibt den Tag
        // als Datumswert.
        final picked = DateTime(2026, 11, 14);
        await goals.save(_goal(calendarDate(picked)), today: _today);
        expect(await storedGoalDay(), '2026-11-14');
        expect((await goals.goal())!.targetDate, DateTime.utc(2026, 11, 14));
      },
    );

    test('Zieldatum am Ortstag „heute“ gilt, am Vortag nicht', () async {
      await goals.save(
        _goal(DateTime.utc(2026, 11, 14)),
        today: DateTime.utc(2026, 11, 14),
      );
      expect(await storedGoalDay(), '2026-11-14');
      await expectLater(
        goals.save(
          _goal(DateTime.utc(2026, 11, 13)),
          today: DateTime.utc(2026, 11, 14),
        ),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.rejected,
          ),
        ),
      );
      expect(await storedGoalDay(), '2026-11-14');
    });
  });

  group('Referenzleistung', () {
    test('Bestand 2026-11-14 wird als 14.11. (UTC-Mitternacht) gelesen und '
        'unverändert zurückgeschrieben', () async {
      // Wie von einer früheren Version geschrieben: nur der Text zählt.
      await db
          .into(db.referencePerformances)
          .insert(
            ReferencePerformancesCompanion.insert(
              kind: ReferenceKind.race.name,
              distanceM: 10000,
              timeS: 3000,
              performedOn: '2026-11-14',
              createdAtUs: DateTime.utc(2026, 11, 20, 9).microsecondsSinceEpoch,
            ),
          );

      final loaded = (await prediction.references()).single.reference;
      expect(loaded.date, DateTime.utc(2026, 11, 14));
      expect(loaded.date.isUtc, isTrue);

      await prediction.addReference(loaded, today: DateTime.utc(2026, 11, 20));
      expect(await storedReferenceDays(), ['2026-11-14', '2026-11-14']);
    });

    test(
      'in der App gewählter 14.11. wird als 2026-11-14 gespeichert',
      () async {
        final picked = DateTime(2026, 11, 14);
        await prediction.addReference(
          _reference(calendarDate(picked)),
          today: DateTime.utc(2026, 11, 20),
        );
        expect(await storedReferenceDays(), ['2026-11-14']);
        expect(
          (await prediction.references()).single.reference.date,
          DateTime.utc(2026, 11, 14),
        );
      },
    );

    test('Datum am Ortstag „heute“ gilt, am Folgetag nicht', () async {
      await prediction.addReference(
        _reference(DateTime.utc(2026, 11, 14)),
        today: DateTime.utc(2026, 11, 14),
      );
      await expectLater(
        prediction.addReference(
          _reference(DateTime.utc(2026, 11, 15)),
          today: DateTime.utc(2026, 11, 14),
        ),
        throwsA(
          isA<StorageException>().having(
            (e) => e.failure,
            'failure',
            StorageFailure.rejected,
          ),
        ),
      );
      expect(await storedReferenceDays(), ['2026-11-14']);
    });
  });
}
