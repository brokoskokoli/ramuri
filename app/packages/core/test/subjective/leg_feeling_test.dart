import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  test(
    'Stufen 1 bis 5 in der Reihenfolge der Frage, Mitte „wie sonst“ (PAR-243)',
    () {
      expect([for (final v in LegFeeling.values) v.level], [1, 2, 3, 4, 5]);
      expect(LegFeeling.values, [
        LegFeeling.muchBetter,
        LegFeeling.better,
        LegFeeling.usual,
        LegFeeling.worse,
        LegFeeling.muchWorse,
      ]);
      expect(LegFeeling.usual.level, 3);
      expect(LegFeeling.minLevel, 1);
      expect(LegFeeling.maxLevel, 5);
    },
  );

  test('fromLevel: 1 und 5 bekannt, 0, 6, -1 und null nicht', () {
    for (final v in LegFeeling.values) {
      expect(LegFeeling.fromLevel(v.level), v);
    }
    for (final bad in [0, 6, -1, null]) {
      expect(LegFeeling.fromLevel(bad), isNull, reason: '$bad');
    }
  });

  test('Tag: nur Jahr, Monat und Tag zählen, Text JJJJ-MM-TT', () {
    expect(
      legFeelingDay(DateTime.utc(2026, 11, 20, 23, 59)),
      DateTime.utc(2026, 11, 20),
    );
    expect(legFeelingDay(DateTime(2026, 1, 2, 0, 1)), DateTime.utc(2026, 1, 2));
    expect(legFeelingIsoDay(DateTime.utc(2026, 3, 4, 12)), '2026-03-04');
    expect(legFeelingIsoDay(DateTime.utc(2026, 12, 31, 23, 59)), '2026-12-31');
  });
}
