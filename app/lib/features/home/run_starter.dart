import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../plan/plan_controller.dart';
import '../plan/plan_started_unit.dart';
import '../plan/plan_recovery_trigger.dart';
import '../recalculation/recalculation_controller.dart';
import '../run/run_flow_screen.dart';
import '../run/run_ports.dart';
import '../sensors/sensor_manager.dart';
import '../../data_changes.dart';

/// Startet einen Lauf aus „Heute“ („Frei laufen“, „Einheit starten“) oder
/// von der Plan-Seite („Start“ an der heutigen Einheit): ein Weg mit
/// Merker und Zuordnung nach dem Lauf (PAR-231).
class RunStarter {
  const RunStarter({
    required this.session,
    required this.clock,
    required this.permissions,
    required this.recalculation,
    required this.runPorts,
    required this.sensors,
    required this.changes,
  });

  final StorageSession session;
  final PermissionStatusPort permissions;
  final RunPorts runPorts;
  final SensorManager sensors;
  final Clock clock;
  final RecalculationController recalculation;
  final DataChanges changes;

  /// Heutiger Ortstag nach dem Versatz der Uhr (wie in der Statistik).
  String get _today {
    final now = clock.now().toUtc();
    return isoDay(now.add(clock.utcOffsetAt(now)));
  }

