/// Rückmeldung am Ende der Ruhephase (Ton oder Vibration), von der Oberfläche
/// bereitgestellt; produktiv `SystemRestingSignal` in `adapters`.
abstract interface class RestingMeasureSignal {
  Future<void> restEnded();
}
