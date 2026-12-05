import '../core.dart';
import 'contract_support.dart';

/// Vertrag der Angaben zum Lauf und der nachgetragenen Trainings (WP18).
final subjectiveContractCases = <StorageContractCase>[
  const StorageContractCase(
    'Angaben zum Lauf: speichern, ersetzen, leer entfernt, Fehlerarten',
    _runSubjective,
  ),
  const StorageContractCase(
    'Nachgetragene Trainings: anlegen, ändern, einzeln löschen, Reihenfolge',
    _manualTrainings,
  ),
  const StorageContractCase(
    'Nachgetragene Trainings: Kraftarten und Stufe anlegen, ändern, löschen',
    _strengthTrainings,
  ),
  const StorageContractCase(
    'Nachgetragene Trainings: Merker automatisch übernommen (hcAuto) speichern, '
    'ändern, Neuöffnen',
    _hcAuto,
  ),
  const StorageContractCase(
    'Angaben: Lauf löschen entfernt Angaben und sRPE, Training bleibt',
    _deleteRun,
  ),
  const StorageContractCase('Angaben und Trainings: Alles löschen', _deleteAll),
  const StorageContractCase(
    'Morgenfrage Beine: setzen, ersetzen, mit null löschen, Liste nach Tag',
    _legFeelings,
  ),
  const StorageContractCase(
    'Morgenfrage Beine: Alles löschen entfernt die Angaben',
    _legFeelingsDeleteAll,
  ),
];

String _s(StoredRunSubjective? x) => x == null
    ? 'null'
    : '${x.subjective.rpe}|${x.subjective.wellbeing}|${x.subjective.complaints}|'
          '${x.subjective.warningAnswer?.name}|${x.subjective.note}|'
          '${x.srpe?.points}|${x.srpe?.duration.inSeconds}|${x.srpe?.method}|${x.srpe?.version}';

ManualTraining _training(int day, {int rpe = 5, int minutes = 45}) =>
    ManualTraining(
      day: DateTime.utc(2030, 1, day),
      kind: ManualTrainingKind.other,
      duration: Duration(minutes: minutes),
      rpe: rpe,
    );

