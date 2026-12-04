import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:test/test.dart';

const _std = PpgCameraRef('0');
const _second = PpgCameraRef('2', '4');
const _broken = PpgCameraRef('3');

const _cameras = [
  PpgCameraInfo(ref: _std, focalLengthMm: 4.2, isDefault: true),
  PpgCameraInfo(ref: _second, focalLengthMm: 2.1),
  PpgCameraInfo(ref: _broken, unusable: PpgCameraUnusable.noFlash),
];

void main() {
  group('PpgCameraRef', () {
    test('gleich, wenn beide Felder gleich sind', () {
      expect(const PpgCameraRef('2', '4'), const PpgCameraRef('2', '4'));
      expect(const PpgCameraRef('2'), isNot(const PpgCameraRef('2', '4')));
      expect(const PpgCameraRef('2', '4'), isNot(const PpgCameraRef('2', '5')));
      expect(
        const PpgCameraRef('2', '4').hashCode,
        const PpgCameraRef('2', '4').hashCode,
      );
    });

    test('gespeicherte Form hin und zurück; Unpassendes ist keine Wahl', () {
      expect(_std.key, '0');
      expect(_second.key, '2/4');
      expect(PpgCameraRef.parse('0'), _std);
      expect(PpgCameraRef.parse('2/4'), _second);
      for (final bad in [null, '', '/', '2/', '/4', '1/2/3']) {
        expect(PpgCameraRef.parse(bad), isNull, reason: '$bad');
      }
    });

    test('toString nennt keine Kennung', () {
      expect(_second.toString(), isNot(contains('2')));
      expect(_cameras[1].toString(), isNot(contains('2')));
    });
  });

  group('resolvePpgCamera', () {
    PpgCameraRef? resolve({
      bool dev = true,
      PpgCameraRef? manual,
      PpgCameraRef? auto,
      List<PpgCameraInfo> cameras = _cameras,
    }) => resolvePpgCamera(
      cameras: cameras,
      developerMode: dev,
      manual: manual,
      auto: auto,
    );

    test('Entwicklermodus an, gültige Wahl von Hand: diese', () {
      expect(resolve(manual: _second), _second);
      expect(resolve(manual: _second, auto: _std), _second);
    });

    test('Entwicklermodus aus: Wahl von Hand gilt nicht', () {
      expect(resolve(dev: false, manual: _second), isNull);
      expect(resolve(dev: false, manual: _second, auto: _std), _std);
    });

    test('Wahl von Hand nicht mehr vorhanden: Suche, sonst Standard', () {
      const gone = PpgCameraRef('9');
      expect(resolve(manual: gone), isNull);
      expect(resolve(manual: gone, auto: _second), _second);
    });

    test('Wahl von Hand nicht nutzbar: Suche, sonst Standard', () {
      expect(resolve(manual: _broken), isNull);
      expect(resolve(manual: _broken, auto: _second), _second);
    });

    test('Ergebnis der Suche vorhanden und nutzbar: dieses', () {
      expect(resolve(auto: _second), _second);
      expect(resolve(dev: false, auto: _second), _second);
    });

    test('Ergebnis der Suche fehlt oder nicht nutzbar: Standard', () {
      expect(resolve(auto: const PpgCameraRef('9')), isNull);
      expect(resolve(auto: _broken), isNull);
    });

    test('nichts gespeichert: Standard', () {
      expect(resolve(), isNull);
      expect(resolve(dev: false), isNull);
      expect(resolve(manual: _second, cameras: const []), isNull);
    });
  });

  group('SettingsPpgCameraChoiceStore', () {
    late StorageSession session;
    late SettingsPpgCameraChoiceStore store;
    setUp(() async {
      session = await FakeStorage().open(Uint8List(32));
      store = SettingsPpgCameraChoiceStore(
        session.settings,
        FakeClock(DateTime.utc(2026, 11, 18, 7)),
      );
    });

    test('lesen, setzen, löschen (beide Einträge getrennt)', () async {
      expect(await store.readManual(), isNull);
      expect(await store.readAuto(), isNull);
      await store.setManual(_second);
      await store.setAuto(_std);
      expect(await store.readManual(), _second);
      expect(await store.readAuto(), _std);
      expect(await session.settings.get(SettingKeys.ppgCameraManual), '2/4');
      expect(await session.settings.get(SettingKeys.ppgCameraAuto), '0');
      await store.setManual(null);
      expect(await store.readManual(), isNull);
      expect(await store.readAuto(), _std);
      await store.setAuto(null);
      expect(await store.readAuto(), isNull);
    });

    test('Alles löschen setzt beide zurück', () async {
      await store.setManual(_second);
      await store.setAuto(_std);
      await session.deleteAll();
      expect(await store.readManual(), isNull);
      expect(await store.readAuto(), isNull);
    });

    test('kein Archivinhalt', () {
      expect(archiveExcludedSettingKeys, contains(SettingKeys.ppgCameraManual));
      expect(archiveExcludedSettingKeys, contains(SettingKeys.ppgCameraAuto));
    });
  });

  group('SettingsPpgCameraDiagnosticsStore (FR-0217)', () {
    late StorageSession session;
    late SettingsPpgCameraDiagnosticsStore store;
    setUp(() async {
      session = await FakeStorage().open(Uint8List(32));
      store = SettingsPpgCameraDiagnosticsStore(
        session.settings,
        FakeClock(DateTime.utc(2026, 11, 18, 7)),
      );
    });

    const all = PpgCameraDiagnostic.values;
    const standard = {
      PpgCameraDiagnostic.noiseReductionOff,
      PpgCameraDiagnostic.edgeOff,
      PpgCameraDiagnostic.tonemapLinear,
      PpgCameraDiagnostic.shadingOff,
    };

    Future<void> raw(PpgCameraDiagnostic d, String v) => session.settings.set(
      ppgDiagnosticSettingKey(d),
      v,
      at: DateTime.utc(2026),
    );

    test('Standard: reduzierte Bildverarbeitung, Weißabgleich nicht fest', () {
      expect(ppgCameraDiagnosticsDefault, standard);
      expect(
        ppgCameraDiagnosticsDefault,
        isNot(contains(PpgCameraDiagnostic.awbFixed)),
      );
    });

    test('nichts gespeichert: read() = Standard', () async {
      expect(await store.read(), standard);
    });

    test('je Schalter: 1 an, 0 aus, leer und ungültig wie Standard', () async {
      for (final d in all) {
        final rest = {...standard}..remove(d);
        await raw(d, '1');
        expect(await store.read(), {...rest, d}, reason: '${d.wire} = 1');
        await raw(d, '0');
        expect(await store.read(), rest, reason: '${d.wire} = 0');
        await raw(d, '');
        expect(await store.read(), standard, reason: '${d.wire} leer');
        await raw(d, 'x');
        expect(await store.read(), standard, reason: '${d.wire} = x');
        await raw(d, 'true');
        expect(await store.read(), standard, reason: '${d.wire} = true');
      }
    });

    test('set schreibt 1 bzw. 0, je Schalter getrennt', () async {
      for (final d in all) {
        await store.set(d, on: true);
        expect(await session.settings.get('ppg.diag.${d.wire}'), '1');
        await store.set(d, on: false);
        expect(await session.settings.get('ppg.diag.${d.wire}'), '0');
      }
      expect(await store.read(), isEmpty);
      await store.set(PpgCameraDiagnostic.edgeOff, on: true);
      await store.set(PpgCameraDiagnostic.awbFixed, on: true);
      expect(await store.read(), {
        PpgCameraDiagnostic.edgeOff,
        PpgCameraDiagnostic.awbFixed,
      });
    });

    test('reset(): alle Schalter leer, read() = Standard', () async {
      for (final d in all) {
        await store.set(d, on: !standard.contains(d));
      }
      expect(await store.read(), {PpgCameraDiagnostic.awbFixed});
      await store.reset();
      expect(await store.read(), standard);
      for (final d in all) {
        expect(await session.settings.get(ppgDiagnosticSettingKey(d)), '');
      }
    });

    test('Schlüssel ppg.diag.*', () {
      expect(
        [for (final d in all) ppgDiagnosticSettingKey(d)],
        [
          'ppg.diag.noise_reduction_off',
          'ppg.diag.edge_off',
          'ppg.diag.awb_fixed',
          'ppg.diag.tonemap_linear',
          'ppg.diag.shading_off',
        ],
      );
    });

    test('Alles löschen setzt alle zurück (Standard)', () async {
      for (final d in all) {
        await store.set(d, on: !standard.contains(d));
      }
      await session.deleteAll();
      expect(await store.read(), standard);
    });

    test('kein Archivinhalt', () {
      for (final d in all) {
        expect(
          archiveExcludedSettingKeys,
          contains(ppgDiagnosticSettingKey(d)),
          reason: d.name,
        );
      }
    });

    group('ppgCameraDiagnosticsFor', () {
      test(
        'ohne Entwicklermodus Standard, auch wenn anders gespeichert',
        () async {
          for (final d in all) {
            await store.set(d, on: !standard.contains(d));
          }
          for (final isp in [true, false]) {
            final r = await ppgCameraDiagnosticsFor(
              developerMode: () async => false,
              store: store,
              ispFrames: isp,
            );
            expect(r.diagnostics, standard);
            expect(r.ispFrames, isFalse);
          }
        },
      );

      test(
        'Entwicklermodus: gespeicherte Schalter, ISP nur auf Wunsch',
        () async {
          var r = await ppgCameraDiagnosticsFor(
            developerMode: () async => true,
            store: store,
            ispFrames: true,
          );
          expect(r.diagnostics, standard);
          expect(r.ispFrames, isTrue);
          for (final d in all) {
            await store.set(d, on: false);
          }
          r = await ppgCameraDiagnosticsFor(
            developerMode: () async => true,
            store: store,
            ispFrames: true,
          );
          expect(r.diagnostics, isEmpty);
          expect(r.ispFrames, isTrue);
          r = await ppgCameraDiagnosticsFor(
            developerMode: () async => true,
            store: store,
            ispFrames: false,
          );
          expect(r.diagnostics, isEmpty);
          expect(r.ispFrames, isFalse);
        },
      );

      test('Lesefehler Entwicklermodus: Standard ohne ISP', () async {
        for (final d in all) {
          await store.set(d, on: false);
        }
        final r = await ppgCameraDiagnosticsFor(
          developerMode: () async => throw StateError('x'),
          store: store,
          ispFrames: true,
        );
        expect(r.diagnostics, standard);
        expect(r.ispFrames, isFalse);
      });

      test('Lesefehler Schalter: Standard ohne ISP', () async {
        final r = await ppgCameraDiagnosticsFor(
          developerMode: () async => true,
          store: _ThrowingDiagnosticsStore(),
          ispFrames: true,
        );
        expect(r.diagnostics, standard);
        expect(r.ispFrames, isFalse);
      });
    });
  });

  group('choosePpgCamera', () {
    late StorageSession session;
    late SettingsPpgCameraChoiceStore store;
    late FakePpgCamera camera;
    var dev = false;
    setUp(() async {
      session = await FakeStorage().open(Uint8List(32));
      store = SettingsPpgCameraChoiceStore(
        session.settings,
        FakeClock(DateTime.utc(2026, 11, 18, 7)),
      );
      camera = FakePpgCamera()..cameraList = _cameras;
      dev = false;
    });

    Future<PpgCameraRef?> choose() => choosePpgCamera(
      camera: camera,
      developerMode: () async => dev,
      choice: store,
    );

    test('nichts gespeichert: Standard, ohne die Kameras abzufragen', () async {
      dev = true;
      expect(await choose(), isNull);
      expect(camera.camerasCount, 0);
    });

    test('ohne Entwicklermodus zählt die Wahl von Hand nicht', () async {
      await store.setManual(_second);
      expect(await choose(), isNull);
      expect(camera.camerasCount, 0);
      dev = true;
      expect(await choose(), _second);
    });

    test('Ergebnis der Suche gilt auch ohne Entwicklermodus', () async {
      await store.setAuto(_second);
      expect(await choose(), _second);
    });

    test('Fehler beim Lesen: Standard', () async {
      dev = true;
      await store.setManual(_second);
      expect(
        await choosePpgCamera(
          camera: camera,
          developerMode: () async => throw StateError('x'),
          choice: store,
        ),
        isNull,
      );
    });
  });

  group('ppgCameraFinderNeeded (FR-0220)', () {
    const one = [
      PpgCameraInfo(ref: _std, isDefault: true),
      PpgCameraInfo(ref: _broken, unusable: PpgCameraUnusable.noFlash),
    ];
    const two = [
      PpgCameraInfo(ref: _std, isDefault: true),
      PpgCameraInfo(ref: _second),
    ];
    bool needed({
      List<PpgCameraInfo> cameras = _cameras,
      bool dev = false,
      PpgCameraRef? manual,
      PpgCameraRef? auto,
    }) => ppgCameraFinderNeeded(
      cameras: cameras,
      developerMode: dev,
      manual: manual,
      auto: auto,
    );

    test('mehr als eine nutzbare Kamera, kein Ergebnis: Suche', () {
      expect(needed(), isTrue);
      expect(needed(cameras: two), isTrue);
    });

    test(
      'nur eine nutzbare Kamera (eine weitere nicht nutzbar): keine Suche',
      () {
        expect(needed(cameras: one), isFalse);
        expect(needed(cameras: const []), isFalse);
      },
    );

    test(
      'gültiges Ergebnis der Suche: keine Suche (auch die Standardkamera)',
      () {
        expect(needed(auto: _second), isFalse);
        expect(needed(auto: _std), isFalse);
      },
    );

    test('Ergebnis verschwunden oder nicht nutzbar: Suche', () {
      expect(needed(auto: const PpgCameraRef('9')), isTrue);
      expect(needed(auto: _broken), isTrue);
    });

    test('Entwicklermodus mit gültiger Wahl von Hand: keine Suche', () {
      expect(needed(dev: true, manual: _second), isFalse);
    });

    test('Wahl von Hand ohne Entwicklermodus oder ungültig: Suche', () {
      expect(needed(manual: _second), isTrue);
      expect(needed(dev: true, manual: _broken), isTrue);
      expect(needed(dev: true, manual: const PpgCameraRef('9')), isTrue);
    });
  });

  group('needsPpgCameraFinder', () {
    late SettingsPpgCameraChoiceStore store;
    late FakePpgCamera camera;
    setUp(() async {
      final session = await FakeStorage().open(Uint8List(32));
      store = SettingsPpgCameraChoiceStore(
        session.settings,
        FakeClock(DateTime.utc(2026, 11, 18, 7)),
      );
      camera = FakePpgCamera()..cameraList = _cameras;
    });

    test('liest Kameras und Wahl', () async {
      expect(
        await needsPpgCameraFinder(
          camera: camera,
          developerMode: () async => false,
          choice: store,
        ),
        isTrue,
      );
      await store.setAuto(_second);
      expect(
        await needsPpgCameraFinder(
          camera: camera,
          developerMode: () async => false,
          choice: store,
        ),
        isFalse,
      );
    });

    test('Wahl von Hand zählt nur im Entwicklermodus', () async {
      await store.setManual(_second);
      expect(
        await needsPpgCameraFinder(
          camera: camera,
          developerMode: () async => false,
          choice: store,
        ),
        isTrue,
      );
      expect(
        await needsPpgCameraFinder(
          camera: camera,
          developerMode: () async => true,
          choice: store,
        ),
        isFalse,
      );
    });

    test('Fehler beim Lesen: keine Suche', () async {
      expect(
        await needsPpgCameraFinder(
          camera: camera,
          developerMode: () async => throw StateError('x'),
          choice: store,
        ),
        isFalse,
      );
    });
  });
}

class _ThrowingDiagnosticsStore implements PpgCameraDiagnosticsStore {
  @override
  Future<Set<PpgCameraDiagnostic>> read() async => throw StateError('x');

  @override
  Future<void> set(PpgCameraDiagnostic diagnostic, {required bool on}) async =>
      throw StateError('x');

  @override
  Future<void> reset() async => throw StateError('x');
}
