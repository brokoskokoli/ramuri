import 'package:core/core.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/ui.dart';
import 'readiness_service.dart';
import 'readiness_today.dart';
import 'readiness_texts.dart';

/// Dauergewichtete Intensität bei mindestens halber Pulsabdeckung.
/// Die eigene Angabe hat Vorrang vor den geschätzten Zonenwerten.
double? _zoneEffort(RunOverview run, double minutes) {
  final zones = run.load.zoneTimes;
  if (zones == null || zones.length != 5) return null;
  var seconds = run.load.belowZone1Time?.inSeconds ?? 0;
  var points = seconds;
  for (var i = 0; i < zones.length; i++) {
    seconds += zones[i].inSeconds;
    points += zones[i].inSeconds * const [2, 3, 5, 7, 9][i];
  }
  return seconds > 0 && seconds >= minutes * 30 ? points / seconds : null;
}

class BatteryData {
  BatteryData(this.result, this.history, this.easyToday, this.easyTomorrow);
  final bool easyToday;
  final bool easyTomorrow;
  final ReadinessResult result;
  final List<BatterySession> history;

  static Future<BatteryData> load(
    StorageSession session,
    Clock clock,
    List<RunOverview> runs,
    ReadinessSnapshot snapshot,
  ) async {
    final now = clock.now().toUtc();
    final today = snapshot.today!;
    final ratings = await session.subjective.readAll();
    final history = <BatterySession>[];
    for (final r in runs) {
      final end = r.run.endedAt!;
      final age = now.difference(end).inSeconds / 3600;
      if (age < 0 || age >= 28 * 24) continue;
      final moving = r.movingTime?.inSeconds ?? 0;
      final minutes =
          (moving > 0 ? moving : end.difference(r.run.startedAt).inSeconds) /
          60;
      history.add(
        BatterySession(
          hoursAgo: age,
          isRun: r.run.mode.isRunning,
          minutes: minutes,
          today: dayOfRun(r.run) == isoDay(today),
          km: !r.run.mode.isRunning || r.distanceMeters == null
              ? null
              : r.distanceMeters! / 1000,
          effort:
              ratings[r.run.id]?.subjective.rpe?.toDouble() ??
              _zoneEffort(r, minutes),
        ),
      );
    }
    final manual = await session.manualTrainings.list();
    for (final entry in manual) {
      final t = entry.training;
      final days = today.difference(t.day).inDays;
      if (days < 0 || days >= 28) continue;
      // Für Nachträge ist nur der Kalendertag bekannt.
      history.add(
        BatterySession(
          hoursAgo: days * 24.0,
          minutes: t.duration.inSeconds / 60,
          today: days == 0,
          isRun: t.kind == ManualTrainingKind.run,
          effort: t.rpe.toDouble(),
        ),
      );
    }
    final rest = legRestDays([for (final m in manual) m.training]);
    final legs = session is LegFeelingStorage
        ? await (session as LegFeelingStorage).legFeelings.legFeeling(today)
        : null;
    return BatteryData(
      snapshot.result,
      history,
      rest.containsKey(today) ||
          (legs != null && legs.level >= legFeelingHintLevel),
      rest.containsKey(today.add(const Duration(days: 1))),
    );
  }
}

class BatteryCard extends StatelessWidget {
  const BatteryCard({
    super.key,
    required this.data,
    this.preview = false,
    this.restDay = false,
  });
  final BatteryData data;
  final bool preview;
  final bool restDay;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final b = estimateBattery(
      data.result,
      data.history,
      easyToday: data.easyToday,
      easyTomorrow: data.easyTomorrow,
    );
    if (b == null && !preview) return const SizedBox.shrink();
    final factors = data.result.factors
        .map((f) => readinessFactorName(l, f.id))
        .join(', ');
    return RamuriCard(
      key: const Key('body_battery'),
      radius: 24,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(l.batteryTitle, style: text.titleMedium),
              if (b != null)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('${b.value} / 100', style: text.titleLarge),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (b == null)
            Text(l.batteryEmpty)
          else ...[
            LinearProgressIndicator(
              value: b.value / 100,
              minHeight: 8,
              borderRadius: BorderRadius.circular(8),
            ),
            const SizedBox(height: 10),
            Text(
              restDay
                  ? l.batteryRestPlan
                  : switch (b.advice) {
                      RunAdvice.rest => l.batteryRest,
                      RunAdvice.easy => l.batteryEasy(b.minutes),
                      RunAdvice.steady => l.batterySteady(b.minutes),
                    },
              style: text.titleSmall,
            ),
            if (preview)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(switch (b.tomorrow) {
                  RunAdvice.rest => l.batteryTomorrowRest,
                  RunAdvice.easy => l.batteryTomorrowEasy(b.minutes),
                  RunAdvice.steady => l.batteryTomorrowSteady(b.minutes),
                }),
              ),
            const SizedBox(height: 6),
            Text(
              b.partial ? l.batteryPartial : l.batteryEstimated,
              style: text.bodySmall,
            ),
            if (b.hours > 0)
              Text(l.batteryHours(b.hours), style: text.bodySmall),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: Text(l.batteryWhy, style: text.labelLarge),
              dense: true,
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (factors.isNotEmpty) Text(l.batteryFactors(factors)),
                Text(l.batteryHistory(b.runCount, b.debit)),
                Text(l.batteryMethod),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

Future<Widget> loadBatteryPreview(
  StorageSession session,
  Clock clock,
  Offload offload,
  RecalculationService recalculation,
) async {
  final snapshot = await loadReadinessToday(
    session: session,
    clock: clock,
    recalculation: recalculation,
  );
  if (snapshot == null) throw StateError('readiness');
  final runs = await RunOverviewService(
    session: session,
    clock: clock,
    offload: offload,
  ).load();
  return BatteryCard(
    data: await BatteryData.load(session, clock, runs, snapshot),
    preview: true,
  );
}