Future<void> _runSubjective(StorageContractHarness h) async {
  final s = await h.open();
  final r = (await s.runs.create(startedAt: at(0))).id;
  expectEq(_s(await s.subjective.read(r)), 'null', 'zunächst nichts');

  final srpe = SrpeLoad.compute(duration: const Duration(minutes: 45), rpe: 5);
  await s.subjective.save(
    r,
    RunSubjective(
      rpe: 5,
      wellbeing: 4,
      complaints: 'Knie',
      warningAnswer: WarningAnswer.no,
      note: 'Notiz',
    ),
    srpe: srpe,
  );
  expectEq(
    _s(await s.subjective.read(r)),
    '5|4|Knie|no|Notiz|225.0|2700|${SrpeLoad.methodId}|${SrpeLoad.methodVersion}',
    'gespeichert',
  );
  expectEq((await s.subjective.readAll()).keys, [r], 'readAll');

  // Ersetzen ohne RPE: der sRPE-Wert ist weg, die übrigen Angaben bleiben.
  await s.subjective.save(r, RunSubjective(wellbeing: 2));
  expectEq(
    _s(await s.subjective.read(r)),
    'null|2|null|null|null|null|null|null|null',
    'ersetzt',
  );

  // Grenzfälle der Werte werden gespeichert (0 ist ein gültiges RPE).
  await s.subjective.save(r, RunSubjective(rpe: 0, wellbeing: 1));
  expectEq((await s.subjective.read(r))!.subjective.rpe, 0, 'RPE 0');
  await s.subjective.save(r, RunSubjective(rpe: 10, wellbeing: 5));
  expectEq((await s.subjective.read(r))!.subjective.rpe, 10, 'RPE 10');

  // sRPE passt nicht zum RPE: abgelehnt, nichts geändert.
  await expectFails(
    () => s.subjective.save(r, RunSubjective(rpe: 3), srpe: srpe),
    StorageFailure.rejected,
    'sRPE zu anderem RPE',
  );
  await expectFails(
    () => s.subjective.save(r, RunSubjective(wellbeing: 3), srpe: srpe),
    StorageFailure.rejected,
    'sRPE ohne RPE',
  );
  expectEq((await s.subjective.read(r))!.subjective.rpe, 10, 'unverändert');

  // Nur die sRPE-Spalten setzen: übrige Angaben bleiben, RPE muss noch passen.
  await s.subjective.save(
    r,
    RunSubjective(rpe: 10, wellbeing: 5, complaints: 'Knie', note: 'n'),
  );
  final srpe10 = SrpeLoad.compute(
    duration: const Duration(minutes: 30),
    rpe: 10,
  );
  expectTrue(
    await s.subjective.setSrpe(r, srpe10, expectedRpe: 10),
    'setSrpe greift',
  );
  expectEq(
    _s(await s.subjective.read(r)),
    '10|5|Knie|null|n|300.0|1800|${SrpeLoad.methodId}|${SrpeLoad.methodVersion}',
    'nur sRPE gesetzt, Rest unberührt',
  );
  expectTrue(
    !await s.subjective.setSrpe(r, null, expectedRpe: 9),
    'setSrpe bei geändertem RPE: nichts',
  );
  expectTrue(
    !await s.subjective.setSrpe(99, null, expectedRpe: 10),
    'setSrpe ohne Satz: nichts',
  );
  await expectFails(
    () => s.subjective.setSrpe(r, srpe10, expectedRpe: 3),
    StorageFailure.rejected,
    'setSrpe: sRPE zu anderem RPE',
  );
  expectTrue(
    await s.subjective.setSrpe(r, null, expectedRpe: 10),
    'setSrpe entfernt den Wert',
  );
  expectEq(
    _s(await s.subjective.read(r)),
    '10|5|Knie|null|n|null|null|null|null',
    'sRPE entfernt, Rest unberührt',
  );

  await expectFails(
    () => s.subjective.save(99, RunSubjective(rpe: 1)),
    StorageFailure.notFound,
    'unbekannter Lauf',
  );

  // Leere Angaben entfernen den Satz.
  await s.subjective.save(r, RunSubjective());
  expectEq(_s(await s.subjective.read(r)), 'null', 'leer entfernt');
  expectEq((await s.subjective.readAll()).length, 0, 'readAll leer');
  await s.close();
}

Future<void> _manualTrainings(StorageContractHarness h) async {
  final s = await h.open();
  expectEq((await s.manualTrainings.list()).length, 0, 'leer');
  final a = await s.manualTrainings.add(_training(3));
  final b = await s.manualTrainings.add(_training(5));
  final c = await s.manualTrainings.add(_training(5, rpe: 7));
  expectEq((await s.manualTrainings.list()).map((t) => t.id), [
    c.id,
    b.id,
    a.id,
  ], 'neuester Tag zuerst, dann höhere Id');
  final got = (await s.manualTrainings.get(c.id))!.training;
  expectTrue(got == _training(5, rpe: 7), 'zurückgelesen gleich');

  // Übernommene Einheit (K62 F2): Health-Connect-ID bleibt erhalten.
  final h1 = await s.manualTrainings.add(
    ManualTraining(
      day: DateTime.utc(2030, 1, 2),
      kind: ManualTrainingKind.run,
      duration: const Duration(minutes: 44),
      rpe: 4,
      hcId: 'hc-1',
    ),
  );
  expectEq(
    (await s.manualTrainings.get(h1.id))!.training.hcId,
    'hc-1',
    'hcId zurückgelesen',
  );
  expectEq(
    (await s.manualTrainings.get(c.id))!.training.hcId,
    null,
    'ohne hcId',
  );
  await s.manualTrainings.delete(h1.id);

  await s.manualTrainings.update(
    a.id,
    ManualTraining(
      day: DateTime.utc(2030, 1, 9),
      kind: ManualTrainingKind.run,
      duration: const Duration(seconds: 90),
      rpe: 0,
    ),
  );
  final u = (await s.manualTrainings.get(a.id))!.training;
  expectEq(
    '${u.isoDay}|${u.kind.name}|${u.duration.inSeconds}|${u.rpe}',
    '2030-01-09|run|90|0',
    'geändert',
  );

  await s.manualTrainings.delete(b.id);
  expectEq((await s.manualTrainings.list()).map((t) => t.id), [
    a.id,
    c.id,
  ], 'einzeln gelöscht');
  await expectFails(
    () => s.manualTrainings.delete(b.id),
    StorageFailure.notFound,
    'doppelt löschen',
  );
  await expectFails(
    () => s.manualTrainings.update(b.id, _training(1)),
    StorageFailure.notFound,
    'unbekannt ändern',
  );
  expectTrue(await s.manualTrainings.get(b.id) == null, 'get unbekannt');
  await s.close();
}

