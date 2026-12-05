import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/health/imported_exercise_screen.dart';
import 'package:running_app/features/history/manual_training_screen.dart';
import 'package:running_app/features/summary/subjective_section.dart'
    show SubjectiveChoice;
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/l10n/app_localizations_de.dart';
import 'package:running_app/l10n/app_localizations_en.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';
import 'history_summary_test.dart' show seedRun, started, text;

/// Training nachtragen (WP18, FR-0199). Heute ist Mittwoch, der 17. Juni 2026,
/// 12 Uhr Ortszeit der laufenden Zone (das Gate wechselt sie über `TZ`).
final DateTime _now = DateTime(2026, 6, 17, 12);

/// Stellt [clock] auf die Ortszeit [local] der Prozesszone, mit dem Versatz,
/// den die Systemuhr der App für diesen Zeitpunkt liefert.
void _setLocal(FakeClock clock, DateTime local) {
  assert(!local.isUtc, 'Ortszeit erwartet');
  clock.set(local);
  clock.utcOffset = local.timeZoneOffset;
}

Future<Device> _start(WidgetTester tester, {DateTime? now}) async {
  final d = await started(tester);
  _setLocal(d.clock, now ?? _now);
  return d;
}

/// Angezeigter Tag auf dem Datumsknopf des Formulars.
String _formDate(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(of: key('manual_date'), matching: find.byType(Text)),
    )
    .single
    .data!;

/// [day] so formatiert, wie Formular und Verlauf ihn zeigen.
String _medium(WidgetTester tester, DateTime day) =>
    MaterialLocalizations.of(tester.element(find.byType(Scaffold).last))
        .formatMediumDate(day);

