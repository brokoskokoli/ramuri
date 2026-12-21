import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import 'plan_view_state.dart';

/// Vorschau der Bestätigung „30 min am Stück möglich“ (PAR-065, FR-0139):
/// erklärt, was sich nach der Bestätigung ändert und was bleibt. `true` nur
/// nach ausdrücklicher Bestätigung; Abbrechen oder Schließen ändern nichts.
Future<bool> confirmWalkRunEnd(
  BuildContext context,
  WalkRunEndPreview preview,
) async {
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('plan_walk_end_dialog'),
      title: Text(l.planWalkEndTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            key: const Key('plan_walk_end_text'),
            l.planWalkEndText(preview.openUnits, preview.startWeeklyMinutes),
          ),
          if (preview.pinnedUnits > 0) ...[
            const SizedBox(height: 8),
            Text(
              key: const Key('plan_walk_end_pinned'),
              l.planWalkEndPinned(preview.pinnedUnits),
            ),
          ],
          const SizedBox(height: 8),
          Text(l.planWalkEndKept),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('plan_walk_end_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.planFormCancel),
        ),
        FilledButton(
          key: const Key('plan_walk_end_confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.planWalkEndConfirm),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Rückmeldung nach der Bestätigung: Erfolg nur, wenn die neue Fassung
/// gespeichert ist ([PlanActionResult.done] kommt erst danach).
String walkRunEndResultText(AppLocalizations l, PlanActionResult r) =>
    switch (r) {
      PlanActionResult.done => l.planWalkEndDone,
      PlanActionResult.notFound => l.planWalkEndNotFound,
      PlanActionResult.rejected => l.planWalkEndRejected,
      PlanActionResult.failed ||
      PlanActionResult.savedNotPlanned => l.planWalkEndFailed,
    };
