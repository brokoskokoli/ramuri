// WP24 C: Live-Seite der geführten Einheit (FR-0027, FR-0146, FR-0205): bleibt in hell und dunkel dunkel, Restzeit des
// Abschnitts, Soll/Ist, nächster Abschnitt, Pulshinweis nur nach PAR-107, Laufband, Pflichtanzeigen (FR-0026) daneben.
import 'dart:typed_data';

import 'package:core/core.dart';
import 'package:core/fakes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:running_app/features/run/live_map_page.dart'
    show liveMapRouteBuilds;
import 'package:running_app/features/run/live_run_view.dart';
import 'package:running_app/features/run/run_controller.dart';
import 'package:running_app/features/run/voice_texts.dart';
import 'package:running_app/features/sensors/run_heart_rate.dart';
import 'package:running_app/features/sensors/sensor_manager.dart';
import 'package:running_app/ui/format/unit_format.dart';
import 'package:running_app/l10n/app_localizations.dart';
import 'package:running_app/ui/ui.dart';

const _fmt = UnitFormatter(
  unit: DistanceUnit.kilometers,
  languageCode: 'de',
  distanceLabel: 'km',
  paceLabel: 'min/km',
  elevationLabel: 'm',
);

const _fmtEn = UnitFormatter(
  unit: DistanceUnit.kilometers,
  languageCode: 'en',
  distanceLabel: 'km',
  paceLabel: 'min/km',
  elevationLabel: 'm',
);

const _plan = [
  PlanSegment(kind: PlanSegmentKind.warmUp, minutes: 1),
  PlanSegment(
    kind: PlanSegmentKind.interval,
    minutes: 5,
    intensity: PlanTargetIntensity(
      paceFastSecondsPerKm: 270,
      paceSlowSecondsPerKm: 285,
      rpeMin: 7,
      rpeMax: 8,
      hrMinBpm: 150,
      hrMaxBpm: 170,
    ),
  ),
  PlanSegment(kind: PlanSegmentKind.recovery, minutes: 2),
];

/// Block unter 4 min mit Pulsgrenze (PAR-107: nie ein Pulshinweis).
const _short = [
  PlanSegment(
    kind: PlanSegmentKind.interval,
    minutes: 3,
    seconds: 230,
    intensity: PlanTargetIntensity(hrMaxBpm: 150),
  ),
];

class _World {
  _World({
    List<PlanSegment>? segments,
    bool belt = false,
    bool withHr = false,
    this.kind,
    this.easy = const [],
    this.autoPause,
    this.still = false,
    this.voice,
    this.voiceTexts,
  }) : clock = FakeClock(DateTime.utc(2031, 3, 1, 10)) {
    if (withHr) {
      hr = SensorManager(sensor: FakeHeartRateSensor(), clock: clock).beginRun()
        ..handle(const HeartRateConnected('s'));
    }
    _segments = segments;
    _belt = belt;
  }

  final FakeClock clock;
  final PlanUnitKind? kind;
  final List<EasyRunExposure> easy;
  final bool? autoPause;

  /// Der Läufer steht: immer derselbe Punkt (löst die Autopause aus).
  final bool still;
  final FakeVoice? voice;
  final VoiceTexts? voiceTexts;
  final location = FakeLocationSource();
  RunHeartRate? hr;
  late final RunController run;
  List<PlanSegment>? _segments;
  bool _belt = false;
  int _i = 0;

  Future<void> start() async {
    final session = await FakeStorage().open(Uint8List(32));
    run = RunController(
      algorithms: AlgorithmRegistry.standard(),
      clock: clock,
      storage: session,
      location: location,
      sensors: hr,
      guidedSegments: _segments,
      guidedKind: kind,
      voice: voice,
      voiceTexts: voiceTexts,
      initialAutoPause: autoPause,
      recentEasyRuns: (s, {required today}) async => easy,
      mode: _belt ? RunMode.treadmill : RunMode.gps,
      startBeltSpeedMetersPerSecond: _belt ? 3 : null,
    );
    await run.start();
  }