String _k(ManualTraining t) =>
    '${t.isoDay}|${t.kind.wire}|${t.legLevel?.wire}|${t.duration.inSeconds}|'
    '${t.rpe}|${t.hcId}';

ManualTraining _strength(
  int day,
  ManualTrainingKind kind, {
  LegTrainingLevel? level,
  String? hcId,
}) => ManualTraining(
  day: DateTime.utc(2030, 1, day),
  kind: kind,
  duration: const Duration(minutes: 50),
  rpe: 7,
  legLevel: level,
  hcId: hcId,
);

Future<void> _strengthTrainings(StorageContractHarness h) async {
  final s = await h.open();
  final legs = await s.manualTrainings.add(
    _strength(4, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.hard),
  );
  final upper = await s.manualTrainings.add(
    _strength(4, ManualTrainingKind.strengthUpper, hcId: 'hc-7'),
  );
  final other = await s.manualTrainings.add(_training(6));
  final light = await s.manualTrainings.add(
    _strength(
      2,
      ManualTrainingKind.strengthLegs,
      level: LegTrainingLevel.light,
    ),
  );
  final moderate = await s.manualTrainings.add(
    _strength(
      3,
      ManualTrainingKind.strengthLegs,
      level: LegTrainingLevel.moderate,
    ),
  );
  expectEq(
    [for (final t in await s.manualTrainings.list()) t.id],
    [other.id, upper.id, legs.id, moderate.id, light.id],
    'neuester Tag zuerst, dann höhere Id',
  );
  expectEq(
    [for (final t in await s.manualTrainings.list()) _k(t.training)],
    [
      '2030-01-06|other|null|2700|5|null',
      '2030-01-04|strength_upper|null|3000|7|hc-7',
      '2030-01-04|strength_legs|hard|3000|7|null',
      '2030-01-03|strength_legs|moderate|3000|7|null',
      '2030-01-02|strength_legs|light|3000|7|null',
    ],
    'Art und Stufe zurückgelesen',
  );

  // Ändern: Beine/hart -> Oberkörper (Stufe weg) -> Beine/leicht.
  await s.manualTrainings.update(
    legs.id,
    _strength(4, ManualTrainingKind.strengthUpper),
  );
  expectEq(
    _k((await s.manualTrainings.get(legs.id))!.training),
    '2030-01-04|strength_upper|null|3000|7|null',
    'auf Oberkörper geändert, Stufe weg',
  );
  await s.manualTrainings.update(
    legs.id,
    _strength(4, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.hard),
  );
  expectEq(
    _k((await s.manualTrainings.get(legs.id))!.training),
    '2030-01-04|strength_legs|hard|3000|7|null',
    'zurück auf Beine/hart',
  );
  // Übernommene Einheit behält ihre Health-Connect-ID beim Ändern der Art.
  await s.manualTrainings.update(
    upper.id,
    _strength(
      4,
      ManualTrainingKind.strengthLegs,
      level: LegTrainingLevel.light,
      hcId: 'hc-7',
    ),
  );
  expectEq(
    _k((await s.manualTrainings.get(upper.id))!.training),
    '2030-01-04|strength_legs|light|3000|7|hc-7',
    'Art geändert, hcId bleibt',
  );

  await s.manualTrainings.delete(legs.id);
  await s.manualTrainings.delete(light.id);
  expectEq(
    [for (final t in await s.manualTrainings.list()) t.id],
    [other.id, upper.id, moderate.id],
    'Kraft-Nachträge einzeln gelöscht',
  );
  await s.close();
}

