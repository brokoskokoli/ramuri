import 'dart:math' as math;

import 'readiness_result.dart';

enum RunAdvice { rest, easy, steady }

class BatterySession {
  const BatterySession({
    required this.hoursAgo,
    required this.minutes,
    this.km,
    this.effort,
    this.isRun = true,
    this.today = false,
  });
  final double hoursAgo;
  final double minutes;
  final double? km;
  final double? effort;
  final bool isRun;
  final bool today;
}

class BodyBattery {
  const BodyBattery(
    this.value,
    this.partial,
    this.debit,
    this.hours,
    this.advice,
    this.minutes,
    this.tomorrow,
    this.runCount,
  );
  final int value;
  final bool partial;
  final int debit;
  final int hours;
  final RunAdvice advice;
  final int minutes;
  final RunAdvice tomorrow;
  final int runCount;
}

/// Vorschlag v1. Die Tagesform bleibt separat erklärbar. Der kurzfristige
/// Abzug hat eine angenommene Halbwertszeit von 18 h. Die Zeit bezieht
/// sich nur auf das Abklingen dieses Abzugs, nicht auf körperliche Genesung.
BodyBattery? estimateBattery(
  ReadinessResult day,
  List<BatterySession> history, {
  bool easyToday = false,
  bool easyTomorrow = false,
}) {
  final recent = history
      .where((s) => s.hoursAgo >= 0 && s.hoursAgo < 28 * 24 && s.minutes > 0)
      .toList();
  final runs = recent.where((s) => s.isRun).toList();
  final durations = runs.map((s) => s.minutes).toList()..sort();
  final distances =
      runs.map((s) => s.km).whereType<double>().where((d) => d > 0).toList()
        ..sort();
  double typical(List<double> values, double fallback) => values.length < 3
      ? fallback
      : (values[(values.length - 1) ~/ 2] + values[values.length ~/ 2]) / 2;
  final usual = typical(durations, 30).clamp(15.0, 60.0);
  final km = typical(distances, 5).clamp(2.0, 12.0);
  final partial = day.value == null;
  if (partial && day.factors.isEmpty && recent.isEmpty) return null;
  // Fehlende Faktoren nie als Messung interpretieren. Ohne vollständige
  // Tagesform maximal 65 und keine Tempoempfehlung.
  var weight = 0.0, sum = 0.0;
  for (final f in day.factors) {
    weight += f.weight;
    sum += f.score * f.weight;
  }
  final base =
      day.value ?? (weight == 0 ? 60 : (sum / weight).round().clamp(0, 65));
  var cost = 0.0;
  var hardAgo = double.infinity;
  for (final s in recent) {
    final effort = s.effort ?? 4;
    final volume = s.km == null || s.km! <= 0
        ? s.minutes / usual
        : .7 * s.minutes / usual + .3 * s.km! / km;
    // Auch ein absolut langer Lauf kostet bei großem Wochenumfang Energie.
    final load = (.65 * volume + .35 * s.minutes / 30) * (2 + effort) * 3;
    cost += load.clamp(0, 75) * math.pow(.5, s.hoursAgo / 18);
    if (effort >= 7 || volume >= 1.6) hardAgo = math.min(hardAgo, s.hoursAgo);
  }
  final score = (base - cost.round()).clamp(0, 100);
  final hours = cost <= 8 ? 0 : (18 * math.log(cost / 8) / math.ln2).ceil();
  final regular =
      runs.length >= 5 && runs.any((r) => r.hoursAgo < 168) && usual >= 25;
  final low = day.factors.any((f) => f.score < 40);
  RunAdvice choose(double value, int ahead) {
    if (value < 40 ||
        hardAgo + ahead < 24 ||
        (ahead == 0 && recent.any((s) => s.today || s.hoursAgo < 12))) {
      return RunAdvice.rest;
    }
    if (value >= 70 &&
        !(ahead == 0 ? easyToday : easyTomorrow) &&
        regular &&
        !partial &&
        !low &&
        hardAgo + ahead >= 48 &&
        runs.where((r) => r.hoursAgo + ahead < 72).length < 3) {
      return RunAdvice.steady;
    }
    return RunAdvice.easy;
  }

  final advice = choose(score.toDouble(), 0);
  final tomorrow = advice == RunAdvice.rest
      ? choose(base - cost * math.pow(.5, 24 / 18), 24)
      : RunAdvice.rest;
  final minutes = runs.length < 3 || !runs.any((s) => s.hoursAgo < 168)
      ? 15
      : (usual * (advice == RunAdvice.steady ? 1 : .75) / 5).round().clamp(
              2,
              9,
            ) *
            5;
  return BodyBattery(
    score,
    partial,
    cost.round(),
    hours,
    advice,
    minutes,
    tomorrow,
    runs.length,
  );
}