  Future<void> seconds(WidgetTester tester, int n, {int? bpm}) async {
    for (var k = 0; k < n; k++) {
      clock.advance(const Duration(seconds: 1));
      if (!_belt) {
        location.emit(
          LocationSample(
            time: clock.now(),
            latitude: 50 + (still ? 0 : _i++) * 0.000027,
            longitude: 8,
            accuracyMeters: 5,
          ),
        );
      }
      if (bpm != null) hr?.handle(HeartRateReading('s', clock.now(), bpm));
      await tester.pump(const Duration(seconds: 1));
    }
  }
}

Future<_World> _show(
  WidgetTester tester, {
  List<PlanSegment>? segments = _plan,
  bool dark = false,
  String lang = 'de',
  bool belt = false,
  bool withHr = false,
  PlanUnitKind? kind,
  List<EasyRunExposure> easy = const [],
  bool? autoPause,
  bool still = false,
  FakeVoice? voice,
  double width = 390,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  final w = _World(
    segments: segments,
    belt: belt,
    withHr: withHr,
    kind: kind,
    easy: easy,
    autoPause: autoPause,
    still: still,
    voice: voice,
    voiceTexts: voice == null
        ? null
        : VoiceTexts(lookupAppLocalizations(Locale(lang))),
  );
  _worlds.add(w);
  await w.start();
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(lang),
      theme: dark ? RamuriTheme.dark : RamuriTheme.light,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ListenableBuilder(
        listenable: w.run,
        builder: (context, _) => LiveRunView(
          controller: w.run,
          formatter: lang == 'de' ? _fmt : _fmtEn,
        ),
      ),
    ),
  );
  await tester.pump();
  return w;
}

Finder _k(String k) => find.byKey(Key(k));
String _t(WidgetTester tester, String k) =>
    tester.widget<Text>(_k(k)).data ?? '';

final _worlds = <_World>[];

/// Wie testWidgets; danach wird die Anzeige abgebaut und der Takt des Laufs beendet.
void _test(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (final w in _worlds) {
        w.run.dispose();
      }
      _worlds.clear();
      tester.view.reset();
    }
  });
}