Future<void> _hcAuto(StorageContractHarness h) async {
  var s = await h.open();
  final auto = await s.manualTrainings.add(
    ManualTraining(
      day: DateTime.utc(2030, 1, 4),
      kind: ManualTrainingKind.strengthLegs,
      duration: const Duration(minutes: 50),
      rpe: 7,
      legLevel: LegTrainingLevel.moderate,
      hcId: 'hc-auto',
      hcAuto: true,
    ),
  );
  final manual = await s.manualTrainings.add(
    _strength(4, ManualTrainingKind.strengthUpper, hcId: 'hc-hand'),
  );
  final own = await s.manualTrainings.add(_training(5));
  Future<List<String>> flags() async => [
    for (final t in await s.manualTrainings.list())
      '${t.training.hcId}|${t.training.hcAuto}',
  ];
  expectEq(await flags(), [
    'null|false',
    'hc-hand|false',
    'hc-auto|true',
  ], 'Merker zurückgelesen, sonst false');
  expectTrue(
    (await s.manualTrainings.get(auto.id))!.training.hcAuto,
    'get liest den Merker',
  );
  // Von Hand geändert: Merker weg, hcId bleibt.
  await s.manualTrainings.update(
    auto.id,
    ManualTraining(
      day: DateTime.utc(2030, 1, 4),
      kind: ManualTrainingKind.strengthLegs,
      duration: const Duration(minutes: 55),
      rpe: 8,
      legLevel: LegTrainingLevel.hard,
      hcId: 'hc-auto',
    ),
  );
  // Und umgekehrt (z. B. Folgen der Einheit): Merker gesetzt.
  await s.manualTrainings.update(
    manual.id,
    ManualTraining(
      day: DateTime.utc(2030, 1, 4),
      kind: ManualTrainingKind.strengthUpper,
      duration: const Duration(minutes: 50),
      rpe: 7,
      hcId: 'hc-hand',
      hcAuto: true,
    ),
  );
  await s.close();
  s = await h.open();
  expectEq(await flags(), [
    'null|false',
    'hc-hand|true',
    'hc-auto|false',
  ], 'Merker nach dem Ändern und Neuöffnen');
  expectEq(
    (await s.manualTrainings.get(own.id))!.training.hcAuto,
    false,
    'eigener Nachtrag ohne Merker',
  );
  await s.close();
}

Future<void> _deleteRun(StorageContractHarness h) async {
  final s = await h.open();
  final a = (await s.runs.create(startedAt: at(0))).id;
  final b = (await s.runs.create(startedAt: at(1))).id;
  final srpe = SrpeLoad.compute(duration: const Duration(minutes: 10), rpe: 4);
  for (final r in [a, b]) {
    await s.subjective.save(r, RunSubjective(rpe: 4, note: 'x'), srpe: srpe);
  }
  await s.manualTrainings.add(_training(2));
  await s.deleteRun(a);
  expectTrue(await s.subjective.read(a) == null, 'Angaben des Laufs weg');
  expectTrue(await s.subjective.read(b) != null, 'Angaben des anderen bleiben');
  expectEq((await s.manualTrainings.list()).length, 1, 'Training bleibt');
  await s.close();
}

Future<void> _deleteAll(StorageContractHarness h) async {
  var s = await h.open();
  final r = (await s.runs.create(startedAt: at(0))).id;
  await s.subjective.save(r, RunSubjective(rpe: 4));
  await s.manualTrainings.add(_training(2));
  await s.manualTrainings.add(
    _strength(3, ManualTrainingKind.strengthLegs, level: LegTrainingLevel.hard),
  );
  await s.manualTrainings.add(_strength(3, ManualTrainingKind.strengthUpper));
  await s.deleteAll();
  expectEq((await s.subjective.readAll()).length, 0, 'Angaben');
  expectEq((await s.manualTrainings.list()).length, 0, 'Trainings');
  await s.close();
  s = await h.open();
  expectEq((await s.manualTrainings.list()).length, 0, 'nach Neuöffnen');
  final t = await s.manualTrainings.add(_training(2));
  expectEq(t.id, 1, 'Zähler zurückgesetzt');
  await s.close();
}

