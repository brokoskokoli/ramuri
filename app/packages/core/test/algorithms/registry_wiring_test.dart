import 'package:core/core.dart';
import 'package:test/test.dart';

import '../recalculation/recalc_support.dart';

/// Test-Schätzer: rechnet wie der Standard, trägt aber eine andere Methode und
/// Version (Verfahrenswechsel über die Registry, ADR-0004, NFR-0005).
class _OtherEstimator extends Vo2maxEstimator {
  const _OtherEstimator();

  static const _inner = SegmentVo2maxEstimator();

  @override
  String get method => 'test-vo2max';
  @override
  int get methodVersion => 7;
  @override
  AlgorithmCategory get category => AlgorithmCategory.heuristic;

  @override
  Vo2maxRunEstimate estimate({
    required RunPreprocessing? run,
    required HeartRateBasis basis,
    required FitnessParameters p,
    required DateTime calculatedAt,
    required DateTime runStart,
    required DateTime runEnd,
    List<TimeSpan> paceMismatch = const [],
    BeltTrack? belt,
    double? longTermVo2max,
    Set<String> dataSources = const {},
  }) {
    final e = _inner.estimate(
      run: run,
      basis: basis,
      p: p,
      calculatedAt: calculatedAt,
      runStart: runStart,
      runEnd: runEnd,
      paceMismatch: paceMismatch,
      belt: belt,
      longTermVo2max: longTermVo2max,
      dataSources: dataSources,
    );
    final m = e.result.metadata;
    return Vo2maxRunEstimate(
      result: AdvancedFitnessValue<double>(
        value: e.result.value,
        reason: e.result.reason,
        metadata: FitnessValueMetadata(
          calculatedAt: m.calculatedAt,
          dataFrom: m.dataFrom,
          dataTo: m.dataTo,
          usableMeasurements: m.usableMeasurements,
          dataSources: m.dataSources,
          method: method,
          methodVersion: methodVersion,
          parameterVersion: m.parameterVersion,
          tier: m.tier,
        ),
      ),
      segments: e.segments,
      reference: e.reference,
      referenceIsLongTerm: e.referenceIsLongTerm,
      standardError: e.standardError,
      maxIsEstimated: e.maxIsEstimated,
    );
  }
}

/// Standardbestückung mit dem Test-Schätzer als aktiver VO₂max-Variante.
AlgorithmRegistry _withOther() => AlgorithmRegistry.standard()
  ..register(vo2maxEstimatorFamily, const _OtherEstimator())
  ..setActive(vo2maxEstimatorFamily, 'test-vo2max', 7);

/// Rechnet wie [inner], trägt aber [method] und [version] im Ergebnis.
FitnessResult<T> _relabel<T>(FitnessResult<T> r, String method, int version) =>
    switch (r) {
      FitnessAvailable<T>(:final value) => FitnessAvailable(
        value: value,
        method: method,
        methodVersion: version,
        parameterVersion: r.parameterVersion,
        maxIsEstimated: r.maxIsEstimated,
      ),
      FitnessUnavailable<T>(:final reason) => FitnessUnavailable(
        reason: reason,
        method: method,
        methodVersion: version,
        parameterVersion: r.parameterVersion,
        maxIsEstimated: r.maxIsEstimated,
      ),
    };

/// Test-Lastmodell: rechnet wie Edwards, andere Methode und Version.
class _OtherLoadModel extends LoadModel {
  const _OtherLoadModel();

  static const _inner = EdwardsTrimp();

  @override
  String get method => 'test-trimp';
  @override
  int get methodVersion => 9;
  @override
  AlgorithmCategory get category => AlgorithmCategory.heuristic;

  @override
  FitnessResult<TrimpResult> compute({
    required HeartRateBasis basis,
    required HeartRateResult heartRate,
    required MovementResult movement,
    required FitnessParameters p,
  }) => _relabel(
    _inner.compute(
      basis: basis,
      heartRate: heartRate,
      movement: movement,
      p: p,
    ),
    method,
    methodVersion,
  );
}

/// Test-Zonenmodell: rechnet wie die Reservezonen, andere Methode und Version.
class _OtherZones extends ReserveZoneModel {
  const _OtherZones();

  static const _inner = ReserveZones(reserve: HeartRateReserve());

  @override
  String get method => 'test-zones';
  @override
  int get methodVersion => 4;
  @override
  AlgorithmCategory get category => AlgorithmCategory.heuristic;

  @override
  FitnessResult<ReserveZonePlacement> zoneFor(
    HeartRateBasis basis,
    int bpm,
    FitnessParameters p,
  ) => _relabel(_inner.zoneFor(basis, bpm, p), method, methodVersion);