void main() {
  for (final lang in ['de', 'en']) {
    _test('Sprachausgabe fehlt: Hinweis "run_banner_voice" mit Text ($lang)', (
      tester,
    ) async {
      final voice = FakeVoice()..isAvailable = false;
      final w = await _show(tester, lang: lang, voice: voice);
      await w.seconds(tester, 3);
      await tester.tap(_k('run_tab_1')); // Werte-Seite
      await tester.pumpAndSettle();
      expect(
        _t(tester, 'run_banner_voice'),
        lookupAppLocalizations(Locale(lang)).runVoiceUnavailable,
      );
    });
  }

  for (final lang in ['de', 'en']) {
    _test('Sprachausgabe fehlt: Hinweis auch auf der Einheit-Seite ($lang)', (
      tester,
    ) async {
      final voice = FakeVoice()..isAvailable = false;
      final w = await _show(tester, lang: lang, voice: voice);
      await w.seconds(tester, 3);
      // Einheit-Seite ist beim Start offen, kein Wischen.
      expect(
        _t(tester, 'guided_banner_voice'),
        lookupAppLocalizations(Locale(lang)).runVoiceUnavailable,
      );
    });
  }

  _test('Sprachausgabe vorhanden: kein Hinweis auf der Einheit-Seite', (
    tester,
  ) async {
    final w = await _show(tester, voice: FakeVoice());
    await w.seconds(tester, 3);
    expect(_k('guided_banner_voice'), findsNothing);
  });

  _test('Sprachausgabe vorhanden: kein Hinweis', (tester) async {
    final w = await _show(tester, voice: FakeVoice());
    await w.seconds(tester, 3);
    await tester.tap(_k('run_tab_1'));
    await tester.pumpAndSettle();
    expect(_k('run_banner_voice'), findsNothing);
  });

  for (final lang in ['de', 'en']) {
    for (final dark in [false, true]) {
      _test(
        'Seite bleibt dunkel, Restzeit, n von m ($lang, ${dark ? 'dunkel' : 'hell'})',
        (tester) async {
          final w = await _show(tester, lang: lang, dark: dark);
          await w.seconds(tester, 10);
          final l = lookupAppLocalizations(Locale(lang));
          expect(_t(tester, 'guided_remaining'), '0:50');
          expect(
            _t(tester, 'guided_section'),
            l.guidedLiveSection(1, 3, l.voiceSegmentWarmUp),
          );
          expect(_t(tester, 'guided_title'), l.guidedLiveTitle.toUpperCase());
          // Nächster Abschnitt: 5:00 Intervall.
          expect(_t(tester, 'guided_next'), '5:00 ${l.voiceSegmentInterval}');
          // FR-0205: dunkel in beiden Modi, Farben aus dem Theme.
          final ctx = tester.element(_k('guided_remaining'));
          expect(Theme.of(ctx).brightness, Brightness.dark);
          expect(
            RamuriColors.of(ctx).background,
            RamuriColors.night.background,
          );
          final bg = tester.widget<Material>(
            find
                .ancestor(
                  of: _k('guided_remaining'),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(bg.color, RamuriColors.night.background);
          // Ohne Soll im Aufwärmabschnitt.
          expect(_k('guided_no_target'), findsOneWidget);
          expect(_k('guided_hr_hint'), findsNothing);
        },
      );
    }
  }

  for (final dark in [false, true]) {
    _test('Führungsseite randlos dunkel hinter Status- und Navigationsleiste, '
        'Reiter-Kapsel dunkel (${dark ? 'dunkel' : 'hell'})', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 40);
      tester.view.viewPadding = const FakeViewPadding(top: 30, bottom: 40);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final w = await _show(tester, dark: dark);
      await w.seconds(tester, 2);
      final bg = find
          .ancestor(of: _k('guided_remaining'), matching: find.byType(Material))
          .first;
      expect(tester.getRect(bg), const Offset(0, 0) & const Size(390, 844));
      expect(tester.widget<Material>(bg).color, RamuriColors.night.background);
      // Inhalt bleibt unter der Statusleiste.
      expect(tester.getTopLeft(_k('guided_remaining')).dy, greaterThan(30));
      final capsule = tester
          .widgetList<DecoratedBox>(
            find.ancestor(
              of: _k('run_tab_0'),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((b) => (b.decoration as BoxDecoration).color);
      expect(capsule, contains(RamuriColors.night.surface));
      expect(capsule, isNot(contains(RamuriColors.light.surface)));
      // Werte-Seite: Inhalt und Reiter unter der Statusleiste, Steuerung über
      // der Navigationsleiste (SafeArea um die Werte, Abstand der Reiter).
      await tester.tap(_k('run_tab_1'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(_k('run_time')).dy, greaterThanOrEqualTo(30));
      expect(
        tester.getTopLeft(_k('run_tab_1')).dy,
        greaterThanOrEqualTo(30 + 16),
      );
      expect(
        tester.getBottomLeft(_k('run_pause')).dy,
        lessThanOrEqualTo(844 - 40),
      );
    });
  }

  _test('Abschnittswechsel: Zähler, Soll (Pace, RPE, Puls), Danach', (
    tester,
  ) async {
    final w = await _show(tester);
    await w.seconds(tester, 61);
    expect(_t(tester, 'guided_section'), 'Abschnitt 2 von 3 · Intervall');
    expect(_t(tester, 'guided_remaining'), '4:59');
    expect(_t(tester, 'guided_target_0'), 'Pace 4:30 bis 4:45 min/km');
    expect(_t(tester, 'guided_target_1'), 'Anstrengung 7 bis 8 von 10');
    expect(_t(tester, 'guided_target_2'), 'Puls 150 bis 170 bpm');
    expect(_t(tester, 'guided_next'), '2:00 Trabpause');
    await w.seconds(tester, 300);
    expect(_t(tester, 'guided_section'), 'Abschnitt 3 von 3 · Trabpause');
    expect(_k('guided_next'), findsNothing); // letzter Abschnitt
    await w.seconds(tester, 120);
    expect(_k('guided_done'), findsOneWidget); // alle durch
    expect(_k('guided_remaining'), findsNothing);
  });

  _test('Pulshinweis erst nach 3 min im Abschnitt und 30 s über der Grenze', (
    tester,
  ) async {
    final w = await _show(tester, withHr: true);
    await w.seconds(tester, 60 + 179, bpm: 175); // 2:59 im Block
    expect(_k('guided_hr_hint'), findsNothing);
    await w.seconds(tester, 1, bpm: 175); // 3:00: über der Grenze seit 0 s
    expect(_k('guided_hr_hint'), findsNothing);
    await w.seconds(tester, 29, bpm: 175); // 29 s darüber
    expect(_k('guided_hr_hint'), findsNothing);
    await w.seconds(tester, 1, bpm: 175); // 30 s darüber (PAR-107)
    expect(_t(tester, 'guided_hr_hint'), contains('175 bpm'));
    await w.seconds(tester, 1, bpm: 165); // im Bereich
    expect(_k('guided_hr_hint'), findsNothing);
  });

  // Obere Grenze 170, Block ab 1:00; ab 4:00 darf der Hinweis kommen, 30 s
  // darüber ab 4:30. Danach jeweils ein Hinweis zeigen, dann den Fall ändern.
  Future<_World> hinted(
    WidgetTester tester, {
    List<EasyRunExposure>? easy,
  }) async {
    final w = await _show(tester, withHr: true, easy: easy ?? const []);
    await w.seconds(tester, 60 + 179, bpm: 175);
    return w;
  }

  _test('Puls genau auf der Grenze: kein Hinweis (PAR-107)', (tester) async {
    final w = await hinted(tester);
    await w.seconds(tester, 40, bpm: 170); // bpm == max
    expect(_k('guided_hr_hint'), findsNothing);
    await w.seconds(tester, 40, bpm: 171);
    expect(_k('guided_hr_hint'), findsOneWidget);
  });

  _test('Pause: kein Pulshinweis, auch bei hohem Puls (PAR-107)', (
    tester,
  ) async {
    final w = await hinted(tester);
    await w.seconds(tester, 40, bpm: 175);
    expect(_k('guided_hr_hint'), findsOneWidget);
    await tester.tap(_k('run_pause').hitTestable());
    await tester.pump();
    await w.seconds(tester, 5, bpm: 175);
    expect(_k('guided_paused'), findsOneWidget);
    expect(_k('guided_hr_hint'), findsNothing);
  });

  _test('Gehpausen-Umstellung: Seite zeigt keinen Pulshinweis (PAR-107)', (
    tester,
  ) async {
    const above = EasyRunExposure(
      aboveUpper: Duration(minutes: 30),
      known: Duration(minutes: 30),
    );
    final w = await hinted(tester, easy: const [above, above, above]);
    await w.seconds(tester, 60, bpm: 175);
    expect(w.run.guidedPulseHintsSuppressed, isTrue);
    expect(_k('guided_hr_hint'), findsNothing);
  });

  _test('Karte zeichnet nur auf der Karten-Seite, nicht auf der Werte-Seite', (
    tester,
  ) async {
    final w = await _show(tester);
    await tester.tap(_k('run_tab_1')); // Werte
    await tester.pumpAndSettle();
    final builds = liveMapRouteBuilds;
    await w.seconds(tester, 30);
    expect(liveMapRouteBuilds, builds, reason: 'Werte-Seite: keine Strecke');
    await tester.tap(_k('run_tab_2')); // Karte
    await tester.pumpAndSettle();
    expect(liveMapRouteBuilds, greaterThan(builds));
  });

  _test('Kopfzeile nennt die Art der Einheit', (tester) async {
    await _show(tester, kind: PlanUnitKind.tempo);
    expect(_t(tester, 'guided_title'), 'TEMPODAUERLAUF');
  });

  _test('Autopause: Seite sagt, warum die Restzeit steht', (tester) async {
    final w = await _show(tester, autoPause: true, still: true);
    await w.seconds(tester, 20);
    expect(w.run.phase, RecordingPhase.autoPaused);
    expect(_k('guided_paused'), findsOneWidget);
  });

  _test('Block unter 4 min: nie ein Pulshinweis (PAR-107)', (tester) async {
    final w = await _show(tester, segments: _short, withHr: true);
    await w.seconds(tester, 215, bpm: 190); // weit nach 3 min im Abschnitt
    expect(_k('guided_remaining'), findsOneWidget);
    expect(_k('guided_hr_hint'), findsNothing);
  });

  _test('Pause hält den Abschnitt, Weiter und Beenden erreichbar', (
    tester,
  ) async {
    final w = await _show(tester);
    await w.seconds(tester, 20);
    await tester.tap(_k('run_pause').hitTestable());
    await tester.pump();
    expect(_k('guided_paused'), findsOneWidget);
    final frozen = _t(tester, 'guided_remaining');
    w.clock.advance(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 30));
    expect(_t(tester, 'guided_remaining'), frozen);
    expect(_k('run_finish').hitTestable(), findsOneWidget);
    await tester.tap(_k('run_resume').hitTestable());
    await tester.pump();
    expect(_k('guided_paused'), findsNothing);
  });

  _test(
    'Pflichtanzeigen (FR-0026) auf der Werte-Seite erreichbar, Touchziele 48 dp',
    (tester) async {
      final w = await _show(tester);
      await w.seconds(tester, 5);
      for (final k in ['run_pause', 'run_lap']) {
        final s = tester.getSize(_k(k).hitTestable());
        expect(s.width, greaterThanOrEqualTo(48));
        expect(s.height, greaterThanOrEqualTo(48));
      }
      for (var i = 0; i < 3; i++) {
        final s = tester.getSize(_k('run_tab_$i'));
        expect(s.height, greaterThanOrEqualTo(48), reason: 'Reiter $i');
      }
      await tester.tap(_k('run_tab_1'));
      await tester.pumpAndSettle();
      for (final k in ['run_time', 'run_pace', 'run_pause']) {
        expect(_k(k).hitTestable(), findsOneWidget, reason: k);
      }
      await tester.tap(_k('run_tab_2'));
      await tester.pumpAndSettle();
      expect(_k('run_page_map'), findsOneWidget);
      await tester.tap(_k('run_tab_0'));
      await tester.pumpAndSettle();
      expect(_k('guided_remaining').hitTestable(), findsOneWidget);
    },
  );

  _test('GPS-Status (FR-0026) bleibt auf der Werte-Seite sichtbar', (
    tester,
  ) async {
    await _show(tester); // noch keine Position: Suche läuft
    await tester.tap(_k('run_tab_1'));
    await tester.pumpAndSettle();
    expect(_k('run_gps').hitTestable(), findsOneWidget);
  });

  _test('Laufband: Bandgeschwindigkeit als Ist, keine Karte', (tester) async {
    final w = await _show(tester, belt: true);
    await w.seconds(tester, 10);
    expect(_t(tester, 'guided_remaining'), '0:50');
    expect(_t(tester, 'guided_now'), '10,8 km/h');
    expect(_k('run_tab_1'), findsOneWidget); // Werte
    expect(_k('run_tab_2'), findsNothing); // keine Karte
    await tester.tap(_k('run_tab_1'));
    await tester.pumpAndSettle();
    expect(_k('run_time').hitTestable(), findsOneWidget);
  });

  _test('Ist im GPS-Lauf ist die aktuelle Pace', (tester) async {
    final w = await _show(tester);
    await w.seconds(tester, 15);
    expect(_t(tester, 'guided_now'), contains('min/km'));
  });

  _test('Freier Lauf unverändert: keine Einheiten-Seite', (tester) async {
    final w = await _show(tester, segments: null);
    await w.seconds(tester, 5);
    expect(_k('guided_title'), findsNothing);
    expect(_k('run_tab_1'), findsOneWidget); // Karte
    expect(_k('run_tab_2'), findsNothing);
    expect(_k('run_time').hitTestable(), findsOneWidget);
  });

  group('Abschnitt überspringen (FR-0218)', () {
    for (final lang in ['de', 'en']) {
      for (final dark in [false, true]) {
        _test('Knopf: sichtbar, 48 dp, Semantik-Label, 360 dp, Schrift 1,3 '
            '($lang, ${dark ? 'dunkel' : 'hell'})', (tester) async {
          final semantics = tester.ensureSemantics();
          final w = await _show(
            tester,
            lang: lang,
            dark: dark,
            width: 360,
            textScale: 1.3,
          );
          await w.seconds(tester, 3);
          final l = lookupAppLocalizations(Locale(lang));
          expect(_k('guided_skip'), findsOneWidget);
          final size = tester.getSize(_k('guided_skip'));
          expect(size.width, greaterThanOrEqualTo(48));
          expect(size.height, greaterThanOrEqualTo(48));
          expect(find.bySemanticsLabel(l.guidedLiveSkip), findsOneWidget);
          expect(tester.takeException(), isNull);
          // Auch in der Pause, neben „Weiter“ und „Beenden“.
          await tester.tap(_k('run_pause'));
          await tester.pump();
          expect(_k('guided_skip'), findsOneWidget);
          expect(_k('run_resume'), findsOneWidget);
          expect(
            tester.getSize(_k('guided_skip')).height,
            greaterThanOrEqualTo(48),
          );
          expect(tester.takeException(), isNull);
          semantics.dispose();
        });
      }
    }

    for (final lang in ['de', 'en']) {
      _test('Sprung ohne Rückfrage, Hinweis mit „Rückgängig“ ($lang)', (
        tester,
      ) async {
        final w = await _show(tester, lang: lang);
        await w.seconds(tester, 10);
        final l = lookupAppLocalizations(Locale(lang));
        await tester.tap(_k('guided_skip'));
        await tester.pump();
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(l.guidedLiveSkipped), findsOneWidget);
        expect(find.text(l.guidedLiveSkipUndo), findsOneWidget);
        // Intervall mit voller Dauer.
        expect(
          _t(tester, 'guided_section'),
          l.guidedLiveSection(2, 3, l.voiceSegmentInterval),
        );
        expect(_t(tester, 'guided_remaining'), '5:00');
        await w.seconds(tester, 2);
        await tester.tap(_k('guided_skip_undo'));
        await tester.pump();
        // Aufwärmen wie ohne Sprung: 60 − 12 s.
        expect(
          _t(tester, 'guided_section'),
          l.guidedLiveSection(1, 3, l.voiceSegmentWarmUp),
        );
        expect(_t(tester, 'guided_remaining'), '0:48');
        expect(w.run.guidedSkips, isEmpty);
      });
    }

    _test('nach Ablauf des Hinweises bleibt der Sprung', (tester) async {
      final w = await _show(tester);
      await w.seconds(tester, 10);
      await tester.tap(_k('guided_skip'));
      await tester.pump();
      expect(_k('guided_skipped'), findsOneWidget);
      await w.seconds(tester, 6);
      await tester.pumpAndSettle();
      expect(_k('guided_skipped'), findsNothing);
      expect(_k('guided_skip_undo'), findsNothing);
      expect(w.run.guidedSkips, hasLength(1));
      expect(_t(tester, 'guided_remaining'), '4:54');
    });

    _test('zwei Sprünge: „Rückgängig“ nimmt nur den letzten zurück', (
      tester,
    ) async {
      final w = await _show(tester);
      final l = lookupAppLocalizations(const Locale('de'));
      await w.seconds(tester, 5);
      await tester.tap(_k('guided_skip'));
      await tester.pump();
      await w.seconds(tester, 1);
      await tester.tap(_k('guided_skip'));
      await tester.pump();
      // Der neue Hinweis ersetzt den alten (Aus- und Einblenden).
      await tester.pumpAndSettle();
      expect(
        _t(tester, 'guided_section'),
        l.guidedLiveSection(3, 3, l.voiceSegmentRecovery),
      );
      await tester.tap(_k('guided_skip_undo'));
      await tester.pump();
      expect(w.run.guidedSkips, hasLength(1));
      expect(
        _t(tester, 'guided_section'),
        l.guidedLiveSection(2, 3, l.voiceSegmentInterval),
      );
    });

    _test('letzter Abschnitt übersprungen: fertig, Knopf weg, Lauf läuft', (
      tester,
    ) async {
      final w = await _show(tester);
      await w.seconds(tester, 3);
      for (var i = 0; i < 3; i++) {
        await tester.tap(_k('guided_skip'));
        await tester.pump();
      }
      expect(_k('guided_done'), findsOneWidget);
      expect(_k('guided_skip'), findsNothing);
      final before = w.run.snapshot.movingTime!;
      await w.seconds(tester, 5);
      expect(w.run.phase, RecordingPhase.running);
      expect(w.run.snapshot.movingTime!, greaterThan(before));
      expect(_k('guided_skip'), findsNothing);
      // Rückgängig holt den letzten Abschnitt zurück, samt Knopf.
      await tester.tap(_k('guided_skip_undo'));
      await tester.pump();
      expect(_k('guided_done'), findsNothing);
      expect(_k('guided_skip'), findsOneWidget);
    });
  });
}
