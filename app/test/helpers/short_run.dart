import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ein Lauf unter einer Minute fragt nach dem Beenden, ob er gelöscht werden
/// soll (PAR-255); „Nein“ führt wie bisher zur Zusammenfassung. Erwartet die
/// Frage, damit ein Test nicht still an ihr vorbeiläuft.
Future<void> keepShortRun(WidgetTester tester) async {
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('short_run_keep')), findsOneWidget);
  await tester.tap(find.byKey(const Key('short_run_keep')));
  await tester.pumpAndSettle();
}