LegFeelingStore _legs(StorageSession s) {
  expectTrue(s is LegFeelingStorage, 'Sitzung führt die Morgenfrage Beine');
  return (s as LegFeelingStorage).legFeelings;
}

String _legList(List<(DateTime, LegFeeling)> l) =>
    [for (final (d, v) in l) '${legFeelingIsoDay(d)}=${v.level}'].join(',');

Future<void> _legFeelings(StorageContractHarness h) async {
  var s = await h.open();
  final legs = _legs(s);
  final d1 = DateTime.utc(2030, 1, 5);
  expectEq(await legs.legFeeling(d1), null, 'leer');
  expectEq(_legList(await legs.legFeelings()), '', 'Liste leer');

  await legs.setLegFeeling(d1, LegFeeling.muchWorse);
  expectEq(await legs.legFeeling(d1), LegFeeling.muchWorse, 'gesetzt');
  // Uhrzeit zählt nicht, nur der Tag.
  expectEq(
    await legs.legFeeling(DateTime.utc(2030, 1, 5, 23, 59)),
    LegFeeling.muchWorse,
    'gleicher Tag, andere Uhrzeit',
  );
  expectEq(await legs.legFeeling(DateTime.utc(2030, 1, 6)), null, 'Folgetag');

  await legs.setLegFeeling(DateTime.utc(2030, 1, 5, 18), LegFeeling.usual);
  expectEq(await legs.legFeeling(d1), LegFeeling.usual, 'ersetzt');
  expectEq(_legList(await legs.legFeelings()), '2030-01-05=3', 'eine Zeile');

  // Liste nach Tag, ältester zuerst, unabhängig von der Reihenfolge des Setzens.
  await legs.setLegFeeling(DateTime.utc(2030, 1, 7), LegFeeling.muchBetter);
  await legs.setLegFeeling(DateTime.utc(2029, 12, 31), LegFeeling.worse);
  await legs.setLegFeeling(DateTime.utc(2030, 1, 6), LegFeeling.better);
  expectEq(
    _legList(await legs.legFeelings()),
    '2029-12-31=4,2030-01-05=3,2030-01-06=2,2030-01-07=1',
    'Liste nach Tag',
  );
  final list = await legs.legFeelings();
  expectEq(
    list.first.$1,
    DateTime.utc(2029, 12, 31),
    'Tag als UTC-Mitternacht',
  );

  await legs.setLegFeeling(d1, null);
  expectEq(await legs.legFeeling(d1), null, 'mit null gelöscht');
  expectEq(
    _legList(await legs.legFeelings()),
    '2029-12-31=4,2030-01-06=2,2030-01-07=1',
    'nur dieser Tag gelöscht',
  );
  // Löschen ohne Angabe ist kein Fehler.
  await legs.setLegFeeling(d1, null);
  await s.close();

  s = await h.open();
  expectEq(
    _legList(await _legs(s).legFeelings()),
    '2029-12-31=4,2030-01-06=2,2030-01-07=1',
    'nach Neuöffnen',
  );
  await s.close();
}

Future<void> _legFeelingsDeleteAll(StorageContractHarness h) async {
  var s = await h.open();
  await _legs(s).setLegFeeling(DateTime.utc(2030, 1, 5), LegFeeling.muchWorse);
  await _legs(s).setLegFeeling(DateTime.utc(2030, 1, 6), LegFeeling.better);
  await s.deleteAll();
  expectEq(_legList(await _legs(s).legFeelings()), '', 'gelöscht');
  await s.close();
  s = await h.open();
  expectEq(_legList(await _legs(s).legFeelings()), '', 'nach Neuöffnen');
  await s.close();
}