  /// Lauf starten: frei ([unit] `null`) oder für die geplante Einheit. Die
  /// Seite „Lauf vorbereiten“ bietet die offene Einheit von heute zur Führung
  /// an (WP24); „Einheit starten“ wählt sie vor, „Frei laufen“ nicht.
  ///
  /// „Einheit starten“ merkt die Einheit vorher in `settings`
  /// ([PlanStartedUnitStore]); so überlebt sie Absturz und Wiederaufnahme.
  /// Nach dem Schließen wird ein beendeter Lauf ihr zugeordnet, eingereiht
  /// hinter die Wertberechnung des Laufs (auch wenn „Fertig“ vor deren Ende
  /// getippt wurde). „Frei laufen“ löscht den Merker; ist am Starttag eine
  /// Einheit offen, zählt der Lauf ohne Rückfrage als sie (PAR-231).
  /// Termine ändern sich nie. Die Datenmeldung folgt erst nach der Zuordnung.
  Future<void> start(BuildContext context, {PlanUnit? unit}) async {
    final day = _today;
    // Die Einheit kann auf „Lauf vorbereiten“ noch gewechselt werden.
    var unitId = unit?.id;
    final started = PlanStartedUnitStore(session: session, clock: clock);
    try {
      if (unitId != null) {
        await started.remember(unitId, day);
      } else {
        await started.forget();
      }
    } on Object {
      // Ohne Merker ordnet nur der normale Weg zu (nach dem Schließen).
    }
    // Die offene Einheit von heute für den Umschalter auf „Lauf vorbereiten“
    // (bei „Frei laufen“ ist sie wählbar, aber nicht gemerkt).
    PlanUnit? planned = unit;
    if (planned == null) {
      try {
        planned = await openPlanUnitOn(session, day);
      } on Object {
        planned = null;
      }
    }
    if (!context.mounted) return;
    // Die Hülle baut „Heute“ bei jeder Datenmeldung neu (neuer Zustand); der
    // Hinweis nach dem Lauf braucht darum Navigator und
    // Messenger der App, nicht diesen Zustand.
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // Die Route liegt über der Hülle und damit außerhalb des Scopes; der
    // Nachtrag aus dem Lauf-Ablauf braucht ihn für die Prüfung des Plans
    // (PAR-241).
    final recovery = PlanRecoveryScope.maybeOf(context);
    int? finishedId;
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => _withRecovery(
          recovery,
          RunFlowScreen(
            session: session,
            clock: clock,
            ports: runPorts,
            permissions: permissions,
            serialize: recalculation.exclusive,
            sensors: sensors,
            recalculation: recalculation,
            algorithms: recalculation.service.algorithms,
            onFinished: (runId) => finishedId = runId,
            plannedUnit: planned,
            startPlanned: unit != null,
            onGuidanceChosen: (chosen) async {
              unitId = chosen?.id;
              if (chosen?.id != null) {
                await started.remember(chosen!.id!, day);
              } else {
                await started.forget();
              }
            },
          ),
        ),
      ),
    );
    // Andere Sportart (FR-0221): eigener Weg nach PAR-233, nie PAR-231.
    final sportId = finishedId;
    if (sportId != null && await _isSport(sportId)) {
      await _settleSport(navigator, started, sportId, day, unitId != null);
      changes.changed();
      return;
    }
    PlanActionResult? result;
    try {
      if (unitId != null) {
        result = await started.settle(
          serialize: recalculation.exclusive,
          runId: finishedId,
          forgetWithoutRun: true,
        );
      }
      if (finishedId != null && result != PlanActionResult.failed) {
        final auto = await _autoAssign(day);
        if (result == null || auto == PlanActionResult.failed) result = auto;
      }
    } on Object {
      result = PlanActionResult.failed;
    }
    // Scheitert nur die Neuberechnung, ist der Lauf trotzdem zugeordnet.
    var assigned = false;
    if (result == PlanActionResult.failed) {
      try {
        assigned = await planRunAssignedOn(session, day, finishedId);
      } on Object {
        assigned = false;
      }
    }
    if (result != null && navigator.mounted) {
      _showAssignResult(
        navigator.context,
        messenger,
        result,
        assigned: assigned,
      );
    }
    changes.changed();
  }

  Future<bool> _isSport(int runId) async {
    try {
      final run = await session.runs.get(runId);
      return run != null && !run.mode.isRunning;
    } on Object {
      return false;
    }
  }

  /// Nach einer beendeten anderen Sportart (FR-0222, PAR-233): Über
  /// „Einheit starten“ ([fromUnit]) hakt sie die gemerkte Einheit ab, wenn
  /// PAR-233 es erlaubt; frei fragt die App nach der offenen Einheit des
  /// Tags. Abgehakt: Hinweis „Ersetzt den Ausdauerreiz …“; nicht erlaubt:
  /// ein Satz mit dem Grund. Ohne Plan an dem Tag sagt die App nichts.
  /// Geprüft wird nach der Wertberechnung (Zeit ab 80 % HFmax, PAR-058).
  Future<void> _settleSport(
    NavigatorState navigator,
    PlanStartedUnitStore started,
    int runId,
    String day,
    bool fromUnit,
  ) async {
    SportReplacementBlock? block;
    var ask = false;
    PlanUnit? unit;
    try {
      await recalculation.exclusive(() async {
        final mark = fromUnit ? await started.read() : null;
        unit = mark != null
            ? await startedPlanUnit(session, mark)
            : await openPlanUnitOn(session, day);
        if (unit == null && !fromUnit && !await _hasPlanUnitOn(day)) return;
        final plan = PlanController(session: session, clock: clock);
        try {
          block = await plan.sportReplacementBlock(unit, runId);
        } finally {
          plan.dispose();
        }
        if (block != null) {
          if (fromUnit) await started.forget();
          return;
        }
        ask = !fromUnit;
      });
    } on Object {
      return;
    }
    if (!navigator.mounted) return;
    if (block case final b?) {
      await _sportDialog(navigator, reason: b);
      return;
    }
    if (unit == null) return;
    if (ask && await _askAssign(navigator) != true) return;
    PlanActionResult result;
    try {
      if (fromUnit) {
        result =
            await started.settle(
              serialize: recalculation.exclusive,
              runId: runId,
              forgetWithoutRun: true,
            ) ??
            PlanActionResult.failed;
      } else {
        final target = unit!;
        result = await recalculation.exclusive(
          () => assignRunToUnit(
            session: session,
            clock: clock,
            unitId: target.id!,
            day: day,
            runId: runId,
          ),
        );
      }
    } on Object {
      result = PlanActionResult.failed;
    }
    if (!navigator.mounted) return;
    if (result == PlanActionResult.done ||
        result == PlanActionResult.savedNotPlanned) {
      await _sportDialog(navigator);
    } else if (navigator.mounted) {
      var assigned = false;
      if (result == PlanActionResult.failed) {
        try {
          assigned = await planRunAssignedOn(session, day, runId);
        } on Object {
          assigned = false;
        }
      }
      if (assigned) {
        await _sportDialog(navigator);
      }
      if (!navigator.mounted) return;
      _showAssignResult(
        navigator.context,
        ScaffoldMessenger.of(navigator.context),
        result,
        assigned: assigned,
      );
    }
  }

  /// Hat der Plan am Ortstag [day] eine Einheit (auch erledigt oder
  /// Ruhetag)? Ohne sagt die App nach einer freien Sporteinheit nichts.
  Future<bool> _hasPlanUnitOn(String day) async {
    if (session is! PlanStorage || await isPlanPaused(session.settings)) {
      return false;
    }
    final unit = await (session as PlanStorage).plans.unitOn(
      DateTime.parse('${day}T00:00:00Z'),
    );
    return unit != null;
  }

  Future<bool?> _askAssign(NavigatorState navigator) => showDialog<bool>(
    context: navigator.context,
    builder: (context) {
      final l = AppLocalizations.of(context);
      return AlertDialog(
        key: const Key('other_sport_assign_ask'),
        title: Text(l.otherSportAssignAskTitle),
        content: Text(l.otherSportAssignAskBody),
        actions: [
          TextButton(
            key: const Key('other_sport_assign_no'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.otherSportAssignNo),
          ),
          FilledButton(
            key: const Key('other_sport_assign_yes'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.otherSportAssignYes),
          ),
        ],
      );
    },
  );

  /// Ohne [reason]: abgehakt, mit dem Hinweis aus FR-0222; sonst der Grund.
  Future<void> _sportDialog(
    NavigatorState navigator, {
    SportReplacementBlock? reason,
  }) => showDialog<void>(
    context: navigator.context,
    builder: (context) {
      final l = AppLocalizations.of(context);
      final text = switch (reason) {
        null => l.otherSportReplacedHint,
        SportReplacementBlock.tooIntensive => l.otherSportBlockTooIntensive,
        SportReplacementBlock.tooShort => l.otherSportBlockTooShort,
        SportReplacementBlock.alreadyReplaced =>
          l.otherSportBlockAlreadyReplaced,
        SportReplacementBlock.noEasyUnit => l.otherSportBlockNoEasyUnit,
      };
      return AlertDialog(
        key: Key(
          reason == null
              ? 'other_sport_replaced'
              : 'other_sport_not_assigned_${reason.name}',
        ),
        title: Text(
          reason == null
              ? l.otherSportReplacedTitle
              : l.otherSportNotAssignedTitle,
        ),
        content: Text(text),
        actions: [
          TextButton(
            key: const Key('other_sport_dialog_ok'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      );
    },
  );

  /// Nach jedem beendeten Lauf (PAR-231): Läufe zählen ohne Rückfrage für
  /// die offene Einheit ihres Ortstags, ab dem Sonntag der Vorwoche oder dem
  /// früheren Starttag [day] (Lauf über Mitternacht). Eingereiht hinter die
  /// Wertberechnung des Laufs wie die Zuordnung nach „Einheit starten“.
  Future<PlanActionResult> _autoAssign(String day) =>
      recalculation.exclusive(() async {
        final plan = PlanController(session: session, clock: clock);
        try {
          return await plan.autoAssignRuns(
            since: DateTime.parse('${day}T00:00:00Z'),
          );
        } finally {
          plan.dispose();
        }
      });

  /// Ein Fehlschlag der Zuordnung bleibt nicht stumm: Der Lauf ist
  /// gespeichert, die Einheit bleibt offen (kein Fehlerinhalt nach außen).
  /// Ist der Lauf zugeordnet ([assigned]) und nur die Neuberechnung
  /// gescheitert, sagt der Hinweis genau das.
  static void _showAssignResult(
    BuildContext context,
    ScaffoldMessengerState messenger,
    PlanActionResult result, {
    bool assigned = false,
  }) {
    if (result == PlanActionResult.done ||
        result == PlanActionResult.savedNotPlanned) {
      return;
    }
    final l = AppLocalizations.of(context);
    messenger.showSnackBar(
      assigned
          ? SnackBar(
              key: const Key('home_assign_not_recalculated'),
              content: Text(l.planTodayAssignNotRecalculated),
            )
          : SnackBar(
              key: const Key('home_assign_failed'),
              content: Text(l.planTodayAssignFailed),
            ),
    );
  }
}

/// [child] mit dem Erholungs-Auslöser der Hülle, falls vorhanden.
Widget _withRecovery(PlanRecoveryTrigger? recovery, Widget child) =>
    recovery == null
    ? child
    : PlanRecoveryScope(trigger: recovery, child: child);
