import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import 'plan_controller.dart';

/// „Beschwerden melden“ (FR-0203): Rückfrage, dann [PlanController.reportWarning].
/// Abbrechen ändert nichts. Ein Ablauf für die Plan-Seite und „Heute“
/// (Weg unter der Morgenfrage „Beine“, FR-0225). [busy] meldet, solange das
/// Melden läuft (nicht während der Rückfrage). Rückgabe: `true`, wenn
/// bestätigt wurde.
Future<bool> confirmAndReportWarning(
  BuildContext context, {
  required PlanController controller,
  required void Function(bool busy) busy,
}) async {
  final l = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void snack(String key, String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(key: Key(key), content: Text(text)));
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('plan_warning_dialog'),
      title: Text(l.planWarnReportTitle),
      scrollable: true,
      content: Text(l.planWarnReportText),
      actions: [
        TextButton(
          key: const Key('plan_warning_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.planFormCancel),
        ),
        FilledButton(
          key: const Key('plan_warning_confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.planWarnReportConfirm),
        ),
      ],
    ),
  );
  if (!context.mounted || ok != true) return false;
  busy(true);
  // Rückmeldung, sobald das Signal gespeichert ist; die Neuberechnung
  // läuft danach (Fortschritt im Banner).
  var saved = false;
  final result = await controller.reportWarning(
    onSaved: () {
      saved = true;
      if (context.mounted) {
        snack('plan_warning_reported', l.planWarnReported);
      }
    },
  );
  if (!context.mounted) return true;
  busy(false);
  if (result != PlanActionResult.done) {
    snack('plan_warning_failed', l.planWarnFailed);
  } else if (!saved) {
    snack('plan_warning_reported', l.planWarnReported);
  }
  return true;
}
