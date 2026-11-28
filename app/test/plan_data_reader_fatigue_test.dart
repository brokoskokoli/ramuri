import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/plan/plan_data_reader.dart';

import 'helpers/local_clock.dart';

/// Gemeldete Ermüdung (PAR-188, Folge nach PAR-201): Befinden 1 oder 2 beim
/// letzten Lauf, höchstens 3 Tage alt. Synthetische Daten (SEC-0001 bis
/// SEC-0010).
final Uint8List _key = Uint8List.fromList(List.generate(32, (i) => i));

/// Mittwoch, 11.11.2026, mittags Ortszeit.
final _now = DateTime(2026, 11, 11, 12);
final _today = DateTime.utc(2026, 11, 11);

/// Ein früherer Lauf vor 10 Tagen (Befinden 1) und der letzte Lauf
/// [lastAgo] Tage vor heute mit [wellbeing]; je 8 bis 9 Uhr UTC.
Future<bool> _fatigue({
  required int lastAgo,
  int? wellbeing,
  PlanParameters parameters = const PlanParameters(),
}) async {
  final s = await FakeStorage().open(_key);
  for (final (ago, w) in [(10, 1), (lastAgo, wellbeing)]) {
    final start = _today
        .subtract(Duration(days: ago))
        .add(const Duration(hours: 8));
    final r = await s.runs.create(startedAt: start, mode: RunMode.gps);
    await s.runs.setState(
      r.id,
      RunState.finished,
      endedAt: start.add(const Duration(hours: 1)),
      endedUtcOffset: Duration.zero,
    );
    if (w != null) await s.subjective.save(r.id, RunSubjective(wellbeing: w));
  }
  final reader = PlanDataReader(
    session: s,
    clock: LocalFakeClock(_now),
    parameters: parameters,
  );
  return (await reader.weekEvidence(_today)).fatigueReported;
}

void main() {
  group('PAR-188 gemeldete Ermüdung', () {
    test('Befinden 2 beim letzten Lauf vor 3 Tagen: gemeldet', () async {
      expect(await _fatigue(lastAgo: 3, wellbeing: 2), isTrue);
    });

    test('Befinden 1 beim letzten Lauf heute: gemeldet', () async {
      expect(await _fatigue(lastAgo: 0, wellbeing: 1), isTrue);
    });

    test('Befinden 3 beim letzten Lauf vor 3 Tagen: nicht gemeldet', () async {
      expect(await _fatigue(lastAgo: 3, wellbeing: 3), isFalse);
    });

    test('Befinden 2 beim letzten Lauf vor 4 Tagen: nicht gemeldet', () async {
      expect(await _fatigue(lastAgo: 4, wellbeing: 2), isFalse);
    });

    test('ohne Befinden beim letzten Lauf: nicht gemeldet', () async {
      // Der frühere Lauf mit Befinden 1 zählt nicht, nur der letzte.
      expect(await _fatigue(lastAgo: 1), isFalse);
    });

    test('Schwellen kommen aus den PlanParameters', () async {
      const wider = PlanParameters(
        fatigueMaxWellbeing: 3,
        fatigueMaxAgeDays: 4,
      );
      expect(
        await _fatigue(lastAgo: 4, wellbeing: 3, parameters: wider),
        isTrue,
      );
      const narrower = PlanParameters(
        fatigueMaxWellbeing: 1,
        fatigueMaxAgeDays: 2,
      );
      expect(
        await _fatigue(lastAgo: 3, wellbeing: 1, parameters: narrower),
        isFalse,
      );
      expect(
        await _fatigue(lastAgo: 2, wellbeing: 2, parameters: narrower),
        isFalse,
      );
      expect(
        await _fatigue(lastAgo: 2, wellbeing: 1, parameters: narrower),
        isTrue,
      );
    });
  });
}