  @override
  FitnessResult<ReserveZoneTimes> timeInZones({
    required HeartRateBasis basis,
    required HeartRateResult heartRate,
    required MovementResult movement,
    required FitnessParameters p,
  }) => _relabel(
    _inner.timeInZones(
      basis: basis,
      heartRate: heartRate,
      movement: movement,
      p: p,
    ),
    method,
    methodVersion,
  );
}

/// Test-Reserve: `check` liefert immer einen Grund, auch bei vollständiger
/// Basis.
class _UnusableReserve extends HeartRateReserveModel {
  const _UnusableReserve();

  static const reason = UnavailableReason.missingMaxHeartRate;

  @override
  String get method => 'test-reserve';
  @override
  int get methodVersion => 3;
  @override
  AlgorithmCategory get category => AlgorithmCategory.heuristic;

  @override
  UnavailableReason? check(HeartRateBasis basis, FitnessParameters p) => reason;

  @override
  FitnessResult<double> relativeLoad(
    HeartRateBasis basis,
    int bpm,
    FitnessParameters p,
  ) => FitnessUnavailable(
    reason: reason,
    method: method,
    methodVersion: methodVersion,
    parameterVersion: p.parameterVersion,
  );
}

/// Zählendes Test-Zonenmodell: rechnet wie die Reservezonen (gleiche Methode
/// und Version) und zählt die Aufrufe von [timeInZones].
class _CountingZones extends ReserveZoneModel {
  _CountingZones();

  static const _inner = ReserveZones(reserve: HeartRateReserve());

  int timeInZonesCalls = 0;

  @override
  String get method => 'test-counting-zones';
  @override
  int get methodVersion => _inner.methodVersion;
  @override
  AlgorithmCategory get category => _inner.category;

  @override
  FitnessResult<ReserveZonePlacement> zoneFor(
    HeartRateBasis basis,
    int bpm,
    FitnessParameters p,
  ) => _inner.zoneFor(basis, bpm, p);

  @override
  FitnessResult<ReserveZoneTimes> timeInZones({
    required HeartRateBasis basis,
    required HeartRateResult heartRate,
    required MovementResult movement,
    required FitnessParameters p,
  }) {
    timeInZonesCalls++;
    return _inner.timeInZones(
      basis: basis,
      heartRate: heartRate,
      movement: movement,
      p: p,
    );
  }
}

AlgorithmRegistry _withLoadModel() => AlgorithmRegistry.standard()
  ..register(loadModelFamily, const _OtherLoadModel())
  ..setActive(loadModelFamily, 'test-trimp', 9);

AlgorithmRegistry _withZones() => AlgorithmRegistry.standard()
  ..register(reserveZonesFamily, const _OtherZones())
  ..setActive(reserveZonesFamily, 'test-zones', 4);

AlgorithmRegistry _withReserve() => AlgorithmRegistry.standard()
  ..register(heartRateReserveFamily, const _UnusableReserve())
  ..setActive(heartRateReserveFamily, 'test-reserve', 3);

Future<Map<String, ComputedValue>> _loadValues(RecalcWorld w, int id) async =>
    (await w.session.values.readRunValues(runLoadValueKeys))[id]!;

Iterable<String> get _zoneKeys => [
  for (var z = 1; z <= zoneValueCount; z++) zoneTimeValueKey(z),
  zoneBelowValueKey,
];

Future<ComputedValue> _runValue(RecalcWorld w, int id) async => (await w
    .session
    .values
    .readRunValues({vo2maxRunValueKey}))[id]![vo2maxRunValueKey]!;

