import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  Map<ValidationQuantity, ValidationState> only(
    ValidationQuantity q,
    ValidationState s,
  ) => {
    for (final k in ValidationQuantity.values) k: ValidationState.notChecked,
    q: s,
  };

  test('heutiger Stand: bestanden (DEC-0079), Verfahren camera-ppg v7', () {
    // Bestanden nach Entscheidung des Maintainers; der Stand bleibt bei neuen
    // Verfahrensversionen bestehen (DEC-0079 V3).
    expect(ppgMethod, 'camera-ppg');
    expect(ppgMethodVersion, 7);
    expect(ppgValidationState, {
      ValidationQuantity.restingHr: ValidationState.passed,
      ValidationQuantity.lnRmssdSupine: ValidationState.passed,
    });
    // FR-0215, DEC-0079: für alle erreichbar, neue Messungen ohne Merkmal.
    expect(morningMeasurementReachable(developerMode: false), isTrue);
    expect(morningMeasurementReachable(developerMode: true), isTrue);
    expect(measuredBeforeValidation(), isFalse);
  });

  test('Stand nicht geprüft (übergeben): wie bisher', () {
    final st = {
      for (final k in ValidationQuantity.values) k: ValidationState.notChecked,
    };
    expect(
      morningMeasurementReachable(developerMode: false, state: st),
      isFalse,
    );
    expect(morningMeasurementReachable(developerMode: true, state: st), isTrue);
    expect(measuredBeforeValidation(state: st), isTrue);
  });

  for (final s in ValidationState.values) {
    for (final dev in [false, true]) {
      test('lnRMSSD liegend $s, Entwicklermodus $dev', () {
        final r = morningMeasurementReachable(
          developerMode: dev,
          state: only(ValidationQuantity.lnRmssdSupine, s),
        );
        expect(r, dev || s == ValidationState.passed);
      });
    }
  }

  test(
    'andere Größen allein schalten nicht frei (auch Ruhepuls bestanden)',
    () {
      for (final q in [ValidationQuantity.restingHr]) {
        expect(
          morningMeasurementReachable(
            developerMode: false,
            state: only(q, ValidationState.passed),
          ),
          isFalse,
          reason: '$q',
        );
      }
    },
  );

  test(
    'Validierungsstand: eine Größe je Verfahren, keine je Haltung (K67)',
    () {
      expect(ValidationQuantity.values, [
        ValidationQuantity.restingHr,
        ValidationQuantity.lnRmssdSupine,
      ]);
      expect(
        ppgValidationState.keys.toSet(),
        ValidationQuantity.values.toSet(),
      );
    },
  );
}
