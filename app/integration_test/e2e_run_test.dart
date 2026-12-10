// E2E: Lauf aufzeichnen und speichern (Test-Sensor mit RR, GPS vom Emulator,
// den tool/ci_e2e.sh per `adb emu geo fix` bewegt). Geprueft wird, was im
// verschluesselten Speicher ankommt: ein neuer, beendeter Lauf mit Positionen,
// Pulswerten und genau dem gesendeten RR-Kanarienpaket. Synthetische Daten,
// Ausgabe nur Zaehler. Dazu ein kurzer Lauf, der auf die Frage nach dem
// Beenden (PAR-255) geloescht wird.
import 'package:core/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/e2e_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Lauf aufzeichnen und speichern', (t) async {
    step('RUN start');
    final w = buildWorld();
    w.sensor.sendRr = true;
    await startApp(t, w);
    await setupIfShown(t);
    final before = (await countRuns(t, w)).length;

    step('RUN gurt_verbinden');
    await connect(t, ['fake-gurt-1'], 'fake-gurt-1');
    step('RUN lauf_start');
    await startRun(t);
    await pumpFor(t, const Duration(seconds: 8));
    // Die Live-Anzeige zeigt Puls aus dem Sensor und eine Zeit.
    expect(has('run_hr'), isTrue);
    expect(txt('run_hr'), isNot('<fehlt>'));
    step('RUN kanarienpaket');
    // Kanarienpaket (Flags 0x16: RR + Kontakt) mit eindeutigem Wert 0x1357.
    for (var i = 0; i < 3; i++) {
      w.sensor.sendRaw('fake-gurt-1', [0x16, 120, 0x57, 0x13]);
      await pumpFor(t, const Duration(milliseconds: 400));
    }
    await pumpFor(t, const Duration(seconds: 6));
    step('RUN lauf_beenden');
    await finishRun(t);
    // Der Abschluss schreibt asynchron in die Datenbank: countRunsFinished
    // wartet, bis der Lauf als beendet gespeichert ist.

    step('RUN gespeichert_pruefen');
    final after = await countRunsFinished(t, w);
    log('RUN runs_before=$before runs_after=${after.length}');
    expect(after.length, before + 1, reason: 'genau ein neuer Lauf');
    final run = after.first;
    expect(run.state, RunState.finished);
    expect(run.positions, greaterThan(3), reason: 'GPS-Positionen gespeichert');
    expect(run.heartRates, greaterThan(5), reason: 'Pulswerte gespeichert');
    expect(run.rrPackets, greaterThan(0), reason: 'RR gespeichert');
    expect(run.canary, 3, reason: 'Kanarienpaket genau dreimal');
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('Kurzer Lauf: Ja, loeschen (PAR-255)', (t) async {
    step('RUN_SHORT start');
    final w = buildWorld();
    await startApp(t, w);
    await setupIfShown(t);
    final before = (await countRuns(t, w)).length;

    step('RUN_SHORT lauf');
    await startRun(t);
    await pumpFor(t, const Duration(seconds: 3));
    await tapKey(t, 'run_pause');
    await tapKey(t, 'run_finish');
    await waitFor(t, () => has('run_finish_confirm'), 'Beenden-Dialog');
    await tapDialog(t, 'run_finish_confirm');
    await waitFor(t, () => has('run_done_status'), 'Laufende angezeigt');

    step('RUN_SHORT loeschen');
    expect(
      await answerShortRun(t, delete: true),
      isTrue,
      reason: 'Frage bei einem Lauf unter einer Minute',
    );
    // „Heute“ liegt die ganze Zeit unter dem Lauf-Bildschirm; zurück ist
    // die App, wenn die Abschlussansicht weg ist.
    await waitFor(
      t,
      () => !has('run_done_status') && has('home_screen'),
      'Startbildschirm ohne Zusammenfassung',
    );
    final after = await countRuns(t, w);
    log('RUN_SHORT runs_before=$before runs_after=${after.length}');
    expect(after.length, before, reason: 'Lauf geloescht');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