/// Wählt im offenen Formular den Tag [day] des angezeigten Monats.
Future<void> _pickDay(WidgetTester tester, int day) async {
  await tester.tap(key('manual_date'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('$day'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}

Future<void> _openHistory(WidgetTester tester) async {
  await tester.tap(key('home_history'));
  await tester.pumpAndSettle();
}

Future<void> _all(WidgetTester tester) async {
  await tester.tap(
    find
        .descendant(of: key('history_range'), matching: find.byType(InkWell))
        .last,
  );
  await tester.pumpAndSettle();
}

Future<void> _fill(
  WidgetTester tester, {
  String? minutes,
  int? rpe,
  String? kind,
}) async {
  if (kind != null) await tapKey(tester, 'manual_kind_$kind');
  if (minutes != null) {
    await tester.enterText(key('manual_minutes'), minutes);
    await tester.pump();
  }
  if (rpe != null) await tapKey(tester, 'manual_rpe_$rpe');
}

Future<List<StoredManualTraining>> _stored(Device d) =>
    d.session.manualTrainings.list();

/// Ob der Auswahl-Chip [k] gewählt ist.
bool _selected(WidgetTester tester, String k) =>
    tester.widget<SubjectiveChoice>(key(k)).selected;

/// Beschriftung des Auswahl-Chips [k].
String _chipLabel(WidgetTester tester, String k) =>
    tester.widget<SubjectiveChoice>(key(k)).label;

/// Öffnet im Verlauf einen neuen Nachtrag.
Future<void> _openAdd(WidgetTester tester) async {
  await _openHistory(tester);
  await tester.tap(key('manual_add'));
  await tester.pumpAndSettle();
}

void main() {
  group('Anlegen, Ändern, Löschen', () {
    testWidgets('Sonstiges anlegen: im Speicher, im Verlauf gekennzeichnet', (
      tester,
    ) async {
      final d = await _start(tester);
      await _openHistory(tester);
      expect(key('manual_add'), findsOneWidget);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _fill(tester, kind: 'other', minutes: '45', rpe: 5);
      await tapKey(tester, 'manual_save');

      final list = await _stored(d);
      expect(list, hasLength(1));
      final t = list.single.training;
      expect(t.kind, ManualTrainingKind.other);
      expect(t.duration, const Duration(minutes: 45));
      expect(t.rpe, 5);
      expect(t.hcAuto, isFalse);
      expect(t.isoDay, '2026-06-17', reason: 'Standard ist heute');

      final id = list.single.id;
      expect(find.text('Nachgetragen'), findsOneWidget);
      expect(text('manual_kind_$id'), 'Sonstiges');
      expect(text('manual_srpe_$id'), '225 Punkte (Schätzung)');
      expect(
        text('manual_basis_$id'),
        'Grundlage: Dauer 45:00 · Anstrengung 5',
      );
      expect(text('manual_not_rated_$id'), 'Belastung: nicht bewertet');
      expect(find.text('Ohne Karte und Distanz'), findsOneWidget);
      // Keine Karte, Distanz oder Pace für diesen Eintrag.
      expect(find.byType(Image), findsNothing);
      expect(key('history_distance_$id'), findsNothing);
      expect(key('history_pace_$id'), findsNothing);
      expect(key('history_miniature_$id'), findsNothing);
    });

    testWidgets(
      'Dauer 0, leere Dauer und fehlendes RPE sind nicht speicherbar',
      (tester) async {
        final d = await _start(tester);
        await _openHistory(tester);
        await tester.tap(key('manual_add'));
        await tester.pumpAndSettle();
        // Alles leer.
        await tapKey(tester, 'manual_save');
        expect(find.text('Bitte die Anstrengung wählen.'), findsOneWidget);
        expect(
          find.text('Bitte eine Dauer über 0 Minuten angeben.'),
          findsOneWidget,
        );
        // Dauer 0 mit RPE.
        await _fill(tester, minutes: '0', rpe: 4);
        await tapKey(tester, 'manual_save');
        expect(
          find.text('Bitte eine Dauer über 0 Minuten angeben.'),
          findsOneWidget,
        );
        // Gültige Dauer, RPE bleibt gewählt.
        await _fill(tester, minutes: '30');
        await tapKey(tester, 'manual_save');
        expect(await _stored(d), hasLength(1), reason: 'jetzt gültig');
      },
    );

    testWidgets('fehlendes RPE allein verhindert das Speichern', (
      tester,
    ) async {
      final d = await _start(tester);
      await _openHistory(tester);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _fill(tester, minutes: '30');
      await tapKey(tester, 'manual_save');
      expect(key('manual_rpe_error'), findsOneWidget);
      expect(key('manual_form'), findsOneWidget, reason: 'bleibt offen');
      expect(await _stored(d), isEmpty);
    });

    testWidgets('Ändern: RPE neu, sRPE folgt', (tester) async {
      final d = await _start(tester);
      final s = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.run,
          duration: const Duration(minutes: 45),
          rpe: 5,
        ),
      );
      await _openHistory(tester);
      expect(text('manual_srpe_${s.id}'), '225 Punkte (Schätzung)');
      await tester.tap(key('manual_training_${s.id}'));
      await tester.pumpAndSettle();
      expect(text('manual_rpe_label'), contains('5'));
      await _fill(tester, rpe: 7);
      await tapKey(tester, 'manual_save');
      final now = (await _stored(d)).single;
      expect(now.id, s.id);
      expect(now.training.rpe, 7);
      expect(now.training.kind, ManualTrainingKind.run);
      expect(text('manual_srpe_${s.id}'), '315 Punkte (Schätzung)');
    });

    testWidgets('Löschen mit Rückfrage: Abbrechen behält, Löschen entfernt', (
      tester,
    ) async {
      final d = await _start(tester);
      final s = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 20),
          rpe: 3,
        ),
      );
      await _openHistory(tester);
      await tester.tap(key('manual_delete_${s.id}'));
      await tester.pumpAndSettle();
      expect(find.text('Training löschen?'), findsOneWidget);
      await tester.tap(key('manual_delete_cancel'));
      await tester.pumpAndSettle();
      expect(await _stored(d), hasLength(1));
      await tester.tap(key('manual_delete_${s.id}'));
      await tester.pumpAndSettle();
      await tester.tap(key('manual_delete_confirm'));
      await tester.pumpAndSettle();
      expect(await _stored(d), isEmpty);
      expect(key('manual_training_${s.id}'), findsNothing);
    });

    testWidgets('Speicherfehler: Hinweis ohne Inhalt, nichts gespeichert', (
      tester,
    ) async {
      final d = await _start(tester);
      await _openHistory(tester);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _fill(tester, minutes: '30', rpe: 6);
      // Die Uhr springt zurück: Der gewählte Tag (heute) liegt nun in der
      // Zukunft, der Dienst lehnt ab.
      _setLocal(d.clock, DateTime(2026, 6, 10, 12));
      await tapKey(tester, 'manual_save');
      expect(
        text('manual_save_failed'),
        'Das Training konnte nicht gespeichert werden.',
      );
      expect(await _stored(d), isEmpty);
      expect(find.textContaining('SubjectiveRangeError'), findsNothing);
    });
  });

  group('Datum', () {
    testWidgets('Zukunft nicht wählbar, Vergangenheit schon', (tester) async {
      await _start(tester).then((d) async {
        await _openHistory(tester);
        await tester.tap(key('manual_add'));
        await tester.pumpAndSettle();
        final before = tester
            .widgetList<Text>(
              find.descendant(
                of: key('manual_date'),
                matching: find.byType(Text),
              ),
            )
            .single
            .data;
        // Morgen (18.) lässt sich nicht antippen.
        await tester.tap(key('manual_date'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('18'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        String shown() => tester
            .widgetList<Text>(
              find.descendant(
                of: key('manual_date'),
                matching: find.byType(Text),
              ),
            )
            .single
            .data!;
        expect(shown(), before);
        // Gestern (16.) schon.
        await tester.tap(key('manual_date'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('16'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(shown(), isNot(before));
        await _fill(tester, minutes: '30', rpe: 3);
        await tapKey(tester, 'manual_save');
        expect((await _stored(d)).single.training.isoDay, '2026-06-16');
      });
    });
  });

  // Der Tag entsteht als Kalendertag (Jahr, Monat, Tag) des Ortstags, nie über
  // `toUtc()`/`toLocal()`: Westlich von UTC (Los Angeles) und weit östlich
  // (Kiritimati UTC+14, Auckland UTC+13 im November) läge der UTC-Tag sonst
  // einen Tag daneben. Das Gate führt diese Gruppe unter mehreren `TZ` aus.
  group('Tag in jeder Zeitzone (Ortstag)', () {
    final november = DateTime(2026, 11, 20, 12);

    testWidgets('Kalenderwahl 14.11.: gespeichert und im Verlauf am 14.11.', (
      tester,
    ) async {
      final d = await _start(tester, now: november);
      await _openHistory(tester);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _pickDay(tester, 14);
      expect(_formDate(tester), _medium(tester, DateTime.utc(2026, 11, 14)));
      await _fill(tester, minutes: '40', rpe: 4);
      await tapKey(tester, 'manual_save');

      final stored = (await _stored(d)).single;
      expect(stored.training.isoDay, '2026-11-14');
      await _all(tester);
      expect(
        text('manual_date_${stored.id}'),
        _medium(tester, DateTime.utc(2026, 11, 14)),
      );
    });

    // 23:30 und 00:30 Ortszeit: In Los Angeles ist um 23:30 der UTC-Tag schon
    // der nächste, in Kiritimati um 00:30 noch der vorige.
    for (final (local, today, tomorrow) in [
      (DateTime(2026, 11, 20, 23, 30), '2026-11-20', 21),
      (DateTime(2026, 11, 21, 0, 30), '2026-11-21', 22),
    ]) {
      testWidgets(
        'ohne Kalenderwahl um ${local.hour}:${local.minute}: Ortstag $today, '
        'kein Tag danach wählbar',
        (tester) async {
          final d = await _start(tester, now: local);
          await _openHistory(tester);
          await tester.tap(key('manual_add'));
          await tester.pumpAndSettle();
          final shown = _formDate(tester);
          expect(shown, _medium(tester, DateTime.parse('${today}T00:00:00Z')));
          // Morgen ist im Dialog nicht wählbar: Der Tag bleibt.
          await _pickDay(tester, tomorrow);
          expect(_formDate(tester), shown);
          await _fill(tester, minutes: '30', rpe: 3);
          await tapKey(tester, 'manual_save');
          expect((await _stored(d)).single.training.isoDay, today);
        },
      );
    }

    // Beginn 23:30 bzw. 00:30 Ortszeit; der Datensatz trägt keinen eigenen
    // Versatz, es gilt der der Uhr zum Beginn.
    for (final (start, day) in [
      (DateTime(2026, 11, 18, 23, 30), '2026-11-18'),
      (DateTime(2026, 11, 19, 0, 30), '2026-11-19'),
    ]) {
      testWidgets(
        'Übernahme aus Health Connect, Beginn ${start.hour}:${start.minute}: '
        'Tag des Beginns $day',
        (tester) async {
          final clock = FakeClock(november);
          _setLocal(clock, november);
          final session = await FakeStorage().open(Uint8List(32));
          addTearDown(session.close);
          final exercise = HealthRecord(
            kind: HealthDataKind.exercise,
            id: 'hc-test-1',
            origin: 'com.example.fitness',
            start: start.toUtc(),
            end: start.toUtc().add(const Duration(minutes: 50)),
          );
          await tester.pumpWidget(
            localizedApp(
              home: ImportedExerciseScreen(
                exercise: exercise,
                session: session,
                clock: clock,
                today: '2026-11-20',
                onAdopt: (context, e) => adoptImportedExercise(
                  context,
                  e,
                  service: SubjectiveService(session: session, clock: clock),
                  clock: clock,
                  today: '2026-11-20',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tapKey(tester, 'health_take');
          expect(
            _formDate(tester),
            _medium(tester, DateTime.parse('${day}T00:00:00Z')),
          );
          await _fill(tester, rpe: 5);
          await tapKey(tester, 'manual_save');
          final stored = (await session.manualTrainings.list()).single;
          expect(stored.training.isoDay, day);
          expect(stored.training.hcId, 'hc-test-1');
          expect(stored.training.duration, const Duration(minutes: 50));
        },
      );
    }

    testWidgets('Kraft Beine/Hüfte, Kalenderwahl 14.11. um 23:30: Tag bleibt', (
      tester,
    ) async {
      final d = await _start(tester, now: DateTime(2026, 11, 20, 23, 30));
      await _openHistory(tester);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _fill(tester, kind: 'strength_legs');
      await tapKey(tester, 'manual_leg_level_hard');
      await _pickDay(tester, 14);
      await _fill(tester, minutes: '50', rpe: 6);
      await tapKey(tester, 'manual_save');
      final stored = (await _stored(d)).single;
      expect(stored.training.isoDay, '2026-11-14');
      expect(stored.training.legLevel, LegTrainingLevel.hard);
      await _all(tester);
      expect(
        text('manual_date_${stored.id}'),
        _medium(tester, DateTime.utc(2026, 11, 14)),
      );
    });

    testWidgets('Ändern ohne Datumswahl verschiebt den Tag nicht', (
      tester,
    ) async {
      // Spät am Abend: In Los Angeles ist der UTC-Tag schon der nächste.
      final d = await _start(tester, now: DateTime(2026, 11, 20, 23, 30));
      await _openHistory(tester);
      await tester.tap(key('manual_add'));
      await tester.pumpAndSettle();
      await _pickDay(tester, 14);
      await _fill(tester, minutes: '40', rpe: 4);
      await tapKey(tester, 'manual_save');
      final id = (await _stored(d)).single.id;
      await _all(tester);

      for (final rpe in [6, 7]) {
        await tapKey(tester, 'manual_training_$id');
        expect(_formDate(tester), _medium(tester, DateTime.utc(2026, 11, 14)));
        await _fill(tester, rpe: rpe);
        await tapKey(tester, 'manual_save');
        final now = (await _stored(d)).single;
        expect(now.training.rpe, rpe);
        expect(now.training.isoDay, '2026-11-14', reason: 'nach RPE $rpe');
        expect(
          text('manual_date_$id'),
          _medium(tester, DateTime.utc(2026, 11, 14)),
        );
      }
    });
  });

  group('Verlauf', () {
    testWidgets('Lauf und Sonstiges nach Datum einsortiert, beide gezeigt', (
      tester,
    ) async {
      final d = await _start(tester);
      final run = await seedRun(d.session, DateTime.utc(2026, 6, 16, 8));
      final other = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 17),
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 60),
          rpe: 4,
        ),
      );
      final manualRun = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 15),
          kind: ManualTrainingKind.run,
          duration: const Duration(minutes: 30),
          rpe: 6,
        ),
      );
      await _openHistory(tester);
      await _all(tester);
      double top(String k) => tester.getTopLeft(key(k)).dy;
      expect(
        top('manual_training_${other.id}'),
        lessThan(top('history_run_$run')),
      );
      expect(
        top('history_run_$run'),
        lessThan(top('manual_training_${manualRun.id}')),
      );
      expect(text('manual_kind_${other.id}'), 'Sonstiges');
      expect(text('manual_kind_${manualRun.id}'), 'Lauf');
      expect(text('manual_srpe_${manualRun.id}'), '180 Punkte (Schätzung)');
      // Der aufgezeichnete Lauf behält Strecke und Pace, die Summe zählt ihn allein.
      expect(key('history_distance_$run'), findsOneWidget);
      expect(text('history_total_runs'), '1');
    });

    testWidgets('nur nachgetragene Trainings: Liste statt Leerzustand', (
      tester,
    ) async {
      final d = await _start(tester);
      await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 20),
          rpe: 2,
        ),
      );
      await _openHistory(tester);
      expect(key('history_empty'), findsNothing);
      expect(find.text('Nachgetragen'), findsOneWidget);
      expect(key('history_total_runs'), findsNothing);
    });

    testWidgets('Englisch', (tester) async {
      final d = Device();
      await d.start(tester, const Locale('en'));
      await d.skipSetup(tester);
      _setLocal(d.clock, _now);
      await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.other,
          duration: const Duration(minutes: 45),
          rpe: 5,
        ),
      );
      await _openHistory(tester);
      expect(find.text('Added manually'), findsOneWidget);
      expect(find.text('Load: not rated'), findsOneWidget);
      expect(find.text('225 points (estimate)'), findsOneWidget);
    });
  });

  // Arten und Stufe beim Beintraining (FR-0199, PAR-238, DEC-0077).
  group('Kraftarten und Stufe', () {
    const kinds = [
      'manual_kind_run',
      'manual_kind_strength_legs',
      'manual_kind_strength_upper',
      'manual_kind_other',
    ];
    const levels = [
      'manual_leg_level_light',
      'manual_leg_level_moderate',
      'manual_leg_level_hard',
    ];

    testWidgets('vier Arten in fester Reihenfolge, jede wählbar', (
      tester,
    ) async {
      await _start(tester);
      await _openAdd(tester);
      expect(
        [for (final k in kinds) _chipLabel(tester, k)],
        ['Lauf', 'Kraft Beine/Hüfte', 'Kraft Oberkörper/Rumpf', 'Sonstiges'],
      );
      double left(String k) => tester.getTopLeft(key(k)).dx;
      double top(String k) => tester.getTopLeft(key(k)).dy;
      for (var i = 1; i < kinds.length; i++) {
        final before = kinds[i - 1], now = kinds[i];
        expect(
          top(before) < top(now) ||
              (top(before) == top(now) && left(before) < left(now)),
          isTrue,
          reason: '$before vor $now',
        );
      }
      expect(_selected(tester, 'manual_kind_run'), isTrue, reason: 'Vorgabe');
      for (final k in kinds) {
        await tapKey(tester, k);
        for (final other in kinds) {
          expect(_selected(tester, other), other == k, reason: '$k: $other');
        }
      }
    });

    testWidgets('Stufe nur bei Kraft Beine/Hüfte, Vorgabe mittel', (
      tester,
    ) async {
      await _start(tester);
      await _openAdd(tester);
      for (final k in [
        'manual_kind_run',
        'manual_kind_strength_upper',
        'manual_kind_other',
      ]) {
        await tapKey(tester, k);
        expect(key('manual_leg_level'), findsNothing, reason: k);
        expect(key('manual_leg_level_help'), findsNothing, reason: k);
      }
      await tapKey(tester, 'manual_kind_strength_legs');
      expect(key('manual_leg_level'), findsOneWidget);
      expect(
        [for (final k in levels) _chipLabel(tester, k)],
        ['leicht', 'mittel', 'hart'],
      );
      expect(
        [for (final k in levels) _selected(tester, k)],
        [false, true, false],
      );
      expect(find.text('Stufe, Pflichtangabe'), findsOneWidget);
      expect(
        text('manual_leg_level_help'),
        '„hart“: bis nahe an die Erschöpfung, neue Übungen, nach einer Pause '
        'oder deutlich mehr Gewicht.',
      );
    });

    for (final (chip, level) in [
      (null, LegTrainingLevel.moderate),
      ('hard', LegTrainingLevel.hard),
      ('light', LegTrainingLevel.light),
      ('moderate', LegTrainingLevel.moderate),
    ]) {
      testWidgets('Kraft Beine/Hüfte ${chip ?? 'ohne Wahl'} gespeichert: '
          'strengthLegs/${level.name}', (tester) async {
        final d = await _start(tester);
        await _openAdd(tester);
        await _fill(tester, kind: 'strength_legs', minutes: '50', rpe: 6);
        if (chip != null) await tapKey(tester, 'manual_leg_level_$chip');
        await tapKey(tester, 'manual_save');
        final t = (await _stored(d)).single.training;
        expect(t.kind, ManualTrainingKind.strengthLegs);
        expect(t.legLevel, level);
        expect(t.duration, const Duration(minutes: 50));
        expect(t.rpe, 6);
        expect(t.isoDay, '2026-06-17');
      });
    }

    for (final (kind, expected) in [
      ('other', ManualTrainingKind.other),
      ('strength_upper', ManualTrainingKind.strengthUpper),
      ('run', ManualTrainingKind.run),
    ]) {
      testWidgets(
        'Wechsel von hart auf $kind: Stufe weg, ohne Stufe gespeichert',
        (tester) async {
          final d = await _start(tester);
          await _openAdd(tester);
          await _fill(tester, kind: 'strength_legs', minutes: '40', rpe: 5);
          await tapKey(tester, 'manual_leg_level_hard');
          await _fill(tester, kind: kind);
          expect(key('manual_leg_level'), findsNothing);
          await tapKey(tester, 'manual_save');
          final t = (await _stored(d)).single.training;
          expect(t.kind, expected);
          expect(t.legLevel, isNull);
        },
      );
    }

    testWidgets('Ändern: Art und Stufe vorbelegt, Wechsel und zurück', (
      tester,
    ) async {
      final d = await _start(tester);
      final s = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.strengthLegs,
          legLevel: LegTrainingLevel.hard,
          duration: const Duration(minutes: 50),
          rpe: 6,
          hcId: 'hc-test-2',
          hcAuto: true,
        ),
      );
      expect((await _stored(d)).single.training.hcAuto, isTrue);
      await _openHistory(tester);
      expect(text('manual_kind_${s.id}'), 'Kraft Beine/Hüfte · hart');
      await tapKey(tester, 'manual_training_${s.id}');
      expect(_selected(tester, 'manual_kind_strength_legs'), isTrue);
      expect(
        [for (final k in levels) _selected(tester, k)],
        [false, false, true],
      );
      await tapKey(tester, 'manual_leg_level_light');
      await tapKey(tester, 'manual_save');
      var now = (await _stored(d)).single;
      expect(now.id, s.id);
      expect(now.training.legLevel, LegTrainingLevel.light);
      expect(now.training.hcId, 'hc-test-2', reason: 'Herkunft bleibt');
      expect(
        now.training.hcAuto,
        isFalse,
        reason: 'von Hand geändert: nicht mehr automatisch übernommen',
      );
      expect(text('manual_kind_${s.id}'), 'Kraft Beine/Hüfte · leicht');

      await tapKey(tester, 'manual_training_${s.id}');
      expect(
        [for (final k in levels) _selected(tester, k)],
        [true, false, false],
      );
      await _fill(tester, kind: 'strength_upper');
      await tapKey(tester, 'manual_save');
      now = (await _stored(d)).single;
      expect(now.training.kind, ManualTrainingKind.strengthUpper);
      expect(now.training.legLevel, isNull);
      expect(now.training.hcId, 'hc-test-2');
      expect(text('manual_kind_${s.id}'), 'Kraft Oberkörper/Rumpf');

      await tapKey(tester, 'manual_training_${s.id}');
      expect(_selected(tester, 'manual_kind_strength_upper'), isTrue);
      expect(key('manual_leg_level'), findsNothing);
      await _fill(tester, kind: 'strength_legs');
      expect(
        [for (final k in levels) _selected(tester, k)],
        [false, true, false],
        reason: 'ohne gespeicherte Stufe gilt die Vorgabe',
      );
      await tapKey(tester, 'manual_save');
      now = (await _stored(d)).single;
      expect(now.training.kind, ManualTrainingKind.strengthLegs);
      expect(now.training.legLevel, LegTrainingLevel.moderate);
    });

    testWidgets('Screenreader: Label je Chip, Stufe mit Art', (tester) async {
      final handle = tester.ensureSemantics();
      await _start(tester);
      await _openAdd(tester);
      await tapKey(tester, 'manual_kind_strength_legs');
      for (final label in [
        'Lauf',
        'Kraft Beine/Hüfte',
        'Kraft Oberkörper/Rumpf',
        'Sonstiges',
        'Kraft Beine/Hüfte, leicht',
        'Kraft Beine/Hüfte, mittel',
        'Kraft Beine/Hüfte, hart',
      ]) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      expect(
        tester.getSemantics(key('manual_leg_level_moderate')),
        matchesSemantics(
          label: 'Kraft Beine/Hüfte, mittel',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('Übernahme aus Health Connect: Sonstiges vorbelegt, als Kraft '
        'Oberkörper/Rumpf gespeichert, kein zweites Übernehmen', (
      tester,
    ) async {
      final clock = FakeClock(_now);
      _setLocal(clock, _now);
      final session = await FakeStorage().open(Uint8List(32));
      addTearDown(session.close);
      final start = DateTime(2026, 6, 16, 18);
      final exercise = HealthRecord(
        kind: HealthDataKind.exercise,
        id: 'hc-test-3',
        origin: 'com.example.fitness',
        start: start.toUtc(),
        end: start.toUtc().add(const Duration(minutes: 40)),
        // Keine Laufart.
        exerciseType: 70,
      );
      await tester.pumpWidget(
        localizedApp(
          home: ImportedExerciseScreen(
            exercise: exercise,
            session: session,
            clock: clock,
            today: '2026-06-17',
            onAdopt: (context, e) => adoptImportedExercise(
              context,
              e,
              service: SubjectiveService(session: session, clock: clock),
              clock: clock,
              today: '2026-06-17',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, 'health_take');
      expect(_selected(tester, 'manual_kind_other'), isTrue);
      expect(key('manual_leg_level'), findsNothing);
      await _fill(tester, kind: 'strength_upper', rpe: 5);
      await tapKey(tester, 'manual_save');
      final stored = (await session.manualTrainings.list()).single;
      expect(stored.training.kind, ManualTrainingKind.strengthUpper);
      expect(stored.training.legLevel, isNull);
      expect(stored.training.hcId, 'hc-test-3');
      expect(stored.training.hcAuto, isFalse);
      expect(stored.training.isoDay, '2026-06-16');
      expect(key('health_taken'), findsOneWidget);
      expect(key('health_take'), findsNothing);
      expect(
        await SubjectiveService(
          session: session,
          clock: clock,
        ).isAdopted('hc-test-3'),
        isTrue,
      );
    });

    testWidgets('Übernahme als Kraft Beine/Hüfte mit Stufe hart', (
      tester,
    ) async {
      final clock = FakeClock(_now);
      _setLocal(clock, _now);
      final session = await FakeStorage().open(Uint8List(32));
      addTearDown(session.close);
      final start = DateTime(2026, 6, 15, 7);
      final exercise = HealthRecord(
        kind: HealthDataKind.exercise,
        id: 'hc-test-4',
        origin: 'com.example.fitness',
        start: start.toUtc(),
        end: start.toUtc().add(const Duration(minutes: 30)),
        exerciseType: 70,
      );
      await tester.pumpWidget(
        localizedApp(
          home: Builder(
            builder: (context) => TextButton(
              key: const Key('go'),
              onPressed: () => adoptImportedExercise(
                context,
                exercise,
                service: SubjectiveService(session: session, clock: clock),
                clock: clock,
                today: '2026-06-17',
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await tapKey(tester, 'go');
      await _fill(tester, kind: 'strength_legs', rpe: 7);
      await tapKey(tester, 'manual_leg_level_hard');
      await tapKey(tester, 'manual_save');
      final t = (await session.manualTrainings.list()).single.training;
      expect(t.kind, ManualTrainingKind.strengthLegs);
      expect(t.legLevel, LegTrainingLevel.hard);
      expect(t.hcId, 'hc-test-4');
      expect(t.hcAuto, isFalse);
    });

    testWidgets('Verlauf Englisch: Kraftarten mit Stufe', (tester) async {
      final d = Device();
      await d.start(tester, const Locale('en'));
      await d.skipSetup(tester);
      _setLocal(d.clock, _now);
      final legs = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 16),
          kind: ManualTrainingKind.strengthLegs,
          legLevel: LegTrainingLevel.light,
          duration: const Duration(minutes: 45),
          rpe: 5,
        ),
      );
      final upper = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 15),
          kind: ManualTrainingKind.strengthUpper,
          duration: const Duration(minutes: 30),
          rpe: 4,
        ),
      );
      await _openHistory(tester);
      expect(text('manual_kind_${legs.id}'), 'Strength legs/hips · light');
      expect(text('manual_kind_${upper.id}'), 'Strength upper body/core');
    });

    testWidgets('Verlauf Deutsch: Kraftarten mit Stufe', (tester) async {
      final d = await _start(tester);
      final ids = <LegTrainingLevel, int>{};
      for (final (i, level) in LegTrainingLevel.values.indexed) {
        ids[level] = (await d.session.manualTrainings.add(
          ManualTraining(
            day: DateTime.utc(2026, 6, 16 - i),
            kind: ManualTrainingKind.strengthLegs,
            legLevel: level,
            duration: const Duration(minutes: 45),
            rpe: 5,
          ),
        )).id;
      }
      final upper = await d.session.manualTrainings.add(
        ManualTraining(
          day: DateTime.utc(2026, 6, 12),
          kind: ManualTrainingKind.strengthUpper,
          duration: const Duration(minutes: 30),
          rpe: 4,
        ),
      );
      await _openHistory(tester);
      await _all(tester);
      expect(
        text('manual_kind_${ids[LegTrainingLevel.light]}'),
        'Kraft Beine/Hüfte · leicht',
      );
      expect(
        text('manual_kind_${ids[LegTrainingLevel.moderate]}'),
        'Kraft Beine/Hüfte · mittel',
      );
      expect(
        text('manual_kind_${ids[LegTrainingLevel.hard]}'),
        'Kraft Beine/Hüfte · hart',
      );
      expect(text('manual_kind_${upper.id}'), 'Kraft Oberkörper/Rumpf');
    });
  });

  // PAR-174: keine Zustands-, Risiko- oder Sicherheitswörter in den neuen
  // Texten zu Kraftarten, Stufe und Pausenhinweis (DEC-0077, PAR-238).
  group('Texte ohne Wörter aus PAR-174', () {
    final forbidden = RegExp(
      r'erholt|ermüdet|erholungszustand|sicher|verletzungsrisiko|überlastung|'
      r'recovered|rested|fatigued|\bsafe|injury|overload|\bfit\b',
      caseSensitive: false,
    );
    for (final l in <AppLocalizations>[
      AppLocalizationsDe(),
      AppLocalizationsEn(),
    ]) {
      test(l.localeName, () {
        final texts = [
          for (final k in ManualTrainingKind.values) manualKindLabel(l, k),
          for (final v in LegTrainingLevel.values) legLevelLabel(l, v),
          for (final v in LegTrainingLevel.values)
            manualKindText(
              l,
              ManualTraining(
                day: DateTime.utc(2026, 6, 16),
                kind: ManualTrainingKind.strengthLegs,
                legLevel: v,
                duration: const Duration(minutes: 30),
                rpe: 5,
              ),
            ),
          l.manualLegLevel,
          l.manualLegLevelHardHelp,
          l.recoveryStrengthNotCounted,
        ];
        expect(texts, hasLength(13));
        for (final t in texts) {
          expect(forbidden.hasMatch(t), isFalse, reason: t);
        }
        // Die Prüfung greift.
        expect(forbidden.hasMatch('Du bist erholt.'), isTrue);
        expect(forbidden.hasMatch('Overload ahead.'), isTrue);
      });
    }
  });

  group('Statistik, VO₂max, Bestwerte unverändert', () {
    testWidgets(
      'mit nachgetragenem Training bleiben alle Läufauswertungen gleich',
      (tester) async {
        final d = await _start(tester);
        await seedRun(d.session, DateTime.utc(2026, 6, 16, 8));
        await seedRun(d.session, DateTime.utc(2026, 6, 10, 8), minutes: 30);

        Future<List<Object?>> snapshot() async {
          final runs = await d.session.runs.list();
          final overviews = await RunOverviewService(
            session: d.session,
            clock: d.clock,
          ).load();
          final figures = [for (final o in overviews) o.toFigures()];
          final totals = historyTotals(HistoryRange.all, '2026-06-17', figures);
          final stats = computePeriodStatistics(
            StatisticsPeriod.weekOf('2026-06-17'),
            figures,
          );
          final fitness = await FitnessOverviewService(session: d.session)
              .load(runs);
          final values = await d.session.values.readRunValues({
            vo2maxRunValueKey,
          });
          return [
            [for (final r in runs) r.id],
            [
              for (final o in overviews)
                (
                  o.run.id,
                  o.distanceMeters,
                  o.averagePaceSecondsPerKm,
                  o.totalTime,
                ),
            ],
            (totals.runCount, totals.distanceMeters, totals.totalTime),
            (
              stats.runCount,
              stats.trainingDays,
              stats.distanceMeters.toString(),
              stats.bestPaceSecondsPerKm.toString(),
              stats.trimpPoints.toString(),
            ),
            (
              fitness.runEstimates.length,
              fitness.pendingRuns,
              fitness.longTerm?.value,
            ),
            values.keys.toList(),
          ];
        }

        final before = await snapshot();
        // Über den Dienst wie die Oberfläche, nicht am Dienst vorbei.
        await SubjectiveService(session: d.session, clock: d.clock).addTraining(
          ManualTraining(
            day: DateTime.utc(2026, 6, 16),
            kind: ManualTrainingKind.run,
            duration: const Duration(minutes: 90),
            rpe: 9,
          ),
        );
        expect(await snapshot(), before);
        expect((await d.session.runs.list()), hasLength(2));
      },
    );
  });

  group('Schriftfaktor 1,3 auf 360 x 640', () {
    for (final dark in [false, true]) {
      testWidgets(
        '${dark ? 'dunkel' : 'hell'}: Formular und Eintrag ohne Überlauf, 48 dp',
        (tester) async {
          final d = await _start(tester);
          final s = await d.session.manualTrainings.add(
            ManualTraining(
              day: DateTime.utc(2026, 6, 16),
              kind: ManualTrainingKind.other,
              duration: const Duration(minutes: 45),
              rpe: 5,
            ),
          );
          tester.view.physicalSize = const Size(360, 640);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = 1.3;
          tester.platformDispatcher.platformBrightnessTestValue = dark
              ? Brightness.dark
              : Brightness.light;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          await _openHistory(tester);
          expect(tester.takeException(), isNull);
          for (final k in ['manual_add', 'manual_delete_${s.id}']) {
            final size = tester.getSize(key(k));
            expect(
              size.height,
              greaterThanOrEqualTo(RamuriTheme.minTarget),
              reason: k,
            );
            expect(
              size.width,
              greaterThanOrEqualTo(RamuriTheme.minTarget),
              reason: k,
            );
          }
          await tester.tap(key('manual_add'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(key('manual_kind_strength_legs'));
          await tapKey(tester, 'manual_kind_strength_legs');
          expect(tester.takeException(), isNull);
          for (final k in [
            'manual_date',
            'manual_kind_run',
            'manual_kind_strength_legs',
            'manual_kind_strength_upper',
            'manual_kind_other',
            'manual_leg_level_light',
            'manual_leg_level_moderate',
            'manual_leg_level_hard',
            'manual_rpe_0',
            'manual_rpe_10',
            'manual_save',
          ]) {
            await tester.ensureVisible(key(k));
            final size = tester.getSize(key(k));
            expect(
              size.height,
              greaterThanOrEqualTo(RamuriTheme.minTarget),
              reason: k,
            );
            expect(
              size.width,
              greaterThanOrEqualTo(RamuriTheme.minTarget),
              reason: k,
            );
          }
          await tapKey(tester, 'manual_save');
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
