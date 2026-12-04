// E2E: Training nachtragen aus dem Verlauf mit den Kraftarten (FR-0199,
// DEC-0077, PAR-238). Verlauf -> "Training nachtragen" -> "Kraft Beine/Huefte",
// Stufe "hart", 50 min, RPE 6 -> Speichern; die Zeile zeigt "Kraft
// Beine/Huefte · hart". Aendern auf "leicht", dann auf "Kraft
// Oberkoerper/Rumpf" (die Stufe verschwindet), dann Loeschen mit Rueckfrage.
// Synthetische Daten, Ausgabe nur Schritte und Zaehler. Laeuft in der Sammlung
// (all_test.dart); der Nachtrag ist am Ende wieder geloescht.
import 'package:core/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:running_app/features/summary/subjective_section.dart';
import 'package:running_app/l10n/app_localizations.dart';

import 'support/e2e_support.dart';

bool _selected(WidgetTester t, String key) =>
    t.widget<SubjectiveChoice>(find.byKey(Key(key))).selected;

/// Nachtraege, die dieser Test nicht vorgefunden hat.
Future<List<StoredManualTraining>> _new(
  WidgetTester t,
  StorageSession s,
  Set<int> before,
) async => [
  for (final m in (await t.runAsync(() => s.manualTrainings.list()))!)
    if (!before.contains(m.id)) m,
];

/// Zeile [id] im Verlauf sichtbar machen (die Liste baut lazy). Der Titel
/// `history_title` steht selbst in der Liste und faellt nach dem Scrollen aus
/// dem Baum; darum nur beim ersten Mal ([opened]) auf ihn warten.
Future<void> _showRow(WidgetTester t, int id, {bool opened = false}) async {
  if (opened) {
    await waitFor(t, () => has('history_title'), 'Verlauf (history_title)');
  }
  final row = find.byKey(Key('manual_training_$id'));
  if (row.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      row,
      300,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await waitFor(t, () => has('manual_kind_$id'), 'Zeile manual_kind_$id');
}

/// Texte in der Sprache der App (Geraetesprache des Emulators).
AppLocalizations _l10n(WidgetTester t, int id) =>
    AppLocalizations.of(t.element(find.byKey(Key('manual_kind_$id'))));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Nachtrag Kraft Beine/Hüfte anlegen, ändern, löschen', (t) async {
    step('MANUAL start');
    final w = buildWorld();
    await startApp(t, w);
    await setupIfShown(t);
    final s = await session(t, w);
    final before = {
      for (final m in (await t.runAsync(() => s.manualTrainings.list()))!) m.id,
    };
    log('MANUAL vorher Nachtraege=${before.length}');

    step('MANUAL anlegen');
    await tapKey(t, 'home_history');
    await waitFor(t, () => has('manual_add'), 'Verlauf mit manual_add');
    await tapKey(t, 'manual_add');
    await waitFor(t, () => has('manual_kind_strength_legs'), 'Nachtrag offen');
    expect(has('manual_leg_level'), isFalse, reason: 'Vorgabe Lauf ohne Stufe');
    await tapKey(t, 'manual_kind_strength_legs');
    await waitFor(t, () => has('manual_leg_level_hard'), 'Stufe sichtbar');
    expect(_selected(t, 'manual_leg_level_moderate'), isTrue);
    await tapKey(t, 'manual_leg_level_hard');
    await waitFor(
      t,
      () => _selected(t, 'manual_leg_level_hard'),
      'Stufe hart gewaehlt',
    );
    final minutes = find.byKey(const Key('manual_minutes'));
    await t.ensureVisible(minutes);
    await t.enterText(minutes, '50');
    FocusManager.instance.primaryFocus?.unfocus();
    await waitKeyboardClosed(t, 'manual_rpe_6');
    await tapKey(t, 'manual_rpe_6');
    await waitFor(t, () => _selected(t, 'manual_rpe_6'), 'RPE 6 gewaehlt');
    await tapKey(t, 'manual_save');
    await waitFor(t, () => !has('manual_save'), 'Nachtrag gespeichert');

    var added = await _new(t, s, before);
    expect(added, hasLength(1));
    final id = added.single.id;
    expect(added.single.training.kind, ManualTrainingKind.strengthLegs);
    expect(added.single.training.legLevel, LegTrainingLevel.hard);
    expect(added.single.training.duration, const Duration(minutes: 50));
    expect(added.single.training.rpe, 6);
    await _showRow(t, id, opened: true);
    final l = _l10n(t, id);
    String legs(String level) =>
        l.manualRowKindLevel(l.manualKindStrengthLegs, level);
    // Deutsch: „Kraft Beine/Hüfte · hart“.
    expect(txt('manual_kind_$id'), legs(l.manualLegLevelHard));

    step('MANUAL leicht');
    await tapKey(t, 'manual_training_$id');
    await waitFor(t, () => has('manual_leg_level_light'), 'Aendern offen');
    expect(_selected(t, 'manual_kind_strength_legs'), isTrue);
    expect(_selected(t, 'manual_leg_level_hard'), isTrue);
    await tapKey(t, 'manual_leg_level_light');
    await waitFor(
      t,
      () => _selected(t, 'manual_leg_level_light'),
      'Stufe leicht gewaehlt',
    );
    await tapKey(t, 'manual_save');
    await waitFor(t, () => !has('manual_save'), 'Aenderung gespeichert');
    await _showRow(t, id);
    await waitFor(
      t,
      () => txt('manual_kind_$id') == legs(l.manualLegLevelLight),
      'Zeile mit Stufe leicht',
    );
    added = await _new(t, s, before);
    expect(added.single.training.legLevel, LegTrainingLevel.light);

    step('MANUAL oberkoerper');
    await tapKey(t, 'manual_training_$id');
    await waitFor(t, () => has('manual_leg_level'), 'Aendern offen');
    await tapKey(t, 'manual_kind_strength_upper');
    await waitFor(t, () => !has('manual_leg_level'), 'Stufe verschwindet');
    await tapKey(t, 'manual_save');
    await waitFor(t, () => !has('manual_save'), 'Aenderung gespeichert');
    await _showRow(t, id);
    await waitFor(
      t,
      () => txt('manual_kind_$id') == l.manualKindStrengthUpper,
      'Zeile Kraft Oberkoerper/Rumpf',
    );
    added = await _new(t, s, before);
    expect(added.single.training.kind, ManualTrainingKind.strengthUpper);
    expect(added.single.training.legLevel, isNull);

    step('MANUAL loeschen');
    await tapKey(t, 'manual_delete_$id');
    await waitFor(t, () => has('manual_delete_confirm'), 'Rueckfrage');
    await tapDialog(t, 'manual_delete_confirm');
    await waitFor(t, () => !has('manual_training_$id'), 'Zeile entfernt');
    expect(await _new(t, s, before), isEmpty);
    log('MANUAL fertig');
  });
}