void main() {
  late RecalcWorld w;
  setUp(() async => w = await RecalcWorld.create());

  test('Analyse rechnet mit dem aktiven Schätzer der Registry', () async {
    final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
    await w.calc(algorithms: _withOther()).calculateAfterRun(id);
    final v = await _runValue(w, id);
    expect((v.method, v.methodVersion), ('test-vo2max', 7));
    expect(v.value, isNotNull);
  });

  test('Standardbestückung: Analyse schreibt die Standardmethode', () async {
    final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
    await w.calc().calculateAfterRun(id);
    final v = await _runValue(w, id);
    const standard = SegmentVo2maxEstimator();
    expect(
      (v.method, v.methodVersion),
      (standard.method, standard.methodVersion),
    );
  });

  test('checkVersions mit dem Test-Schätzer: Angebot für Werte, die mit dem '
      'Standard gerechnet sind', () async {
    final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
    await w.calc().calculateAfterRun(id);
    // Mit dem Standard: kein Angebot.
    expect(await w.recalc().checkVersions(), isNull);
    final offer = await w.recalc(algorithms: _withOther()).checkVersions();
    expect(offer, isNotNull);
    expect(offer!.causes, {RecalculationCause.algorithmVersion});
  });

  test('checkVersions mit dem Test-Schätzer: kein Angebot für Werte, die mit '
      'ihm gerechnet sind', () async {
    final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
    final other = _withOther();
    await w.calc(algorithms: other).calculateAfterRun(id);
    expect(await w.recalc(algorithms: other).checkVersions(), isNull);
    // Zurück auf den Standard: jetzt ist der gespeicherte Wert veraltet.
    expect(await w.recalc().checkVersions(), isNotNull);
  });

  test('Bestätigen rechnet mit dem Test-Schätzer neu', () async {
    final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
    await w.calc().calculateAfterRun(id);
    final s = w.recalc(algorithms: _withOther());
    final offer = await s.checkVersions();
    await s.confirm(offer!);
    final v = await _runValue(w, id);
    expect((v.method, v.methodVersion), ('test-vo2max', 7));
    expect(await s.checkVersions(), isNull);
  });

  test('Wertberechnung nimmt jede Familie aus der Registry', () {
    final reg = _withOther();
    final c = w.calc(algorithms: reg);
    expect(c.vo2maxEstimator, same(reg.active(vo2maxEstimatorFamily)));
    expect(c.longTerm, same(reg.active(vo2maxLongTermFamily)));
    expect(c.efficiency, same(reg.active(aerobicEfficiencyFamily)));
    expect(c.highHeartRateTime, same(reg.active(highHeartRateTimeFamily)));
    expect(c.loadModel, same(reg.active(loadModelFamily)));
    expect(c.reserve, same(reg.active(heartRateReserveFamily)));
    expect(c.zones, same(reg.active(reserveZonesFamily)));
  });

  group('Lastmodell aus der Registry (Edwards-Profil)', () {
    test(
      'Lauf: trimp_run trägt Methode und Version des aktiven Modells',
      () async {
        final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
        await w.calc(algorithms: _withLoadModel()).calculateAfterRun(id);
        final t = (await _loadValues(w, id))[trimpRunValueKey]!;
        expect((t.method, t.methodVersion), ('test-trimp', 9));
        expect(t.value, isNotNull);
      },
    );

    test(
      'checkVersions: Angebot für einen TRIMP aus der Standardbestückung',
      () async {
        final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
        await w.calc().calculateAfterRun(id);
        expect(await w.recalc().checkVersions(), isNull);
        final offer = await w
            .recalc(algorithms: _withLoadModel())
            .checkVersions();
        expect(offer, isNotNull);
        expect(offer!.causes, {RecalculationCause.algorithmVersion});
      },
    );

    test(
      'checkVersions: kein Angebot für einen TRIMP aus dem Test-Modell',
      () async {
        final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
        final reg = _withLoadModel();
        await w.calc(algorithms: reg).calculateAfterRun(id);
        expect(await w.recalc(algorithms: reg).checkVersions(), isNull);
      },
    );

    test('Bestätigen: der TRIMP trägt das Test-Modell', () async {
      final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
      await w.calc().calculateAfterRun(id);
      final before = (await _loadValues(w, id))[trimpRunValueKey]!;
      expect(before.method, EdwardsTrimp.methodId);
      final s = w.recalc(algorithms: _withLoadModel());
      await s.confirm((await s.checkVersions())!);
      final t = (await _loadValues(w, id))[trimpRunValueKey]!;
      expect((t.method, t.methodVersion), ('test-trimp', 9));
      expect(t.value, closeTo(before.value!, 1e-9));
      expect(await s.checkVersions(), isNull);
    });

    test('aktives BanisterTrimp in loadModelFamily: StateError', () {
      final reg = AlgorithmRegistry.standard()
        ..setActive(
          loadModelFamily,
          BanisterTrimp.methodIdMale,
          const BanisterTrimp(LoadCoefficients.male).methodVersion,
        );
      expect(() => w.calc(algorithms: reg), throwsStateError);
    });
  });

  group('Zonenmodell aus der Registry', () {
    test(
      'Zonenzeiten eines neuen Laufs tragen das aktive Zonenmodell',
      () async {
        final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
        await w.calc(algorithms: _withZones()).calculateAfterRun(id);
        final v = await _loadValues(w, id);
        for (final k in _zoneKeys) {
          expect(
            (v[k]!.method, v[k]!.methodVersion),
            ('test-zones', 4),
            reason: k,
          );
          expect(v[k]!.value, isNotNull, reason: k);
        }
      },
    );

    test(
      'Lauf ohne Bewegungszeit: nicht verfügbar mit dem Test-Zonenmodell',
      () async {
        final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8), minutes: 0);
        await w.calc(algorithms: _withZones()).calculateAfterRun(id);
        final v = await _loadValues(w, id);
        for (final k in _zoneKeys) {
          expect(v[k]!.value, isNull, reason: k);
          expect(v[k]!.unavailableReason, UnavailableReason.noMovingTime);
          expect(
            (v[k]!.method, v[k]!.methodVersion),
            ('test-zones', 4),
            reason: k,
          );
        }
      },
    );

    test('Neuberechnung nach Basisänderung: nur der TRIMP, keine '
        'Zonenzeiten gerechnet (L11)', () async {
      final counting = _CountingZones();
      final reg = AlgorithmRegistry.standard()
        ..register(reserveZonesFamily, counting)
        ..setActive(
          reserveZonesFamily,
          counting.method,
          counting.methodVersion,
        );
      // Lauf mit TRIMP und VO2max-Laufwert.
      final full = await w.seedRun(DateTime.utc(2030, 2, 18, 8));
      await w.calc(algorithms: reg).calculateAfterRun(full);
      expect(counting.timeInZonesCalls, greaterThan(0));
      final fullValues = {
        for (final p in await w.session.values.read(ValueOwner.run(full)))
          p.original.key: p.original,
      };
      // Lauf nur mit TRIMP (ohne Laufwert).
      final trimpOnly = await w.seedRun(DateTime.utc(2030, 2, 19, 8));
      await w.session.values.createOriginals(ValueOwner.run(trimpOnly), [
        fullValues[trimpRunValueKey]!,
      ]);
      // Lauf ohne gespeicherten TRIMP (nur Laufwert).
      final noTrimp = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
      await w.session.values.createOriginals(ValueOwner.run(noTrimp), [
        fullValues[vo2maxRunValueKey]!,
      ]);
      final zonesBefore = {
        for (final k in _zoneKeys)
          k: (await _loadValues(w, full))[k]!.heartRateBasis!.maxBpm,
      };

      counting.timeInZonesCalls = 0;
      final s = w.recalc(algorithms: reg);
      await w.session.profile.save(profile180);
      final offer = await s.profileChanged(
        before: profile190,
        after: profile180,
      );
      await s.confirm(offer!);

      expect(counting.timeInZonesCalls, 0, reason: 'keine Zonenzeiten');
      for (final id in [full, trimpOnly]) {
        final t = (await _loadValues(w, id))[trimpRunValueKey]!;
        expect(t.heartRateBasis!.maxBpm, 180, reason: 'Lauf $id');
        expect(t.value, isNotNull, reason: 'Lauf $id');
        expect(t.dataFrom, (await w.session.runs.get(id))!.startedAt);
      }
      final stored = (await w.session.values.readRunValues(
        runLoadValueKeys,
      ))[noTrimp];
      expect(stored?[trimpRunValueKey], isNull, reason: 'kein TRIMP neu');
      expect({
        for (final k in _zoneKeys)
          k: (await _loadValues(w, full))[k]!.heartRateBasis!.maxBpm,
      }, zonesBefore);
      await s.dispose();
    });

    test('checkVersions: kein Angebot für Zonenzeiten (L11)', () async {
      final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
      await w.calc().calculateAfterRun(id);
      expect(await w.recalc(algorithms: _withZones()).checkVersions(), isNull);
    });
  });

  group('Reserve aus der Registry', () {
    Future<void> banister() async {
      await LoadSettings.writeCoefficients(
        w.session.settings,
        LoadCoefficients.male,
        at: w.clock.now(),
      );
      await LoadSettings.writeActiveProfile(
        w.session.settings,
        LoadProfile.banister,
        at: w.clock.now(),
      );
    }

    test('unbrauchbare Reserve: Banister nicht anwendbar', () async {
      await banister();
      final std = w.calc();
      final basis = await std.profileBasis();
      expect((await std.loadResolution(basis)).applicable, isTrue);
      final r = await w.calc(algorithms: _withReserve()).loadResolution(basis);
      expect(r.applicable, isFalse);
      expect(r.issues, [LoadProfileIssue.heartRateReserveUnusable]);
    });

    test('TRIMP nicht verfügbar mit dem Grund der Reserve', () async {
      await banister();
      final id = await w.seedRun(DateTime.utc(2030, 2, 20, 8));
      await w.calc(algorithms: _withReserve()).calculateAfterRun(id);
      final t = (await _loadValues(w, id))[trimpRunValueKey]!;
      expect(t.value, isNull);
      expect(t.unavailableReason, _UnusableReserve.reason);
      expect(t.method, BanisterTrimp.methodIdUnresolved);
    });
  });
}
