import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ramuri_buttons.dart';
import '../storage/deletion.dart';
import 'run_controller.dart';

/// Nach dem Beenden eines Laufs unter einer Minute Gesamtzeit (PAR-255,
/// FR-0028): fragt, ob er gelöscht werden soll, und löscht ihn auf „Ja“ wie
/// das Löschen aus der Historie (SEC-0004), nach der Berechnung der Werte.
/// Die Frage schließt nicht durch Tippen daneben; Zurück gilt als „Nein“.
///
/// Ergebnis `true`, wenn der Lauf gelöscht ist (auch ohne sicheres
/// Bereinigen); dann schließt der Aufrufer ohne Zusammenfassung. Bei „Nein“
/// oder gescheitertem Löschen `false`: die Zusammenfassung bleibt.
Future<bool> askDeleteShortRun(
  NavigatorState navigator,
  ScaffoldMessengerState messenger,
  RunController controller, {
  Future<void> Function(int runId)? onDeleted,
  FileHandoff? exports,
}) async {
  final id = controller.runId;
  final total = controller.snapshot.totalTime;
  // Gelöscht wird nur eingereiht hinter die Berechnung nach dem Lauf
  // ([RunController.serialize]; in der App immer gesetzt).
  final serialize = controller.serialize;
  if (id == null ||
      serialize == null ||
      total == null ||
      controller.phase != RecordingPhase.finished ||
      !isShortRun(total) ||
      !navigator.mounted) {
    return false;
  }
  final texts = AppLocalizations.of(navigator.context);
  // Die Zusammenfassung baut erst nach der Antwort auf (sie fragt sonst
  // womöglich schon selbst, etwa nach der Karte).
  controller.summaryHeld = true;
  final delete = await showDialog<bool>(
    context: navigator.context,
    barrierDismissible: false,
    builder: (context) {
      final l10n = AppLocalizations.of(context);
      return AlertDialog(
        key: const Key('short_run_dialog'),
        title: Text(l10n.shortRunTitle),
        content: Text(l10n.shortRunBody),
        actions: [
          TextButton(
            key: const Key('short_run_keep'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.shortRunKeep),
          ),
          FilledButton(
            key: const Key('short_run_delete'),
            style: ramuriDangerFilledStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.shortRunDelete),
          ),
        ],
      );
    },
  );
  if (delete != true) {
    controller.summaryHeld = false;
    return false;
  }
  // Erst die Werte des Laufs fertig rechnen, dann löschen: sonst schriebe die
  // Berechnung nach dem Löschen Werte zu einem Lauf, den es nicht mehr gibt.
  // [serialize] reiht das Löschen hinter sie ein. Bis es durch ist, bleibt
  // die Seite stehen.
  controller.deletingShortRun = true;
  var deleted = false;
  try {
    final result = await runDeletion(
      () => deleteRunAndRefresh(
        controller.storage,
        controller.clock,
        id,
        serialize: serialize,
        algorithms: controller.algorithms,
        onDeleted: onDeleted,
        exports: exports,
        offload: controller.offload,
      ),
    );
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (result) {
          DeletionResult.deleted => texts.deleteDone,
          DeletionResult.deletedNotErased => texts.deleteNotErased,
          _ => texts.deleteFailed,
        }),
      ),
    );
    deleted =
        result == DeletionResult.deleted ||
        result == DeletionResult.deletedNotErased;
  } finally {
    // Nicht gelöscht, auch bei einem unerwarteten Fehler: Seite wieder frei.
    if (!deleted) {
      controller
        ..deletingShortRun = false
        ..summaryHeld = false;
    }
  }
  return deleted;
}
