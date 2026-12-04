import 'dart:async';
import 'dart:math' as math;

import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/home/app_shell.dart';
import 'package:running_app/data_changes.dart';
import 'package:running_app/features/settings/app_settings.dart';
import 'package:running_app/features/statistics/prediction_card.dart';
import 'package:running_app/features/statistics/prediction_controller.dart';
import 'package:running_app/features/statistics/progress_header.dart';
import 'package:running_app/offload_scope.dart';
import 'package:running_app/ui/ui.dart';

import 'app_harness.dart';
import 'history_summary_test.dart' show seedRun, started;
import 'statistics_test.dart' show openStats;

/// Karte „Prognose“ auf Fortschritt (WP20 Teil C): Anzeige je Stufe, Eintragen,
/// Löschen, Vorschlag bestätigen und ablehnen, Layout.

final DateTime _now = DateTime(2026, 6, 10, 12);

PredictionStore _store(Device d) => (d.session as PredictionStorage).prediction;

Future<int> addRef(
  Device d,
  ReferenceKind kind,
  double meters,
  double seconds, {
  int daysAgo = 20,
  String? runId,
}) {
  final today = calendarDay(d.clock.now(), d.clock);
  return _store(d).addReference(
    ReferencePerformance(
      kind: kind,
      distanceMeters: meters,
      seconds: seconds,
      date: today.subtract(Duration(days: daysAgo)),
      createdAt: d.clock.now(),
      runId: runId,
    ),
    today: today,
  );
}

Future<Device> boot(WidgetTester tester) async {
  final d = await started(tester);
  d.clock.set(_now);
  return d;
}

DateTime _at(int daysAgo, [int hour = 8]) =>
    DateTime.utc(2026, 6, 10, hour).subtract(Duration(days: daysAgo));

/// Je rollender Woche der letzten [weeks] zwei kurze Läufe.
Future<void> regularRuns(Device d, {int weeks = 8}) async {
  for (var w = 0; w < weeks; w++) {
    await seedRun(d.session, _at(7 * w + 1));
    await seedRun(d.session, _at(7 * w + 3));
  }
}

