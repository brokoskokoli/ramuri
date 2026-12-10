// SPDX-License-Identifier: GPL-3.0-only
// Archiv: VO₂max-Laufwert aus Streckenstücken (PAR-252 bis PAR-254) hin und
// zurück. Die Stückzeilen (behalten, eingeschränkt, Ausreißer, nicht
// verwertbar, Art des Bezugswerts) kommen über die Zuordnung `segmentRowsOf`, werden
// mit echter Kryptografie exportiert und in eine leere App importiert. Danach
// sind Zeilen und Zusammenfassung gleich (docs/contracts/archive.md). Alle
// Daten sind synthetisch.

import 'dart:io';
import 'dart:typed_data';

import 'package:adapters/adapters.dart' hide ComputedValue;
import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import '../storage/support.dart' show testKey;

const String _password = 'synthetisches Testpasswort';

final _t0 = DateTime.utc(2030, 3, 2, 7);
final _t1 = _t0.add(const Duration(minutes: 40));

Vo2maxSegment _segment(
  int i,
  double? vo2max, {
  List<SegmentRule> rules = const [],
  bool limited = false,
  bool outlier = false,
}) {
  final from = _t0.add(Duration(seconds: 180 + 30 * i));
  return Vo2maxSegment(
    from: from,
    to: from.add(const Duration(seconds: 30)),
    speedMetersPerMinute: limited ? 125 : 200,
    meanHeartRate: vo2max == null ? null : 150,
    relativeLoad: vo2max == null ? null : 0.7,
    gradient: 0,
    gradientBasis: GradientBasis.belowThreshold,
    gpsMedianAccuracyMeters: 4.5,
    oxygenDemand: 43.5,
    vo2max: vo2max,
    rules: rules,
    limitedSpeed: limited,
    outlier: outlier,
  );
}

Vo2maxRunEstimate _estimate() => Vo2maxRunEstimate(
  result: AdvancedFitnessValue<double>(
    value: 50.25,
    metadata: FitnessValueMetadata(
      calculatedAt: _t1,
      dataFrom: _t0,
      dataTo: _t1,
      usableMeasurements: 3,
      dataSources: const {'heart_rate'},
      method: vo2maxSegmentsMethod,
      methodVersion: vo2maxSegmentsMethodVersion,
      parameterVersion: currentParameterVersion,
      tier: QualityTier.preliminary,
    ),
  ),
  segments: [
    _segment(0, 50),
    _segment(1, 50.5, limited: true),
    _segment(2, 66, outlier: true),
    _segment(3, null, rules: [SegmentRule.heartRateUnavailable]),
    _segment(4, 95, rules: [SegmentRule.implausible]),
    _segment(5, 50.25, rules: [SegmentRule.tooSlow, SegmentRule.lateRun]),
  ],
  reference: 51.5,
  referenceIsLongTerm: true,
  standardError: 0.14,
  maxIsEstimated: false,
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('Export und Reimport: Stückzeilen und Zusammenfassung gleich', () async {
    final key = testKey(12);
    final work = Directory.systemTemp.createTempSync('vo2archiv_');
    addTearDown(() => work.deleteSync(recursive: true));
    final source = await EncryptedStorage('${work.path}/source.db').open(key);
    addTearDown(() async {
      try {
        await source.close();
      } catch (_) {}
    });

    final run = await source.runs.create(startedAt: _t0);
    await source.runs.setState(
      run.id,
      RunState.finished,
      endedAt: _t1,
      endedUtcOffset: const Duration(hours: 1),
    );
    final estimate = _estimate();
    final value = toComputedValue(
      key: vo2maxRunValueKey,
      unit: vo2maxUnit,
      value: estimate.result,
      computedAt: _t1,
      sections: segmentRowsOf(estimate),
      heartRateBasis: const HeartRateBasis(maxBpm: 190, restingBpm: 55),
      preprocessingVersion: preprocessingChainVersion(),
    );
    await source.values.createOriginals(ValueOwner.run(run.id), [value]);

    final exportDir = Directory('${work.path}/exports')..createSync();
    final handoff = FakeFileHandoff()..directory = exportDir.path;
    final f = await ArchiveExporter(
      source: DriftArchiveSource((source as EncryptedStorageSession).database),
      handoff: handoff,
      clock: FakeClock(DateTime.utc(2030, 3, 5, 12)),
      cipherFactory: createArchiveCipherInWorker,
      pageSize: 3,
    ).export(password: _password);

    final activePath = '${work.path}/app/running_app.db';
    Directory('${work.path}/app').createSync();
    var target = await EncryptedStorage(activePath).open(key);
    addTearDown(() async {
      try {
        await target.close();
      } catch (_) {}
    });
    final files = FileDatabaseFiles(activePath);
    target = await ArchiveRestoreService(
      session: target,
      sink: DriftArchiveSink(
        storage: EncryptedStorage(files.importPath),
        key: () => Uint8List.fromList(key),
        files: files,
      ),
      files: files,
      cipherFactory: createArchiveCipherInWorker,
      clock: FakeClock(DateTime.utc(2030, 3, 5, 12)),
      reopen: () async => target = await EncryptedStorage(activePath).open(key),
      serialize: <T>(Future<T> Function() a) => a(),
    ).restore(path: f.path!, password: _password);

    final pair = (await target.values.read(ValueOwner.run(run.id)))
        .firstWhere((p) => p.original.key == vo2maxRunValueKey);
    final got = pair.original;
    expect(got.method, vo2maxSegmentsMethod);
    expect(got.value, 50.25);
    String row(ValueSection s) =>
        '${s.start.toIso8601String()}|${s.end.toIso8601String()}|'
        '${s.gpsMedianAccuracyMeters}|${s.weight}|${s.lateFactor}|'
        '${s.status.name}|${s.reasons}|${s.discard?.name}|'
        '${s.oxygenDemand}|${s.estimate}';
    expect(
      [for (final s in got.sections) row(s)],
      [for (final s in value.sections) row(s)],
    );
    // Ausreißer mit Schätzung und eigenem Grund, Art des Bezugswerts (ohne
    // Zahl) als letzte Zeile.
    expect(got.sections[2].reasons, [segmentOutlierReason]);
    expect(got.sections[2].estimate, 66);
    expect(got.sections.last.reasons, [segmentReferenceLongTermReason]);
    expect(got.sections.last.estimate, isNull);

    final a = Vo2maxSegmentSummary.of(value)!;
    final b = Vo2maxSegmentSummary.of(got)!;
    expect(
      (b.total, b.kept, b.outliers, b.unusable, b.referenceIsLongTerm),
      (a.total, a.kept, a.outliers, a.unusable, a.referenceIsLongTerm),
    );
    expect((b.total, b.kept, b.outliers, b.unusable), (6, 2, 1, 3));
    expect(b.unusableByRule, {
      SegmentRule.tooSlow: 1,
      SegmentRule.heartRateUnavailable: 1,
      SegmentRule.implausible: 1,
    });
    expect(b.referenceIsLongTerm, isTrue);
  });
}
