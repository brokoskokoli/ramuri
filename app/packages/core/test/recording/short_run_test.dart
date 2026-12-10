import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  test('Kurzer Lauf: unter 60 s Gesamtzeit, ab 60 s nicht (PAR-255)', () {
    expect(isShortRun(Duration.zero), isTrue);
    expect(isShortRun(const Duration(seconds: 59)), isTrue);
    expect(isShortRun(const Duration(milliseconds: 59999)), isTrue);
    expect(isShortRun(const Duration(seconds: 60)), isFalse);
    expect(isShortRun(const Duration(seconds: 61)), isFalse);
  });
}