Future<void> pumpCard(
  WidgetTester tester,
  Device d, {
  String locale = 'de',
  double width = 411,
  double scale = 1,
  Brightness brightness = Brightness.light,
  bool vo2 = false,
  DataChanges? changes,
  DistanceUnit unit = DistanceUnit.kilometers,
  StorageSession? session,
}) async {
  tester.view.physicalSize = Size(width, 2600);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final settings = await AppSettings.load(d.session.settings, d.clock);
  if (unit == DistanceUnit.miles) await settings.setDistanceUnit(unit);
  final holder = AppSettingsHolder()..attach(settings);
  await tester.pumpWidget(
    OffloadScope(
      offload: inlineOffload,
      child: AppSettingsScope(
        holder: holder,
        child: localizedApp(
          locale: Locale(locale),
          brightness: brightness,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: PredictionCard(
                session: session ?? d.session,
                clock: d.clock,
                hasVo2maxEstimate: vo2,
                changes: changes,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Speicher, dessen Ablehnen und Neuladen der Test anhalten kann.
class _GatedStore implements PredictionStore {
  _GatedStore(this._inner);
  final PredictionStore _inner;

  /// Hält `rejectSuggestion` an, bis es fertig ist.
  Completer<void>? holdReject;

  /// Hält das Lesen der abgelehnten Läufe an (erster Schritt des Neuladens).
  Completer<void>? holdReload;

  @override
  Future<void> rejectSuggestion(int runId) async {
    await holdReject?.future;
    await _inner.rejectSuggestion(runId);
  }

  @override
  Future<Set<int>> rejectedSuggestions() async {
    await holdReload?.future;
    return _inner.rejectedSuggestions();
  }

  @override
  Future<int> addReference(
    ReferencePerformance reference, {
    required DateTime today,
  }) => _inner.addReference(reference, today: today);
  @override
  Future<void> deleteReference(int id) => _inner.deleteReference(id);

  /// Zusätzliche, am Speicher vorbei „importierte“ Referenzen (jüngste zuerst
  /// vor den gespeicherten).
  List<StoredReference> imported = [];

  @override
  Future<List<StoredReference>> references() async => [
    ...imported,
    ...await _inner.references(),
  ];
  @override
  Future<ReferencePerformance?> activeReference() async =>
      _coreActive([for (final s in await references()) s.reference]);
}

ReferencePerformance? _coreActive(Iterable<ReferencePerformance> all) =>
    activeReference(all);

class _GatedSession implements StorageSession, PredictionStorage {
  _GatedSession(this._inner)
    : prediction = _GatedStore((_inner as PredictionStorage).prediction);
  final StorageSession _inner;
  @override
  final _GatedStore prediction;

  @override
  RunStore get runs => _inner.runs;
  @override
  RunMarkerStore get markers => _inner.markers;
  @override
  RawDataStore get rawData => _inner.rawData;
  @override
  PreprocessingStore get preprocessing => _inner.preprocessing;
  @override
  RatedSectionStore get sections => _inner.sections;
  @override
  ComputedValueStore get values => _inner.values;
  @override
  ProfileStore get profile => _inner.profile;
  @override
  SettingsStore get settings => _inner.settings;
  @override
  KnownDeviceStore get devices => _inner.devices;
  @override
  ConsentStore get consents => _inner.consents;

  /// Lässt das Lesen der Lauf-Übersicht scheitern (RPE nicht lesbar).
  bool failRuns = false;

  @override
  RunSubjectiveStore get subjective =>
      failRuns ? _BrokenSubjective() : _inner.subjective;
  @override
  ManualTrainingStore get manualTrainings => _inner.manualTrainings;
  @override
  Future<void> deleteRun(int runId) => _inner.deleteRun(runId);
  @override
  Future<void> deleteAll() => _inner.deleteAll();
  @override
  Future<void> close() => _inner.close();
}

/// Jeder Zugriff scheitert mit einem Fehler, der nie sichtbar werden darf.
class _BrokenSubjective implements RunSubjectiveStore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Future<Never>.error(StateError(_secretError));
}

const _secretError = 'Geheimnis RPE 9 bei 4:48 min/km';

TextButton _buttonOf(String k) =>
    find
            .descendant(of: key(k), matching: find.byType(TextButton))
            .evaluate()
            .single
            .widget
        as TextButton;

bool _enabled(String k) => _buttonOf(k).onPressed != null;

String txt(String k) {
  final t = key(k).evaluate().single.widget as Text;
  return t.textSpan?.toPlainText() ?? t.data!;
}

/// Alle Texte der Karte, zusammengefügt.
String cardText(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(of: key('prediction_card'), matching: find.byType(Text)),
    )
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .join('\n');

Future<void> tapKey(WidgetTester tester, String k) async {
  await tester.ensureVisible(key(k));
  await tester.tap(key(k));
  await tester.pumpAndSettle();
}

void main() {
  group('Anzeige je Stufe', () {
    testWidgets('ohne Referenz: Grund statt Zeit, Kopf als allgemeine '
        'Schätzung', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d);
      expect(txt('prediction_subtitle'), contains('unabhängig von einem Ziel'));
      expect(
        txt('prediction_reason'),
        'Nicht bestimmbar: Es ist keine Referenzleistung eingetragen.',
      );
      expect(txt('prediction_reference'), 'Keine Referenz eingetragen.');
      for (var i = 0; i < 4; i++) {
        expect(txt('prediction_value_$i'), 'nicht bestimmbar');
      }
      final all = cardText(tester);
      expect(all, isNot(contains('≈')));
      expect(all, isNot(contains('%')));
      expect(key('prediction_test_hint'), findsNothing);
    });

    testWidgets('VO₂max allein: keine Zeit, nur der Grund', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d, vo2: true);
      expect(txt('prediction_reason'), contains('VO₂max'));
      for (var i = 0; i < 4; i++) {
        expect(txt('prediction_value_$i'), 'nicht bestimmbar');
      }
      expect(cardText(tester), isNot(contains('≈')));
    });

    testWidgets('vorläufig: Zeiten auf die Minute, Stufe mit Grund, Referenz '
        'sichtbar', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      await pumpCard(tester, d);
      expect(txt('prediction_value_0'), '≈ 24 min');
      expect(txt('prediction_value_1'), '≈ 50 min');
      expect(txt('prediction_value_2'), '≈ 1 h 50 min');
      expect(txt('prediction_value_3'), '≈ 3 h 50 min');
      for (var i = 0; i < 4; i++) {
        expect(txt('prediction_level_$i'), startsWith('vorläufig: '));
      }
      expect(txt('prediction_level_1'), contains('regelmäßige Läufe'));
      expect(
        txt('prediction_reference'),
        'Grundlage: Wettkampfzeit, 10,00 km in 50:00, 31. Mai 2026',
      );
      expect(key('prediction_reason'), findsNothing);
    });

    testWidgets('ausreichend: regelmäßig gelaufen, Marathon bleibt vorläufig', (
      tester,
    ) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000);
      await regularRuns(d);
      await pumpCard(tester, d);
      for (var i = 0; i < 3; i++) {
        expect(txt('prediction_level_$i'), startsWith('ausreichend: '));
      }
      expect(txt('prediction_level_1'), contains('längste Einheit'));
      expect(txt('prediction_level_3'), startsWith('vorläufig: '));
    });

    testWidgets('gut: Wettkampfzeit, regelmäßig, lange Einheit; der Marathon '
        'nie über vorläufig', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000);
      await regularRuns(d);
      await seedRun(d.session, _at(5, 9), minutes: 70);
      await pumpCard(tester, d);
      for (var i = 0; i < 3; i++) {
        expect(txt('prediction_level_$i'), startsWith('gut: '));
      }
      expect(txt('prediction_level_3'), startsWith('vorläufig: '));
    });

    testWidgets('Marathon: auch bei bester Datenlage vorläufig, Grund '
        'Marathon', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 21097.5, 6600, daysAgo: 10);
      await regularRuns(d);
      await seedRun(d.session, _at(5, 9), minutes: 130);
      await pumpCard(tester, d);
      expect(txt('prediction_level_2'), startsWith('gut: '));
      expect(
        txt('prediction_level_3'),
        'vorläufig: Der Marathon bleibt immer vorläufig.',
      );
      expect(txt('prediction_value_3'), startsWith('≈ 3 h'));
    });

    testWidgets('Testzeit statt Wettkampf: höchstens ausreichend', (
      tester,
    ) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.test, 10000, 3000);
      await regularRuns(d);
      await seedRun(d.session, _at(5, 9), minutes: 70);
      await pumpCard(tester, d);
      expect(txt('prediction_level_1'), startsWith('ausreichend: '));
      expect(txt('prediction_level_1'), contains('Testzeit'));
    });

    testWidgets('Referenz zu alt: Grund statt Zeit', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 200);
      await pumpCard(tester, d);
      expect(txt('prediction_reason'), contains('zu alt'));
      expect(cardText(tester), isNot(contains('≈')));
      // Die Referenz bleibt sichtbar und löschbar.
      expect(key('prediction_delete'), findsOneWidget);
    });

    testWidgets('Meilen-Einstellung: Distanzen und Referenz in mi', (
      tester,
    ) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      await pumpCard(tester, d, unit: DistanceUnit.miles);
      expect(txt('prediction_label_0'), '5 km (3,11 mi)');
      expect(txt('prediction_label_2'), 'Halbmarathon (13,11 mi)');
      expect(txt('prediction_reference'), contains('6,21 mi'));
    });

    testWidgets('englisch', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      await pumpCard(tester, d, locale: 'en');
      expect(txt('prediction_value_3'), '≈ 3 h 50 min');
      expect(txt('prediction_level_0'), startsWith('provisional: '));
      expect(txt('prediction_reference'), startsWith('Based on: race time'));
    });
  });

  group('Testhinweis', () {
    testWidgets('ohne Referenz, regelmäßig gelaufen: Hinweis', (tester) async {
      final d = await boot(tester);
      for (var i = 1; i <= 12; i++) {
        await seedRun(d.session, _at(2 * i));
      }
      await seedRun(d.session, _at(3, 9), minutes: 31);
      await pumpCard(tester, d);
      expect(txt('prediction_test_hint'), contains('5-km-Test'));
      expect(key('prediction_reason'), findsOneWidget);
    });

    testWidgets('ohne Referenz, zu wenig gelaufen: nur der Grund', (
      tester,
    ) async {
      final d = await boot(tester);
      for (var i = 1; i <= 5; i++) {
        await seedRun(d.session, _at(2 * i));
      }
      await seedRun(d.session, _at(3, 9), minutes: 31);
      await pumpCard(tester, d);
      expect(key('prediction_test_hint'), findsNothing);
      expect(key('prediction_reason'), findsOneWidget);
      // Eintragen bleibt immer möglich.
      expect(key('prediction_add'), findsOneWidget);
    });
  });

  group('Referenz eintragen und löschen', () {
    testWidgets('Testzeit 10 km eintragen, Karte lädt neu, Änderung gemeldet', (
      tester,
    ) async {
      final d = await boot(tester);
      final changes = DataChanges();
      addTearDown(changes.dispose);
      await pumpCard(tester, d, changes: changes);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_kind_test');
      await tapKey(tester, 'prediction_form_distance_tenKilometers');
      await tester.enterText(key('prediction_form_minutes'), '52');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      expect(key('prediction_form'), findsNothing);

      final stored = await _store(d).references();
      expect(stored, hasLength(1));
      final r = stored.single.reference;
      expect(r.kind, ReferenceKind.test);
      expect(r.distanceMeters, 10000);
      expect(r.seconds, 3120);
      expect(changes.revision, 1);
      expect(txt('prediction_reference'), contains('Testzeit, 10,00 km in'));
      expect(txt('prediction_value_1'), '≈ 52 min');
    });

    for (final locale in ['de', 'en']) {
      testWidgets('Tempo außerhalb 2:30 bis 15:00 min/km: Fehler an der Zeit, '
          'nichts gespeichert; Grenze 2:30 gilt ($locale)', (tester) async {
        final d = await boot(tester);
        await pumpCard(tester, d, locale: locale);
        await tapKey(tester, 'prediction_add');
        // Voreinstellung 5 km; 999 h wie im E2E.
        await tester.enterText(key('prediction_form_hours'), '999');
        await tester.pump();
        await tapKey(tester, 'prediction_form_save');
        expect(
          txt('prediction_form_error'),
          locale == 'de'
              ? 'Distanz und Zeit ergeben ein Tempo außerhalb von '
                    '2:30 min/km bis 15:00 min/km. Prüf die Angaben.'
              : 'Distance and time give a pace outside 2:30 min/km to '
                    '15:00 min/km. Please check your entries.',
        );
        // Am Feld: direkt unter den Zeitfeldern, über dem Datum.
        final error = tester.getTopLeft(key('prediction_form_error')).dy;
        expect(
          error,
          greaterThan(tester.getBottomLeft(key('prediction_form_hours')).dy),
        );
        expect(
          error,
          lessThan(tester.getTopLeft(key('prediction_form_date')).dy),
        );
        expect(await _store(d).references(), isEmpty);
        // 5 km in 12:30 = 2:30 min/km: gilt.
        await tester.enterText(key('prediction_form_hours'), '0');
        await tester.enterText(key('prediction_form_minutes'), '12');
        await tester.enterText(key('prediction_form_seconds'), '30');
        await tester.pump();
        await tapKey(tester, 'prediction_form_save');
        expect((await _store(d).references()).single.reference.seconds, 750);
      });
    }

    // PAR-208 in Kilometern: 5 km in 12:30 bzw. 75:00 sind genau 2:30 bzw.
    // 15:00 min/km (Grenzen eingeschlossen), eine Sekunde mehr oder weniger
    // liegt außerhalb.
    for (final (name, minutes, seconds, accepted) in [
      ('schnelle Grenze 12:29', 12, 29, false),
      ('schnelle Grenze 12:30', 12, 30, true),
      ('langsame Grenze 75:00', 75, 0, true),
      ('langsame Grenze 75:01', 75, 1, false),
    ]) {
      testWidgets(
        'km, 5 km, $name: ${accepted ? 'angenommen' : 'abgewiesen'}',
        (tester) async {
          final d = await boot(tester);
          await pumpCard(tester, d);
          await tapKey(tester, 'prediction_add');
          await tester.enterText(key('prediction_form_minutes'), '$minutes');
          await tester.enterText(key('prediction_form_seconds'), '$seconds');
          await tester.pump();
          await tapKey(tester, 'prediction_form_save');
          final stored = await _store(d).references();
          if (accepted) {
            expect(key('prediction_form'), findsNothing);
            expect(stored.single.reference.seconds, minutes * 60 + seconds);
          } else {
            expect(stored, isEmpty);
            expect(
              txt('prediction_form_error'),
              contains('2:30 min/km bis 15:00 min/km'),
            );
          }
        },
      );
    }

    // PAR-208 in Meilen: angezeigt werden die nach innen gerundeten Grenzen
    // 4:02 und 24:08 min/mi (2:30 min/km = 4:01,4 min/mi, 15:00 min/km =
    // 24:08,4 min/mi). Was als Grenze dasteht, wird angenommen; 4:01 min/mi
    // (149,7 s/km) und 24:09 min/mi (900,4 s/km) liegen außerhalb. 2 mi, damit
    // die Mindestdistanz von 3 km erfüllt ist.
    for (final (name, minutes, seconds, accepted) in [
      ('4:01 min/mi', 8, 2, false),
      ('4:02 min/mi', 8, 4, true),
      ('24:08 min/mi', 48, 16, true),
      ('24:09 min/mi', 48, 18, false),
    ]) {
      testWidgets('Meilen, 2 mi, $name: '
          '${accepted ? 'angenommen' : 'abgewiesen'}, Fehler nennt die '
          'angezeigten Grenzen', (tester) async {
        final d = await boot(tester);
        await pumpCard(tester, d, unit: DistanceUnit.miles);
        await tapKey(tester, 'prediction_add');
        await tapKey(tester, 'prediction_form_distance_other');
        await tester.enterText(key('prediction_form_distance_field'), '2');
        await tester.enterText(key('prediction_form_minutes'), '$minutes');
        await tester.enterText(key('prediction_form_seconds'), '$seconds');
        await tester.pump();
        await tapKey(tester, 'prediction_form_save');
        final stored = await _store(d).references();
        if (accepted) {
          expect(key('prediction_form'), findsNothing);
          final r = stored.single.reference;
          expect(r.seconds, minutes * 60 + seconds);
          expect(r.distanceMeters, closeTo(2 * 1609.344, 0.001));
        } else {
          expect(stored, isEmpty);
          expect(
            txt('prediction_form_error'),
            'Distanz und Zeit ergeben ein Tempo außerhalb von '
            '4:02 min/mi bis 24:08 min/mi. Prüf die Angaben.',
          );
        }
      });
    }

    testWidgets('Nach dem Datumsdialog bleibt die Tastatur zu', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      await tester.tap(key('prediction_form_seconds'));
      await tester.enterText(key('prediction_form_seconds'), '5');
      await tester.pumpAndSettle();
      final seconds = find.descendant(
        of: key('prediction_form_seconds'),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(seconds).focusNode.hasFocus, isTrue);
      await tester.ensureVisible(key('prediction_form_date'));
      await tester.tap(key('prediction_form_date'));
      await tester.pumpAndSettle();
      final ok = MaterialLocalizations.of(
        tester.element(find.byType(DatePickerDialog)),
      ).okButtonLabel;
      await tester.tap(find.text(ok));
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(seconds).focusNode.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('freie Distanz in Kilometern mit Komma', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_distance_other');
      await tester.enterText(key('prediction_form_distance_field'), '10,5');
      await tester.enterText(key('prediction_form_hours'), '1');
      await tester.enterText(key('prediction_form_seconds'), '30');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      final r = (await _store(d).references()).single.reference;
      expect(r.kind, ReferenceKind.race);
      expect(r.distanceMeters, 10500);
      expect(r.seconds, 3630);
    });

    testWidgets('freie Distanz in Meilen wird in Meter umgerechnet', (
      tester,
    ) async {
      final d = await boot(tester);
      await pumpCard(tester, d, unit: DistanceUnit.miles);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_distance_other');
      await tester.enterText(key('prediction_form_distance_field'), '6.2');
      await tester.enterText(key('prediction_form_minutes'), '50');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      final r = (await _store(d).references()).single.reference;
      expect(r.distanceMeters, closeTo(6.2 * 1609.344, 0.01));
    });

    testWidgets('ungültig: Fehlertext, nichts gespeichert', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      // Keine Zeit.
      await tapKey(tester, 'prediction_form_save');
      expect(
        txt('prediction_form_error'),
        'Die Zeit muss größer als null sein.',
      );
      // Zu kurze Distanz.
      await tapKey(tester, 'prediction_form_distance_other');
      await tester.enterText(key('prediction_form_distance_field'), '2');
      await tester.enterText(key('prediction_form_minutes'), '10');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      expect(txt('prediction_form_error'), contains('mindestens 3,00 km'));
      // Keine Zahl.
      await tester.enterText(key('prediction_form_distance_field'), 'abc');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      expect(txt('prediction_form_error'), contains('als Zahl'));
      expect(key('prediction_form'), findsOneWidget);
      expect(await _store(d).references(), isEmpty);
      await tapKey(tester, 'prediction_form_cancel');
      expect(await _store(d).references(), isEmpty);
    });

    testWidgets('Löschen nach Rückfrage; Abbrechen löscht nichts', (
      tester,
    ) async {
      final d = await boot(tester);
      final changes = DataChanges();
      addTearDown(changes.dispose);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      await pumpCard(tester, d, changes: changes);
      await tapKey(tester, 'prediction_delete');
      await tapKey(tester, 'prediction_delete_cancel');
      expect(await _store(d).references(), hasLength(1));
      expect(changes.revision, 0);

      await tapKey(tester, 'prediction_delete');
      await tapKey(tester, 'prediction_delete_confirm');
      expect(await _store(d).references(), isEmpty);
      expect(changes.revision, 1);
      expect(txt('prediction_reference'), 'Keine Referenz eingetragen.');
      expect(key('prediction_delete'), findsNothing);
      expect(cardText(tester), isNot(contains('≈')));
    });
  });

  group('Ältere Referenzen', () {
    testWidgets(
      'Liste mit Löschen je Eintrag; Rückfrage nennt die danach geltende',
      (tester) async {
        final d = await boot(tester);
        final oldest = await addRef(
          d,
          ReferenceKind.test,
          5000,
          1500,
          daysAgo: 60,
        );
        final middle = await addRef(
          d,
          ReferenceKind.race,
          10000,
          3300,
          daysAgo: 40,
        );
        final active = await addRef(
          d,
          ReferenceKind.race,
          21097.5,
          7200,
          daysAgo: 10,
        );
        await pumpCard(tester, d);
        expect(txt('prediction_others'), 'Weitere gespeicherte Referenzen: 2');
        expect(key('prediction_other_$middle'), findsOneWidget);
        expect(key('prediction_other_$oldest'), findsOneWidget);
        // Die geltende Referenz steht nicht zusätzlich in der Liste.
        expect(key('prediction_other_$active'), findsNothing);

        // Eine ältere löschen: die geltende bleibt, die Rückfrage nennt sie.
        await tapKey(tester, 'prediction_other_delete_$oldest');
        expect(
          txt('prediction_delete_body'),
          contains('Danach gilt: Wettkampfzeit, 21,10 km'),
        );
        await tapKey(tester, 'prediction_delete_confirm');
        expect(await _store(d).references(), hasLength(2));
        expect(txt('prediction_others'), 'Weitere gespeicherte Referenzen: 1');

        // Die geltende löschen: die Rückfrage nennt die nächstältere.
        await tapKey(tester, 'prediction_delete');
        expect(
          txt('prediction_delete_body'),
          contains('Danach gilt: Wettkampfzeit, 10,00 km'),
        );
        await tapKey(tester, 'prediction_delete_confirm');
        expect(key('prediction_others'), findsNothing);
        expect(txt('prediction_reference'), contains('10,00 km'));

        // Die letzte löschen: kein Verweis auf eine weitere.
        await tapKey(tester, 'prediction_delete');
        expect(txt('prediction_delete_body'), contains('keine Referenz mehr'));
      },
    );
  });

  group('Vorschlag (FR-0131)', () {
    /// Lauf mit RPE 8, gleichmäßig, 20 min bei 3 m/s (3,6 km).
    Future<int> hardRun(Device d, int daysAgo, {int? rpe = 8}) async {
      final id = await seedRun(d.session, _at(daysAgo), minutes: 20);
      if (rpe != null) {
        await d.session.subjective.save(id, RunSubjective(rpe: rpe));
      }
      return id;
    }

    testWidgets(
      'Zweig 1 ohne Referenz: RPE 8 und gleichmäßig wird vorgeschlagen',
      (tester) async {
        final d = await boot(tester);
        await hardRun(d, 3);
        await pumpCard(tester, d);
        expect(key('prediction_suggestion'), findsOneWidget);
        expect(await _store(d).references(), isEmpty);
      },
    );

    testWidgets('ohne RPE oder mit RPE 7 kein Vorschlag', (tester) async {
      final d = await boot(tester);
      await hardRun(d, 3, rpe: null);
      await hardRun(d, 5, rpe: 7);
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
    });

    testWidgets('bestätigter Lauf älter als die Referenz kommt nicht wieder', (
      tester,
    ) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      final id = await hardRun(d, 40);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_suggestion_accept');
      final refs = await _store(d).references();
      expect(refs, hasLength(2));
      expect(refs.first.reference.kind, ReferenceKind.race); // jüngere gilt
      expect(refs.last.reference.runId, '$id');
      expect(key('prediction_suggestion'), findsNothing);
      // Karte neu aufbauen (neuer State, lädt neu): es bleibt dabei, und es
      // entsteht keine Doppelzeile.
      await tester.pumpWidget(const SizedBox());
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
      expect(await _store(d).references(), hasLength(2));
    });

    /// Referenz 10 km in 60:00; ein 20-min-Lauf mit 3,5 m/s (4,2 km) ist per
    /// Riegel schneller als erwartet.
    Future<(Device, int)> withFastRun(
      WidgetTester tester, {
      int daysAgo = 3,
      int refDaysAgo = 20,
    }) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3600, daysAgo: refDaysAgo);
      final id = await seedRun(
        d.session,
        _at(daysAgo),
        minutes: 20,
        speed: 3.5,
      );
      return (d, id);
    }

    testWidgets('wird angezeigt, aber nie von allein übernommen', (
      tester,
    ) async {
      final (d, _) = await withFastRun(tester);
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsOneWidget);
      expect(txt('prediction_suggestion_text'), contains('könnte eine neue'));
      // Auch nach einem erneuten Laden bleibt nur die eingetragene Referenz.
      final refs = await _store(d).references();
      expect(refs, hasLength(1));
      expect(refs.single.reference.kind, ReferenceKind.race);
    });

    testWidgets('bestätigen: bestätigter Lauf mit Lauf-ID, Vorschlag weg', (
      tester,
    ) async {
      final (d, id) = await withFastRun(tester);
      final changes = DataChanges();
      addTearDown(changes.dispose);
      await pumpCard(tester, d, changes: changes);
      await tapKey(tester, 'prediction_suggestion_accept');
      final active = (await _store(d).references()).first.reference;
      expect(active.kind, ReferenceKind.confirmedRun);
      expect(active.runId, '$id');
      expect(active.distanceMeters, closeTo(4200, 60));
      expect(active.seconds, closeTo(1200, 5));
      expect(changes.revision, 1);
      expect(key('prediction_suggestion'), findsNothing);
      expect(txt('prediction_reference'), contains('bestätigter Lauf'));
      // Ein bestätigter Lauf als Referenz: höchstens vorläufig.
      expect(txt('prediction_level_1'), startsWith('vorläufig: '));
    });

    testWidgets('ablehnen: keine Referenz, derselbe Lauf kommt nicht wieder', (
      tester,
    ) async {
      final (d, id) = await withFastRun(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_suggestion_reject');
      expect(key('prediction_suggestion'), findsNothing);
      expect(await _store(d).rejectedSuggestions(), {id});
      expect(await _store(d).references(), hasLength(1));
      // Neu aufgebaut: weiter kein Vorschlag.
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
    });

    testWidgets('Referenz aus bestätigtem Lauf löschen: der Lauf wird nicht '
        'wieder vorgeschlagen', (tester) async {
      final (d, id) = await withFastRun(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_suggestion_accept');
      final stored = (await _store(d).references()).first;
      expect(stored.reference.runId, '$id');
      await _store(d).deleteReference(stored.id);
      expect(await _store(d).references(), hasLength(1)); // Altbestand bleibt
      await tester.pumpWidget(const SizedBox());
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
    });

    testWidgets('Zweig 2: bestätigter Lauf kommt nach neuerem Wettkampf am '
        'selben Tag nicht wieder', (tester) async {
      final (d, id) = await withFastRun(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_suggestion_accept');
      expect((await _store(d).references()).first.reference.runId, '$id');
      // Wettkampf am selben Tag wie der Lauf, später angelegt: er gilt jetzt.
      // Der Lauf schlägt ihn per Riegel (10 km in 60:00), wäre also ohne die
      // Sperre für gespeicherte Läufe wieder ein Vorschlag (Zweig 2).
      await addRef(d, ReferenceKind.race, 10000, 3600, daysAgo: 3);
      expect(
        (await _store(d).references()).first.reference.kind,
        ReferenceKind.race,
      );
      // Karte neu aufbauen, damit sie wirklich neu lädt.
      await tester.pumpWidget(const SizedBox());
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
    });

    testWidgets('Doppeltippen: die zweite Änderung wird abgewiesen, solange '
        'die erste läuft', (tester) async {
      final (d, _) = await withFastRun(tester);
      final c = PredictionController(
        session: d.session,
        clock: d.clock,
        hasVo2maxEstimate: false,
      );
      addTearDown(c.dispose);
      await tester.pumpAndSettle();
      final s = c.state.suggestion!;
      final results = await Future.wait([
        c.acceptSuggestion(s),
        c.acceptSuggestion(s),
      ]);
      expect(results, [true, false]);
      expect(await _store(d).references(), hasLength(2)); // Wettkampf + Lauf
      // Danach ist die nächste Änderung wieder möglich.
      expect(await c.deleteActive(), isTrue);
    });

    testWidgets('nach einer fehlschlagenden Aktion wird die nächste '
        'Änderung wieder angenommen', (tester) async {
      final (d, _) = await withFastRun(tester);
      final c = PredictionController(
        session: d.session,
        clock: d.clock,
        hasVo2maxEstimate: false,
      );
      addTearDown(c.dispose);
      await tester.pumpAndSettle();
      expect(await c.deleteReference(9999), isFalse); // unbekannte Kennung
      expect(c.busy, isFalse);
      expect(await c.deleteActive(), isTrue);
    });

    testWidgets('die Sperre hält bis das Neuladen fertig ist', (tester) async {
      final (d, _) = await withFastRun(tester);
      final g = _GatedSession(d.session);
      final c = PredictionController(
        session: g,
        clock: d.clock,
        hasVo2maxEstimate: false,
      );
      addTearDown(c.dispose);
      await tester.pumpAndSettle();
      final s = c.state.suggestion!;
      g.prediction.holdReload = Completer<void>();
      final first = c.rejectSuggestion(s);
      await tester.pump();
      // Gespeichert, das Neuladen hängt: noch gesperrt, alter Vorschlag da.
      expect(c.busy, isTrue);
      expect(c.state.suggestion, isNotNull);
      expect(await c.rejectSuggestion(s), isFalse);
      g.prediction.holdReload!.complete();
      expect(await first, isTrue);
      expect(c.busy, isFalse);
      expect(c.state.suggestion, isNull);
      expect(await _store(d).rejectedSuggestions(), hasLength(1));
    });

    testWidgets('importierte Referenz außerhalb der Tempospanne: sichtbar '
        'als ungültig, die Prognose beruht auf der gültigen', (tester) async {
      final d = await boot(tester);
      await regularRuns(d);
      await addRef(d, ReferenceKind.race, 10000, 3000);
      final g = _GatedSession(d.session);
      final n = d.clock.now().toLocal();
      g.prediction.imported = [
        StoredReference(
          id: 999,
          reference: ReferencePerformance(
            kind: ReferenceKind.race,
            distanceMeters: 5000,
            seconds: 999 * 3600,
            date: DateTime(n.year, n.month, n.day - 2),
            createdAt: d.clock.now(),
          ),
        ),
      ];
      await pumpCard(tester, d, session: g);
      // Grundlage ist die gültige (10 km in 50:00), nicht die jüngere.
      expect(txt('prediction_reference'), contains('10,00 km in'));
      expect(txt('prediction_other_999'), contains('ungültig'));
      expect(txt('prediction_other_999'), contains('5,00 km'));
      // Grund wie K49: Tempo außerhalb der Spanne.
      expect(
        txt('prediction_other_999'),
        contains('(Tempo außerhalb von 2:30 min/km bis 15:00 min/km)'),
      );
      expect(key('prediction_other_delete_999'), findsOneWidget);
      expect(txt('prediction_value_1'), startsWith('≈'));
    });

    testWidgets('gemischte Referenzen: die gültige ist die Grundlage oben, '
        'die Zeile „ungültig“ steht unter „Weitere“, jüngste zuerst', (
      tester,
    ) async {
      final d = await boot(tester);
      await regularRuns(d);
      await addRef(d, ReferenceKind.race, 10000, 3000); // gilt, vor 20 Tagen
      final older = await addRef(
        d,
        ReferenceKind.test,
        5000,
        1500,
        daysAgo: 40,
      );
      final g = _GatedSession(d.session);
      final n = d.clock.now().toLocal();
      g.prediction.imported = [
        StoredReference(
          id: 999,
          reference: ReferencePerformance(
            kind: ReferenceKind.race,
            distanceMeters: 5000,
            seconds: 999 * 3600,
            date: DateTime(n.year, n.month, n.day - 2),
            createdAt: d.clock.now(),
          ),
        ),
      ];
      await pumpCard(tester, d, session: g);
      expect(txt('prediction_reference'), contains('10,00 km in'));
      expect(txt('prediction_reference'), isNot(contains('ungültig')));
      expect(txt('prediction_others'), 'Weitere gespeicherte Referenzen: 2');
      expect(txt('prediction_other_999'), contains('ungültig'));
      expect(txt('prediction_other_$older'), isNot(contains('ungültig')));
      expect(txt('prediction_other_$older'), contains('Testzeit, 5,00 km'));
      double top(String k) => tester.getTopLeft(key(k)).dy;
      // Reihenfolge von oben: Grundlage, Zeiten, Knöpfe, „Weitere“, dann die
      // ungültige (jüngere) vor der älteren gültigen.
      expect(top('prediction_reference'), lessThan(top('prediction_value_1')));
      expect(top('prediction_value_1'), lessThan(top('prediction_add')));
      expect(top('prediction_add'), lessThan(top('prediction_others')));
      expect(top('prediction_others'), lessThan(top('prediction_other_999')));
      expect(
        top('prediction_other_999'),
        lessThan(top('prediction_other_$older')),
      );
      // Die Zeitzeilen beruhen auf der gültigen Referenz.
      expect(txt('prediction_value_1'), startsWith('≈'));
    });

    for (final (name, meters, seconds, cause) in [
      ('zu kurz', 2000.0, 600.0, 'Distanz unter 3,00 km'),
      ('Zeit null', 5000.0, 0.0, 'Zeit nicht größer als null'),
      (
        'Tempo außerhalb',
        5000.0,
        999 * 3600.0,
        'Tempo außerhalb von 2:30 min/km bis 15:00 min/km',
      ),
    ]) {
      testWidgets('nur unbrauchbare Referenz ($name): „Referenz ungültig“ mit '
          'Grund statt „keine Referenz“ (K49)', (tester) async {
        final d = await boot(tester);
        await regularRuns(d);
        final g = _GatedSession(d.session);
        final n = d.clock.now().toLocal();
        g.prediction.imported = [
          StoredReference(
            id: 998,
            reference: ReferencePerformance(
              kind: ReferenceKind.race,
              distanceMeters: meters,
              seconds: seconds,
              date: DateTime(n.year, n.month, n.day - 2),
              createdAt: d.clock.now(),
            ),
          ),
        ];
        await pumpCard(tester, d, session: g);
        expect(
          txt('prediction_reason'),
          'Nicht bestimmbar: Die Referenz ist ungültig ($cause).',
        );
        expect(txt('prediction_reason'), isNot(contains('keine Referenz')));
        expect(txt('prediction_other_998'), contains('ungültig ($cause'));
        expect(key('prediction_delete'), findsNothing);
        // Kein Widerspruch: weder „Keine Referenz“ noch „Weitere: 1“.
        expect(key('prediction_reference'), findsNothing);
        expect(find.text('Keine Referenz eingetragen.'), findsNothing);
        expect(key('prediction_others'), findsNothing);
      });
    }

    testWidgets('zwei unbrauchbare Referenzen: die jüngste als Zeile, '
        '„Weitere“ zählt nur die andere', (tester) async {
      final d = await boot(tester);
      await regularRuns(d);
      final g = _GatedSession(d.session);
      final n = d.clock.now().toLocal();
      StoredReference bad(int id, int daysAgo) => StoredReference(
        id: id,
        reference: ReferencePerformance(
          kind: ReferenceKind.race,
          distanceMeters: 5000,
          seconds: 999 * 3600,
          date: DateTime(n.year, n.month, n.day - daysAgo),
          createdAt: d.clock.now(),
        ),
      );
      g.prediction.imported = [bad(997, 2), bad(996, 5)];
      await pumpCard(tester, d, session: g);
      expect(key('prediction_reference'), findsNothing);
      expect(key('prediction_other_997'), findsOneWidget);
      expect(key('prediction_other_996'), findsOneWidget);
      expect(txt('prediction_others'), 'Weitere gespeicherte Referenzen: 1');
    });

    testWidgets('Vorschlag beruht auf der geltenden Referenz, nicht auf einer '
        'jüngeren unbrauchbaren', (tester) async {
      // Gültig: 10 km in 60:00 vor 20 Tagen; schneller Lauf vor 3 Tagen.
      final (d, _) = await withFastRun(tester);
      final g = _GatedSession(d.session);
      final n = d.clock.now().toLocal();
      // Jünger als der Lauf, aber zu schnell (2:24 min/km): gilt nicht. Wäre
      // sie die Grundlage, fiele der Vorschlag weg (Lauf vor ihrem Datum).
      g.prediction.imported = [
        StoredReference(
          id: 997,
          reference: ReferencePerformance(
            kind: ReferenceKind.race,
            distanceMeters: 5000,
            seconds: 720,
            date: DateTime(n.year, n.month, n.day - 1),
            createdAt: d.clock.now(),
          ),
        ),
      ];
      await pumpCard(tester, d, session: g);
      expect(key('prediction_suggestion'), findsOneWidget);
      expect(txt('prediction_reference'), contains('10,00 km in'));
    });

    testWidgets('Knöpfe sind während einer Änderung gesperrt, kein '
        'falscher Hinweis', (tester) async {
      final (d, _) = await withFastRun(tester);
      final g = _GatedSession(d.session);
      await pumpCard(tester, d, session: g);
      expect(_enabled('prediction_suggestion_accept'), isTrue);
      g.prediction.holdReject = Completer<void>();
      await tester.ensureVisible(key('prediction_suggestion_reject'));
      await tester.tap(key('prediction_suggestion_reject'));
      await tester.pump();
      for (final k in [
        'prediction_suggestion_accept',
        'prediction_suggestion_reject',
        'prediction_add',
        'prediction_delete',
      ]) {
        expect(_enabled(k), isFalse, reason: k);
      }
      // Ein Tippen auf den gesperrten Knopf tut nichts und warnt nicht.
      await tester.tap(
        key('prediction_suggestion_accept'),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      g.prediction.holdReject!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(key('prediction_suggestion'), findsNothing);
      expect(_enabled('prediction_add'), isTrue);
      expect(await _store(d).references(), hasLength(1)); // nicht übernommen
    });

    testWidgets('Lauf älter als 182 Tage wird nicht mehr vorgeschlagen', (
      tester,
    ) async {
      final (d, _) = await withFastRun(tester, daysAgo: 200, refDaysAgo: 250);
      await pumpCard(tester, d);
      expect(key('prediction_suggestion'), findsNothing);
    });
  });

  group('Erklärung (FR-0053)', () {
    testWidgets('Zeitpunkt, Zeitraum, Messungen, Quellen, Methode, Version, '
        'Stufe', (tester) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3000, daysAgo: 10);
      await regularRuns(d, weeks: 2);
      await pumpCard(tester, d, vo2: true);
      await tapKey(tester, 'prediction_explain');
      expect(key('prediction_explain_dialog'), findsOneWidget);
      expect(txt('prediction_explain_calculated'), contains('2026'));
      expect(
        txt('prediction_explain_period'),
        '31. Mai 2026 bis 10. Juni 2026',
      );
      expect(txt('prediction_explain_count'), '5');
      expect(
        txt('prediction_explain_sources'),
        'Eingetragene Zeit, Laufverlauf der letzten Wochen, '
        'VO₂max-Schätzung (nur Hinweis, keine Zeit)',
      );
      expect(txt('prediction_explain_method'), 'riegel-prediction, Version 1');
      expect(txt('prediction_explain_level'), 'vorläufig');
      await tapKey(tester, 'prediction_explain_close');
      expect(key('prediction_explain_dialog'), findsNothing);
    });
  });

  group('Aus einem Lauf übernehmen (FR-0129)', () {
    /// Lauf vor [daysAgo] Tagen; 24 min bei 3,5 m/s sind etwa 5 km.
    Future<int> run(
      Device d,
      int daysAgo, {
      int minutes = 24,
      double speed = 3.5,
      int? rpe,
    }) async {
      final id = await seedRun(
        d.session,
        _at(daysAgo),
        minutes: minutes,
        speed: speed,
      );
      if (rpe != null) {
        await d.session.subjective.save(id, RunSubjective(rpe: rpe));
      }
      return id;
    }

    testWidgets('„Referenz eintragen“ bietet den Weg an', (tester) async {
      final d = await boot(tester);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      expect(key('prediction_form_from_run'), findsOneWidget);
    });

    testWidgets('RPE 9, 5 km vor 10 Tagen: bestätigter Lauf mit Lauf-ID, '
        'Karte nennt ihn, Änderung gemeldet, Vorschlag weg', (tester) async {
      final d = await boot(tester);
      final id = await run(d, 10, rpe: 9);
      final changes = DataChanges();
      addTearDown(changes.dispose);
      await pumpCard(tester, d, changes: changes);
      // Derselbe Lauf ist vorher Vorschlag (PAR-185 Zweig 1).
      expect(key('prediction_suggestion'), findsOneWidget);

      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      expect(key('reference_run_loose'), findsNothing);
      await tapKey(tester, 'reference_run_0');
      expect(key('reference_run_loose'), findsNothing);
      expect(key('prediction_form'), findsNothing);

      final refs = await _store(d).references();
      expect(refs, hasLength(1));
      final r = refs.single.reference;
      expect(r.kind, ReferenceKind.confirmedRun);
      expect(r.runId, '$id');
      expect(r.distanceMeters, closeTo(5040, 60));
      expect(r.seconds, closeTo(24 * 60, 5));
      expect(r.date, calendarDay(_at(10), d.clock));
      expect(changes.revision, 1);
      expect(txt('prediction_reference'), contains('bestätigter Lauf'));
      expect(txt('prediction_reference'), contains('5,0'));
      expect(key('prediction_suggestion'), findsNothing);
    });

    testWidgets('Liste: nur ab 3 km der letzten 12 Wochen, neueste zuerst; '
        '2999 m und 85 Tage fehlen', (tester) async {
      final d = await boot(tester);
      await run(d, 85, rpe: 9);
      await run(d, 84, minutes: 30, rpe: 8);
      // 10 min bei knapp 5 m/s: knapp unter 3 km.
      await run(d, 2, minutes: 10, speed: 2999 / 600, rpe: 9);
      await run(d, 5, minutes: 20, rpe: 7);
      final overview = await PredictionRunReader(
        session: d.session,
        clock: d.clock,
      ).load(withPaceSamples: false);
      final short = overview.firstWhere(
        (r) => r.date == calendarDay(_at(2), d.clock),
      );
      expect(short.distanceMeters, lessThan(3000));
      expect(short.distanceMeters, greaterThan(2900));

      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      expect(key('reference_run_0'), findsOneWidget);
      expect(key('reference_run_1'), findsOneWidget);
      expect(key('reference_run_2'), findsNothing);
      expect(txt('reference_run_0_rpe'), contains('7'));
      expect(txt('reference_run_1_rpe'), contains('8'));
    });

    testWidgets('RPE 5: Hinweis; Abbrechen speichert nichts, Trotzdem '
        'übernehmen speichert', (tester) async {
      final d = await boot(tester);
      final id = await run(d, 10, rpe: 5);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      await tapKey(tester, 'reference_run_0');
      expect(key('reference_run_loose'), findsOneWidget);
      await tapKey(tester, 'reference_run_loose_cancel');
      await tapKey(tester, 'reference_run_cancel');
      await tapKey(tester, 'prediction_form_cancel');
      expect(await _store(d).references(), isEmpty);
      expect(key('prediction_form'), findsNothing);

      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      await tapKey(tester, 'reference_run_0');
      await tapKey(tester, 'reference_run_loose_confirm');
      final refs = await _store(d).references();
      expect(refs, hasLength(1));
      expect(refs.single.reference.kind, ReferenceKind.confirmedRun);
      expect(refs.single.reference.runId, '$id');
      expect(txt('prediction_reference'), contains('bestätigter Lauf'));
    });

    testWidgets('ohne Läufe ab 3 km: leere Liste mit Text', (tester) async {
      final d = await boot(tester);
      await run(d, 2, minutes: 10, rpe: 9);
      await pumpCard(tester, d);
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      expect(key('reference_run_empty'), findsOneWidget);
      expect(key('reference_run_0'), findsNothing);
    });

    testWidgets('Lauf-Übersicht nicht lesbar: Fehlertext ohne Inhalt des '
        'Fehlers, nichts gespeichert', (tester) async {
      final d = await boot(tester);
      await run(d, 10, rpe: 9);
      final gated = _GatedSession(d.session);
      await pumpCard(tester, d, session: gated);
      gated.failRuns = true;
      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_from_run');
      expect(key('reference_run_failed'), findsOneWidget);
      expect(key('reference_run_0'), findsNothing);
      expect(find.textContaining('Geheimnis'), findsNothing);
      expect(find.textContaining('4:48'), findsNothing);
      await tapKey(tester, 'reference_run_cancel');
      await tapKey(tester, 'prediction_form_cancel');
      expect(await _store(d).references(), isEmpty);
    });

    for (final locale in ['de', 'en']) {
      testWidgets('$locale, Schrift 2, 320 px: Formular mit Knopf und Liste '
          'ohne Überlauf', (tester) async {
        final d = await boot(tester);
        await run(d, 10, rpe: 9);
        await run(d, 20, rpe: 5);
        await pumpCard(tester, d, locale: locale, width: 320, scale: 2);
        await tapKey(tester, 'prediction_add');
        expect(key('prediction_form_from_run'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tapKey(tester, 'prediction_form_from_run');
        expect(key('reference_run_0'), findsOneWidget);
        await tester.ensureVisible(key('reference_run_1'));
        await tester.pumpAndSettle();
        expect(key('reference_run_1'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tapKey(tester, 'reference_run_1');
        expect(key('reference_run_loose'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Layout', () {
    for (final (width, scale, brightness) in [
      (320.0, 1.3, Brightness.light),
      (320.0, 1.3, Brightness.dark),
      (411.0, 1.0, Brightness.dark),
    ]) {
      testWidgets('Breite $width, Schrift $scale, $brightness: kein Überlauf, '
          '48 dp', (tester) async {
        final d = await boot(tester);
        await addRef(d, ReferenceKind.race, 10000, 3600);
        await seedRun(d.session, _at(3), minutes: 20, speed: 3.5);
        await pumpCard(
          tester,
          d,
          width: width,
          scale: scale,
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
        for (final k in [
          'prediction_add',
          'prediction_delete',
          'prediction_explain',
          'prediction_suggestion_accept',
          'prediction_suggestion_reject',
        ]) {
          expect(
            tester.getSize(key(k)).height,
            greaterThanOrEqualTo(48),
            reason: k,
          );
        }
        // Formular und Erklärung ebenfalls.
        await tapKey(tester, 'prediction_add');
        await tapKey(tester, 'prediction_form_distance_other');
        await tapKey(tester, 'prediction_form_save');
        expect(tester.takeException(), isNull);
        await tapKey(tester, 'prediction_form_cancel');
        await tapKey(tester, 'prediction_explain');
        expect(tester.takeException(), isNull);
        await tapKey(tester, 'prediction_explain_close');
        // Nicht bestimmbar (ohne Referenz) ebenfalls.
        await tapKey(tester, 'prediction_delete');
        await tapKey(tester, 'prediction_delete_confirm');
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Kontrast der Kartenknöpfe', () {
    double lum(Color c) {
      double f(double v) =>
          v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) * 1.0;
      return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
    }

    double ratio(Color a, Color b) {
      final l1 = lum(a), l2 = lum(b);
      return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
    }

    for (final brightness in Brightness.values) {
      testWidgets('$brightness: Vordergrund gegen Kartenfläche >= 4,5:1', (
        tester,
      ) async {
        final d = await boot(tester);
        await addRef(d, ReferenceKind.race, 10000, 3600);
        await seedRun(d.session, _at(3), minutes: 20, speed: 3.5);
        await pumpCard(tester, d, brightness: brightness);
        final c = RamuriColors.of(tester.element(find.byType(PredictionCard)));
        for (final k in [
          'prediction_add',
          'prediction_delete',
          'prediction_explain',
          'prediction_suggestion_accept',
          'prediction_suggestion_reject',
        ]) {
          final text = find.descendant(of: key(k), matching: find.byType(Text));
          final fg = DefaultTextStyle.of(tester.element(text.first))
              .style
              .color!;
          expect(ratio(fg, c.surface), greaterThanOrEqualTo(4.5), reason: k);
        }
      });
    }
  });

  group('Fortschritt', () {
    testWidgets('genau eine Karte, zwischen VO₂max und Effizienz; Eintragen '
        'baut die Seite neu auf', (tester) async {
      final d = await boot(tester);
      await seedRun(d.session, _at(2));
      await openStats(d, tester);
      expect(key('prediction_card'), findsOneWidget);
      final vo2 = tester.getTopLeft(find.byType(Vo2ProgressCard)).dy;
      final pred = tester.getTopLeft(key('prediction_card')).dy;
      final eff = tester.getTopLeft(find.byType(EfficiencyCard)).dy;
      expect(vo2, lessThan(pred));
      expect(pred, lessThan(eff));
      expect(find.byType(AppShell), findsOneWidget);

      await tapKey(tester, 'prediction_add');
      await tapKey(tester, 'prediction_form_distance_tenKilometers');
      await tester.enterText(key('prediction_form_minutes'), '50');
      await tester.pump();
      await tapKey(tester, 'prediction_form_save');
      expect(txt('prediction_value_1'), '≈ 50 min');
      expect(key('prediction_card'), findsOneWidget);
    });
  });

  group('Ladezeit', () {
    testWidgets('100 Läufe der letzten 182 Tage (inline, Fake-Speicher)', (
      tester,
    ) async {
      final d = await boot(tester);
      await addRef(d, ReferenceKind.race, 10000, 3600, daysAgo: 30);
      await tester.runAsync(() async {
        for (var i = 0; i < 100; i++) {
          final id = await seedRun(
            d.session,
            _at(1 + (i * 175) ~/ 100),
            minutes: 20,
            speed: 3.5,
          );
          // Ungünstigster Fall: alle Läufe mit RPE 8, jeder wird abgespielt.
          await d.session.subjective.save(id, RunSubjective(rpe: 8));
        }
        final sw = Stopwatch()..start();
        final c = PredictionController(
          session: d.session,
          clock: d.clock,
          hasVo2maxEstimate: false,
        );
        while (c.state.phase == PredictionPhase.loading) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        sw.stop();
        // ignore: avoid_print
        print('LADEZEIT 100 Läufe: ${sw.elapsedMilliseconds} ms');
        expect(c.state.phase, PredictionPhase.ready);
        expect(sw.elapsed, lessThan(const Duration(seconds: 60)));
        c.dispose();
      });
    });
  });
}
