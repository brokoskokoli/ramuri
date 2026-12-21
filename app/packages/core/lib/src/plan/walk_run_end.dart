import '../goals/training_goal.dart';
import 'plan_inputs.dart';
import 'plan_parameters.dart';
import 'plan_unit.dart';
import 'weekly_time.dart' show planDay;

/// Grund-Code der Fassung nach der Bestätigung „30 min am Stück möglich“
/// (PAR-065, FR-0139): Die Geh-Lauf-Abfolge endet vorzeitig.
const String walkRunEndedReason = 'walkRunEnded';

/// Vorschau der Bestätigung „30 min am Stück möglich“ (PAR-065): was sich
/// nach der Bestätigung ändert. Nur aus gespeicherten Einheiten und den
/// Eingaben der neuesten Fassung, rechnet nichts und schreibt nichts.
class WalkRunEndPreview {
  const WalkRunEndPreview({
    required this.from,
    required this.openUnits,
    required this.pinnedUnits,
    required this.startWeeklyMinutes,
  });

  /// Erster Tag, ab dem neu geplant wird (heute).
  final DateTime from;

  /// Offene Geh-Lauf-Einheiten ab [from], die zu durchgehenden Läufen neu
  /// geplant werden.
  final int openUnits;

  /// Davon mit festem Termin: Der Tag bleibt, die Art wird neu geplant.
  final int pinnedUnits;

  /// Wochenzeit der ersten Laufwoche danach (PAR-192: 30 min je Lauftag,
  /// höchstens der Regler, PAR-196).
  final int startWeeklyMinutes;
}

/// Ist die Geh-Lauf-Abfolge der Fassung mit den Eingaben [inputs] aktiv und
/// gibt es ab [today] noch offene Geh-Lauf-Einheiten in [units] (ohne Lauf)?
/// Dann die Vorschau der Bestätigung „30 min am Stück möglich“, sonst `null`:
/// Ohne Abfolge ([PlanInputs.walkRunStart] fehlt) oder ohne offene Einheit
/// gibt es nichts zu beenden. Die Vorschau stellt keine Diagnose: Ob 30 min
/// am Stück gehen, sagt nur der Nutzer.
WalkRunEndPreview? walkRunEndPreview({
  required PlanInputs inputs,
  required List<PlanUnit> units,
  required TrainingGoal goal,
  required DateTime today,
  PlanParameters parameters = const PlanParameters(),
}) {
  if (inputs.walkRunStart == null) return null;
  final t = planDay(today);
  final open = [
    for (final u in units)
      if (u.kind == PlanUnitKind.walkRun &&
          u.runId == null &&
          !planDay(u.day).isBefore(t))
        u,
  ];
  if (open.isEmpty) return null;
  return WalkRunEndPreview(
    from: t,
    openUnits: open.length,
    pinnedUnits: open.where((u) => u.pinned).length,
    startWeeklyMinutes: walkRunEndStartMinutes(goal, parameters: parameters),
  );
}

/// Wochenzeit der ersten Laufwoche nach dem Ende der Abfolge (PAR-192):
/// 30 min ([PlanParameters.continuousRunMinutes]) je Lauftag, mindestens 1.
/// Den Regler (PAR-196) setzt die Rechnung des Verlaufs durch.
int walkRunEndStartMinutes(
  TrainingGoal goal, {
  PlanParameters parameters = const PlanParameters(),
}) {
  final m = parameters.continuousRunMinutes * goal.runDays.length;
  return m < 1 ? 1 : m;
}

/// Wendet die Bestätigung „30 min am Stück möglich“ an (PAR-065): Die
/// Geh-Lauf-Abfolge endet, ab [from] plant die Rechnung durchgehende Läufe.
/// Der Anker ist der Montag der Woche von [from]; die Wochenzeit der ersten
/// Laufwoche ist [startWeeklyMinutes] ([walkRunEndStartMinutes]). Die
/// Zählung nach PAR-194 läuft weiter ([PlanInputs.weekCountOffset]), „keine
/// harte Einheit bis“ (PAR-201, PAR-202) bleibt. Der Beleg der letzten
/// Anpassung entfällt, er gehört zur Woche vor dem alten Anker.
PlanInputs applyWalkRunEnd(
  PlanInputs inputs, {
  required DateTime from,
  required int startWeeklyMinutes,
}) {
  final f = planDay(from);
  return PlanInputs(
    anchor: f.subtract(Duration(days: f.weekday - DateTime.monday)),
    startWeeklyMinutes: startWeeklyMinutes,
    today: inputs.today,
    easyPaceSecondsPerKm: inputs.easyPaceSecondsPerKm,
    easyRunCount: inputs.easyRunCount,
    intensity: inputs.intensity,
    weekCountOffset: inputs.weekCountOffset,
    noHardUntil: inputs.noHardUntil,
  );
}
