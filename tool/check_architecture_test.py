#!/usr/bin/env python3
"""Selbsttest für tool/check_architecture.py. Aufruf: check_architecture_test.py [Repo-Wurzel]

Baut kleine Beispielbäume (core-Module unter app/packages/core/lib/src/, Features unter app/lib/features/) und prüft
sie mit einer Kopie des Skripts, deren Grundlinien auf den Wert des Falls gesetzt sind. Jeder Fall erwartet grün oder
rot mit einer bestimmten Meldung. Zuletzt läuft das echte Skript auf dem echten Baum (grün). Wird eine Regel in
check_architecture.py entfernt oder aufgeweicht, wird der zugehörige Fall grün und dieser Test rot."""
import os, re, shutil, subprocess, sys, tempfile

REPO = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
CHECK = os.path.join(REPO, "tool", "check_architecture.py")
C = "app/packages/core/lib/src/"
A = "app/lib/features/"
U = "app/lib/ui/"
L = "app/packages/core/lib/"

# Grundbaum ohne Zyklus: core a → b → c, App x → y; dazu Fremdimporte, die nicht zählen.
BASE = {
    C + "a/a.dart": "import 'dart:math';\nimport '../b/b.dart';\nimport '../../ports/p.dart';\nclass A {}\n",
    C + "b/b.dart": "import '../c/c.dart';\n// import '../a/a.dart';\nfinal s = \"import '../a/a.dart';\";\nclass B {}\n",
    C + "c/c.dart": "import '../shared.dart';\nclass Cc {}\n",
    C + "shared.dart": "enum Shared { x }\n",
    C + "calendar/day.dart": "import '../../ports/p.dart';\nclass Day {}\n",
    C + "algorithms/registry.dart": "import '../a/a.dart';\nimport '../calendar/day.dart';\nclass R {}\n",
    "app/packages/core/lib/ports/p.dart": "import '../src/a/a.dart';\nclass P {}\n",
    A + "x/x_screen.dart": "import 'package:flutter/widgets.dart';\nimport 'package:core/core.dart';\n"
                           "import '../y/y.dart';\nimport '../../ui/ui.dart';\nclass X {}\n",
    A + "y/y.dart": "import '../../app.dart';\nclass Y {}\n",
    U + "ui.dart": "export 'format/f.dart';\nimport '../l10n/app_localizations.dart';\n// import '../features/x/x_screen.dart';\n",
    U + "format/f.dart": "import 'package:core/core.dart';\nimport 'package:running_app/ui/ui.dart';\nString f() => '';\n",
    # Fakes: Barrel und Fakes selbst, Nutzer nur im Debug-Einstieg und in Testordnern.
    L + "core.dart": "export 'ports/p.dart';\n",
    L + "fakes.dart": "export 'fakes/fake_p.dart';\n",
    L + "fakes/fake_p.dart": "import '../ports/p.dart';\nimport 'fake_q.dart';\nimport 'package:core/fakes/fake_q.dart';\n",
    L + "fakes/fake_q.dart": "import 'package:core/core.dart';\nclass FakeQ {}\n",
    "app/packages/adapters/lib/adapters.dart": "import 'package:core/core.dart';\n",
    "app/lib/main_debug.dart": "import 'package:core/fakes.dart';\nimport 'debug/d.dart';\n",
    "app/lib/debug/d.dart": "import 'package:core/fakes.dart';\nimport 'package:core/fakes/fake_p.dart';\n",
    "app/lib/debug/sub/e.dart": "import '../../../packages/core/lib/fakes.dart';\n",
    "app/test/x_test.dart": "import 'package:core/fakes.dart';\n",
    "app/integration_test/e2e_test.dart": "import 'package:core/fakes.dart';\n",
    "app/packages/core/test/fakes_test.dart": "import 'package:core/fakes.dart';\nimport '../lib/fakes/fake_p.dart';\n",
    # Ortszeit: nur der Port Clock (keine Ausnahme mehr); Tests liegen außerhalb von lib/.
    L + "ports/clock.dart": "DateTime now() => DateTime.now().toUtc();\nDuration o(DateTime t) => t.toLocal().timeZoneOffset;\n",
    C + "calendar/calendar_day.dart": "DateTime calendarDay(DateTime t, Duration o) => t.add(o);\n",
    "app/packages/core/test/time_test.dart": "final n = DateTime.now().toLocal();\n",
}

# Ausnahme für die Fälle zur Prüfung veralteter Einträge (das echte Skript hat keine).
_EXC = '{"app/packages/core/lib/src/calendar/calendar_day.dart": "Testgrund"}'

CYCLE = {C + "c/c.dart": "import '../a/a.dart';\nclass Cc {}\n"}

CASES = [
    # (Name, Änderungen am Grundbaum, Grundlinie core, Grundlinie app, erwartete Meldung oder None für grün)
    ("kein Zyklus", {}, 0, 0, None),
    ("Zyklus mit passender Grundlinie", CYCLE, 3, 0, None),
    ("neuer Zyklus über import", CYCLE, 0, 0,
     r"core: 3 Module in Zyklen, Grundlinie 0: neuer Zyklus"),
    ("ein Modul mehr als die Grundlinie", CYCLE, 2, 0, r"core: 3 Module in Zyklen, Grundlinie 2: neuer Zyklus"),
    ("neuer Zyklus nennt Modulnamen und Datei:Zeile", CYCLE, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1 \(zurück über a → b → c\)"),
    ("neuer Zyklus über export", {C + "c/c.dart": "export '../a/a.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1"),
    ("neuer Zyklus über part", {C + "c/c.dart": "part '../a/a_part.dart';\n", C + "a/a_part.dart": "part of 'x.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1"),
    ("neuer Zyklus über package:core/src", {C + "c/c.dart": "import 'package:core/src/a/a.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1"),
    ("neuer Zyklus über bedingten Import", {C + "c/c.dart": "import 'c_io.dart' if (dart.library.io) '../a/a.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1"),
    ("neuer Zyklus über Datei direkt in src", {C + "c/c.dart": "import '../shared.dart';\n",
                                                C + "shared.dart": "import 'a/a.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.dart:1"),
    ("neuer Zyklus in erzeugter Datei", {C + "c/c.g.dart": "import '../a/a.dart';\n"}, 0, 0,
     r"c → a: app/packages/core/lib/src/c/c\.g\.dart:1"),
    ("neuer Zyklus zwischen Features", {A + "y/y.dart": "import '../x/x_screen.dart';\n"}, 0, 0,
     r"y → x: app/lib/features/y/y\.dart:1"),
    ("neuer Zyklus zwischen Features über package:", {A + "y/y.dart": "import 'package:running_app/features/x/x_screen.dart';\n"},
     0, 0, r"app: 2 Module in Zyklen, Grundlinie 0: neuer Zyklus"),
    ("Grundlinie core unterschritten", {}, 3, 0, r"core: 0 Module in Zyklen, weniger als die Grundlinie: Grundlinie auf 0 senken"),
    ("Grundlinie app unterschritten", {}, 0, 2, r"app: 0 Module in Zyklen, weniger als die Grundlinie: Grundlinie auf 0 senken"),
    ("Blattmodul importiert anderes Modul", {C + "calendar/day.dart": "import '../c/c.dart';\n"}, 0, 0,
     r"src/calendar/day\.dart:1: Blattmodul calendar importiert Modul c"),
    ("Blattmodul importiert Modul über Datei direkt in src",
     {C + "calendar/day.dart": "import '../shared.dart';\n", C + "shared.dart": "import 'c/c.dart';\n"}, 0, 0,
     r"src/calendar/day\.dart:1: Blattmodul calendar importiert Modul c"),
    ("Blattmodul fehlt", {C + "calendar/day.dart": None, C + "calendar/calendar_day.dart": None}, 0, 0, r"core: Blattmodul calendar fehlt"),
    ("Modul importiert oberes Modul", {C + "c/c.dart": "import '../algorithms/registry.dart';\n"}, 0, 0,
     r"src/c/c\.dart:1: Modul c importiert oberes Modul algorithms"),
    ("Modul importiert oberes Modul über Datei direkt in src",
     {C + "c/c.dart": "import '../shared.dart';\n", C + "shared.dart": "import 'algorithms/registry.dart';\n"}, 0, 0,
     r"src/c/c\.dart:1: Modul c importiert oberes Modul algorithms"),
    ("oberes Modul fehlt", {C + "algorithms/registry.dart": None}, 0, 0, r"core: Oberes Modul algorithms fehlt"),
    ("unlesbare Datei", {C + "b/bad.dart": b"\xff\xfe import"}, 0, 0, r"src/b/bad\.dart: nicht lesbar \(fail-closed\)"),
    ("Barrel innerhalb von core", {C + "c/c.dart": "import 'package:core/core.dart';\n"}, 0, 0,
     r"src/c/c\.dart:1: Barrel package:core/core\.dart"),
    ("Barrel innerhalb von core über ../ im Package-URI", {C + "c/c.dart": "import 'package:core/src/../core.dart';\n"},
     0, 0, r"src/c/c\.dart:1: Barrel package:core/src/\.\./core\.dart"),
    ("Barrel innerhalb von core relativ", {C + "c/c.dart": "import '../../core.dart';\n"}, 0, 0,
     r"src/c/c\.dart:1: Barrel \.\./\.\./core\.dart"),
    ("unbekanntes URI-Schema", {C + "c/c.dart": "import 'file:///x/a.dart';\n"}, 0, 0, r"src/c/c\.dart:1: URI-Schema nicht erlaubt"),
    ("Import ohne Zeichenkette", {C + "c/c.dart": "import foo;\n"}, 0, 0, r"src/c/c\.dart:1: import: unbekannte Form"),
    ("Interpolation im URI", {C + "c/c.dart": "import '../${x}/a.dart';\n"}, 0, 0, r"src/c/c\.dart:1: import(: unbekannte Form| ohne lesbare URI)"),
    ("aneinandergereihte Zeichenketten", {C + "c/c.dart": "import '../a' '/a.dart';\n"}, 0, 0,
     r"src/c/c\.dart:1: import: aneinandergereihte Zeichenketten"),
    ("Kommentar nicht beendet", {C + "c/c.dart": "/* import '../a/a.dart';\n"}, 0, 0, r"src/c/c\.dart:1: Kommentar nicht beendet"),
    ("lib/ui importiert Feature relativ", {U + "format/f.dart": "import '../../features/x/x_screen.dart';\n"}, 0, 0,
     r"app/lib/ui/format/f\.dart:1: lib/ui importiert Feature x"),
    ("lib/ui importiert Feature über package:", {U + "ui.dart": "import 'package:running_app/features/y/y.dart';\n"}, 0, 0,
     r"app/lib/ui/ui\.dart:1: lib/ui importiert Feature y"),
    ("lib/ui exportiert Feature", {U + "ui.dart": "export 'format/f.dart';\nexport '../features/x/x_screen.dart';\n"}, 0, 0,
     r"app/lib/ui/ui\.dart:2: lib/ui importiert Feature x"),
    ("lib/ui bindet Feature-Teil ein", {U + "charts/c.dart": "part '../../features/x/x_part.dart';\n"}, 0, 0,
     r"app/lib/ui/charts/c\.dart:1: lib/ui importiert Feature x"),
    ("lib/ui importiert Datei direkt in features", {U + "ui.dart": "import '../features/root.dart';\n"}, 0, 0,
     r"app/lib/ui/ui\.dart:1: lib/ui importiert Feature root\.dart"),
    ("lib/ui importiert Feature über Wurzeldatei",
     {U + "a.dart": "import 'package:core/core.dart';\nimport '../root.dart';\n",
      "app/lib/root.dart": "import 'features/x/x_screen.dart';\n"}, 0, 0,
     r"app/lib/ui/a\.dart:2: lib/ui importiert Feature x über \.\./root\.dart → features/x/x_screen\.dart \(Kanten: root\.dart:1\)"),
    ("lib/ui importiert Feature über zwei Wurzeldateien",
     {U + "a.dart": "import '../root_a.dart';\n", "app/lib/root_a.dart": "import 'dart:io';\nimport 'debug/root_b.dart';\n",
      "app/lib/debug/root_b.dart": "export '../features/y/y.dart';\n"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui importiert Feature y über \.\./root_a\.dart → debug/root_b\.dart → "
     r"features/y/y\.dart \(Kanten: root_a\.dart:2, debug/root_b\.dart:1\)"),
    ("Wurzeldateien importieren sich gegenseitig ohne Feature",
     {U + "a.dart": "import '../root_a.dart';\n", "app/lib/root_a.dart": "import 'root_b.dart';\nimport 'ui/ui.dart';\n",
      "app/lib/root_b.dart": "import 'root_a.dart';\nimport 'package:running_app/root_b.dart';\n"}, 0, 0, None),
    ("lib/ui importiert fehlende generierte Lokalisierung", {U + "a.dart": "import '../l10n/app_localizations.dart';\n"}, 0, 0, None),
    ("Wurzeldatei importiert fehlende generierte Lokalisierung",
     {U + "a.dart": "import '../root.dart';\n", "app/lib/root.dart": "import 'l10n/app_localizations.dart';\n"}, 0, 0, None),
    ("lib/ui importiert fehlende Wurzeldatei", {U + "a.dart": "import '../gone.dart';\n"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel gone\.dart fehlt oder ist nicht lesbar \(über \.\./gone\.dart, fail-closed\)"),
    ("Wurzeldatei importiert fehlende Datei",
     {U + "a.dart": "import '../root.dart';\n", "app/lib/root.dart": "import 'debug/gone.dart';\n"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel debug/gone\.dart fehlt oder ist nicht lesbar"),
    ("unlesbare Wurzeldatei", {U + "a.dart": "import '../root.dart';\n", "app/lib/root.dart": b"\xff\xfe import"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel root\.dart fehlt oder ist nicht lesbar"),
    ("Wurzeldatei importiert Feature über package:",
     {U + "a.dart": "import 'package:running_app/root.dart';\n",
      "app/lib/root.dart": "import 'package:running_app/features/y/y.dart';\n"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui importiert Feature y über package:running_app/root\.dart → features/y/y\.dart"),
    ("Wurzeldatei in der Kette ist symbolischer Link",
     {U + "a.dart": "import '../root.dart';\n", "app/lib/real.dart": "class Real {}\n",
      "app/lib/root.dart": ("link", "real.dart")}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel root\.dart fehlt oder ist nicht lesbar"),
    ("Wurzeldatei in der Kette ist keine Dart-Datei",
     {U + "a.dart": "import '../root.txt';\n", "app/lib/root.txt": "class Root {}\n"}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel root\.txt fehlt oder ist nicht lesbar"),
    ("vorhandene, aber unlesbare generierte Lokalisierung",
     {U + "a.dart": "import '../l10n/app_localizations.dart';\n", "app/lib/l10n/app_localizations.dart": b"\xff\xfe import"},
     0, 0, r"app/lib/ui/a\.dart:1: lib/ui: Ziel l10n/app_localizations\.dart fehlt oder ist nicht lesbar"),
    ("generierte Lokalisierung ist symbolischer Link",
     {U + "a.dart": "import '../l10n/app_localizations.dart';\n", "app/lib/l10n/real.dart": "class L {}\n",
      "app/lib/l10n/app_localizations.dart": ("link", "real.dart")}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel l10n/app_localizations\.dart fehlt oder ist nicht lesbar"),
    ("generierte Lokalisierung ist toter symbolischer Link",
     {U + "a.dart": "import '../l10n/app_localizations.dart';\n",
      "app/lib/l10n/app_localizations.dart": ("link", "gone.dart")}, 0, 0,
     r"app/lib/ui/a\.dart:1: lib/ui: Ziel l10n/app_localizations\.dart fehlt oder ist nicht lesbar"),
    ("Feature importiert Fakes-Barrel", {A + "x/x_screen.dart": "import 'package:core/core.dart';\nimport 'package:core/fakes.dart';\n"},
     0, 0, r"app/lib/features/x/x_screen\.dart:2: Fakes \(package:core/fakes\.dart\) außerhalb von Debug und Tests"),
    ("Feature importiert einzelnen Fake", {A + "y/y.dart": "import 'package:core/fakes/fake_p.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Fakes \(package:core/fakes/fake_p\.dart\) außerhalb"),
    ("Feature exportiert Fakes", {A + "y/y.dart": "export 'package:core/fakes.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("Feature importiert Fakes relativ", {A + "y/y.dart": "import '../../../packages/core/lib/fakes/fake_q.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Fakes \(\.\./\.\./\.\./packages/core/lib/fakes/fake_q\.dart\) außerhalb"),
    ("Feature importiert Fakes bedingt", {A + "y/y.dart": "import 'y_io.dart' if (dart.library.io) 'package:core/fakes.dart';\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("Feature importiert Fakes über ../ im Package-URI", {A + "y/y.dart": "import 'package:core/src/../fakes.dart';\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Fakes \(package:core/src/\.\./fakes\.dart\) außerhalb"),
    ("Feature importiert Fakes über ./ im Package-URI", {A + "y/y.dart": "import 'package:core/./fakes.dart';\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Fakes \(package:core/\./fakes\.dart\) außerhalb"),
    ("Feature importiert Fakes über // im Package-URI", {A + "y/y.dart": "import 'package:core/fakes//fake_p.dart';\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Fakes \(package:core/fakes//fake_p\.dart\) außerhalb"),
    ("Package-URI beginnt mit leerem Pfadabschnitt", {A + "y/y.dart": "import 'package:core//fakes/fake_p.dart';\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Package-URI mit leerem Pfadabschnitt: 'package:core//fakes/fake_p\.dart'"),
    ("Package-URI verlässt das Paket", {A + "y/y.dart": "import 'package:core/../core/fakes.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Package-URI verlässt das Paket: 'package:core/\.\./core/fakes\.dart' \(fail-closed\)"),
    ("Prozent-Kodierung im Package-URI", {A + "y/y.dart": "import 'package:core/fak%65s.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Prozent-Kodierung in URI nicht erlaubt: 'package:core/fak%65s\.dart' \(fail-closed\)"),
    ("Backslash im Package-URI", {A + "y/y.dart": "import 'package:core/fakes\\\\fake_p.dart';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Backslash in URI nicht erlaubt"),
    ("Fragezeichen im Package-URI", {A + "y/y.dart": "import 'package:core/fakes.dart?x=1';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Fragezeichen in URI nicht erlaubt: 'package:core/fakes\.dart\?x=1' \(fail-closed\)"),
    ("Raute im Package-URI", {A + "y/y.dart": "import 'package:core/fakes.dart#x';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Raute in URI nicht erlaubt: 'package:core/fakes\.dart#x' \(fail-closed\)"),
    ("Fragezeichen im relativen URI", {A + "y/y.dart": "import '../../../packages/core/lib/fakes.dart?x=1';\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Fragezeichen in URI nicht erlaubt: '\.\./\.\./\.\./packages/core/lib/fakes\.dart\?x=1' "
     r"\(fail-closed\)"),
    ("lib/ui importiert Fakes", {U + "format/f.dart": "import 'package:core/fakes.dart';\n"}, 0, 0,
     r"app/lib/ui/format/f\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("Wurzeldatei importiert Fakes", {"app/lib/main.dart": "import 'package:core/fakes.dart';\n"}, 0, 0,
     r"app/lib/main\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("Wurzeldatei mit Namen wie debug/ importiert Fakes", {"app/lib/debug_x.dart": "import 'package:core/fakes.dart';\n"},
     0, 0, r"app/lib/debug_x\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("core.dart exportiert Fakes", {L + "core.dart": "export 'ports/p.dart';\nexport 'fakes/fake_p.dart';\n"}, 0, 0,
     r"app/packages/core/lib/core\.dart:2: Fakes \(fakes/fake_p\.dart\) außerhalb"),
    ("core-Port importiert Fake", {L + "ports/p.dart": "import '../fakes/fake_q.dart';\nclass P {}\n"}, 0, 0,
     r"app/packages/core/lib/ports/p\.dart:1: Fakes \(\.\./fakes/fake_q\.dart\) außerhalb"),
    ("core-Modul importiert Fakes-Barrel", {C + "c/c.dart": "import '../../fakes.dart';\n"}, 0, 0,
     r"app/packages/core/lib/src/c/c\.dart:1: Fakes \(\.\./\.\./fakes\.dart\) außerhalb"),
    ("adapters importiert Fakes", {"app/packages/adapters/lib/adapters.dart": "import 'package:core/fakes.dart';\n"}, 0, 0,
     r"app/packages/adapters/lib/adapters\.dart:1: Fakes \(package:core/fakes\.dart\) außerhalb"),
    ("unlesbare Datei in lib/ eines Pakets", {"app/packages/adapters/lib/bad.dart": b"\xff\xfe import"}, 0, 0,
     r"app/packages/adapters/lib/bad\.dart: nicht lesbar \(fail-closed\)"),
    ("Paket ohne lib/-Nutzer der Fakes", {"app/packages/adapters/lib/adapters.dart": None}, 0, 0, None),
    ("keine Pakete mit lib/", {k: None for k in BASE if k.startswith("app/packages/")}, 0, 0,
     r"app/packages/: keine Pakete mit lib/ gefunden \(fail-closed\)"),
    # Plattformkanäle nur in adapters und app_dependencies.dart.
    ("Kanal in adapters und app_dependencies erlaubt",
     {"app/packages/adapters/lib/src/v/method_channel_v.dart": "import 'package:flutter/services.dart';\n"
                                                              "const c = MethodChannel('ramuri/v');\n"
                                                              "const e = EventChannel('ramuri/w');\n",
      "app/lib/app_dependencies.dart": "import 'package:flutter/services.dart';\nfinal c = MethodChannel('ramuri/x');\n"},
     0, 0, None),
    ("Kanal nur in Kommentar, Zeichenkette oder längerem Bezeichner",
     {A + "x/v.dart": "// MethodChannel('a')\n/// [EventChannel]\nfinal s = 'BasicMessageChannel';\n"
                      "final v = MethodChannelVoice();\nfinal w = MyEventChannel2;\n"
                      "// c.invokeMethod('a')\nfinal t = 'receiveBroadcastStream';\nfinal u = myInvokeMethod;\n"}, 0, 0, None),
    ("Feature nutzt MethodChannel", {A + "x/ch.dart": "import 'package:flutter/services.dart';\n"
                                                      "const c = MethodChannel('ramuri/x');\n"}, 0, 0,
     r"app/lib/features/x/ch\.dart:2: Plattformkanal \(MethodChannel\) außerhalb von app/packages/adapters/lib/"),
    ("Feature nutzt EventChannel qualifiziert", {A + "x/ch.dart": "import 'package:flutter/services.dart' as s;\n"
                                                                  "final c = s.EventChannel('ramuri/x');\n"}, 0, 0,
     r"app/lib/features/x/ch\.dart:2: Plattformkanal \(EventChannel\) außerhalb"),
    ("Feature importiert Kanaltyp mit show", {A + "y/y.dart": "import 'package:flutter/services.dart' show BasicMessageChannel;\n"},
     0, 0, r"app/lib/features/y/y\.dart:1: Plattformkanal \(BasicMessageChannel\) außerhalb"),
    ("lib/ui nutzt OptionalMethodChannel", {U + "format/f.dart": "const c = OptionalMethodChannel('ramuri/x');\n"}, 0, 0,
     r"app/lib/ui/format/f\.dart:1: Plattformkanal \(OptionalMethodChannel\) außerhalb"),
    ("Wurzeldatei neben app_dependencies nutzt Kanal", {"app/lib/app_dependencies_x.dart": "const c = MethodChannel('a');\n"},
     0, 0, r"app/lib/app_dependencies_x\.dart:1: Plattformkanal \(MethodChannel\) außerhalb"),
    ("Ordner mit Namen app_dependencies.dart nutzt Kanal",
     {"app/lib/app_dependencies.dart/x.dart": "const c = MethodChannel('a');\n"}, 0, 0,
     r"app/lib/app_dependencies\.dart/x\.dart:1: Plattformkanal \(MethodChannel\) außerhalb"),
    ("Debug-Ordner nutzt defaultBinaryMessenger", {"app/lib/debug/d.dart": "final m = x.defaultBinaryMessenger;\n"}, 0, 0,
     r"app/lib/debug/d\.dart:1: Plattformkanal \(defaultBinaryMessenger\) außerhalb"),
    ("core nutzt BinaryMessenger", {L + "ports/p.dart": "class P { BinaryMessenger? m; }\n"}, 0, 0,
     r"app/packages/core/lib/ports/p\.dart:1: Plattformkanal \(BinaryMessenger\) außerhalb"),
    ("anderes Paket nutzt Kanal", {"app/packages/other/lib/o.dart": "const c = MethodChannel('a');\n"}, 0, 0,
     r"app/packages/other/lib/o\.dart:1: Plattformkanal \(MethodChannel\) außerhalb"),
    ("Feature ruft exportierten Kanal auf", {A + "x/ch.dart": "import 'package:adapters/adapters.dart';\n"
                                                              "Future<void> f() => permissionChannel.invokeMethod('status');\n"},
     0, 0, r"app/lib/features/x/ch\.dart:2: Plattformkanal \(invokeMethod\) außerhalb"),
    ("Feature ruft invokeMapMethod mit Typparameter", {A + "x/ch.dart": "final r = c.invokeMapMethod<String, int>('a');\n"},
     0, 0, r"app/lib/features/x/ch\.dart:1: Plattformkanal \(invokeMapMethod\) außerhalb"),
    ("Feature hält Tear-off von invokeListMethod", {A + "x/ch.dart": "final f = c.invokeListMethod;\n"}, 0, 0,
     r"app/lib/features/x/ch\.dart:1: Plattformkanal \(invokeListMethod\) außerhalb"),
    ("lib/ui abonniert Ereigniskanal", {U + "format/f.dart": "final s = e.receiveBroadcastStream();\n"}, 0, 0,
     r"app/lib/ui/format/f\.dart:1: Plattformkanal \(receiveBroadcastStream\) außerhalb"),
    ("Feature setzt Rückruf", {A + "y/y.dart": "void f() => c.setMethodCallHandler(null);\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Plattformkanal \(setMethodCallHandler\) außerhalb"),
    ("Feature setzt Nachrichten-Rückruf", {A + "y/y.dart": "void f() => c.setMessageHandler(null);\n"}, 0, 0,
     r"app/lib/features/y/y\.dart:1: Plattformkanal \(setMessageHandler\) außerhalb"),
    ("core greift auf binaryMessenger zu", {L + "ports/p.dart": "final m = c.binaryMessenger;\n"}, 0, 0,
     r"app/packages/core/lib/ports/p\.dart:1: Plattformkanal \(binaryMessenger\) außerhalb"),
    ("Kanalaufruf in adapters erlaubt",
     {"app/packages/adapters/lib/src/v/v.dart": "Future<void> f() => c.invokeMethod('a');\n"
                                                "final s = e.receiveBroadcastStream();\n"}, 0, 0, None),
    ("Kanal in Zeichenketten-Ausdruck", {A + "x/ch.dart": "final s = '${MethodChannel('a')}';\n"}, 0, 0,
     r"app/lib/features/x/ch\.dart:1: Plattformkanal \(MethodChannel\) außerhalb"),
    ("core/src nutzt toLocal()", {C + "c/c.dart": "DateTime f(DateTime t) => t.toLocal();\n"}, 0, 0,
     r"app/packages/core/lib/src/c/c\.dart:1: Ortszeit \(toLocal\) in core/lib außerhalb von ports/clock\.dart"),
    ("core/src nutzt DateTime.now()", {C + "c/c.dart": "class Cc {}\nfinal n = DateTime.now();\n"}, 0, 0,
     r"app/packages/core/lib/src/c/c\.dart:2: Ortszeit \(DateTime\.now\) in core/lib"),
    ("core/src nutzt timeZoneOffset", {C + "b/b.dart": "Duration f(DateTime t) => t.timeZoneOffset;\n"}, 0, 0,
     r"app/packages/core/lib/src/b/b\.dart:1: Ortszeit \(timeZoneOffset\) in core/lib"),
    ("core/src nutzt DateTime.timestamp()", {C + "b/b.dart": "final n = DateTime.timestamp();\n"}, 0, 0,
     r"app/packages/core/lib/src/b/b\.dart:1: Ortszeit \(DateTime\.timestamp\) in core/lib"),
    ("core/src hält Tear-off von toLocal", {C + "b/b.dart": "final f = [DateTime.utc(1)].map((t) => t).map(_l);\n"
                                                           "DateTime Function() g(DateTime t) => t.toLocal;\n"}, 0, 0,
     r"app/packages/core/lib/src/b/b\.dart:2: Ortszeit \(toLocal\)"),
    ("core/src ruft DateTime.now qualifiziert mit Leerraum", {C + "b/b.dart": "import 'dart:core' as c;\n"
                                                                             "final n = c.DateTime . now();\n"}, 0, 0,
     r"app/packages/core/lib/src/b/b\.dart:2: Ortszeit \(DateTime\.now\)"),
    ("Fake in core/lib nutzt DateTime.now()", {L + "fakes/fake_q.dart": "final n = DateTime.now();\n"}, 0, 0,
     r"app/packages/core/lib/fakes/fake_q\.dart:1: Ortszeit \(DateTime\.now\)"),
    ("core-Port außer Clock nutzt toLocal()", {L + "ports/p.dart": "DateTime f(DateTime t) => t.toLocal();\n"}, 0, 0,
     r"app/packages/core/lib/ports/p\.dart:1: Ortszeit \(toLocal\)"),
    ("Ortszeit nur in Kommentar, Zeichenkette und ähnlichem Namen",
     {C + "c/c.dart": "// t.toLocal()\n/// DateTime.now()\nfinal s = 'timeZoneOffset DateTime.now()';\n"
                      "int toLocalDay = 1;\nfinal x = myDateTime.nowish;\n"}, 0, 0, None),
    ("Ortszeit in Zeichenketten-Ausdruck", {C + "c/c.dart": "String f(DateTime t) => '${t.toLocal()}';\n"}, 0, 0,
     r"app/packages/core/lib/src/c/c\.dart:1: Ortszeit \(toLocal\)"),
    ("Kalendertag nutzt toLocal() (keine Ausnahme mehr)",
     {C + "calendar/calendar_day.dart": "DateTime calendarDay(DateTime t) => t.toLocal();\n"}, 0, 0,
     r"app/packages/core/lib/src/calendar/calendar_day\.dart:1: Ortszeit \(toLocal\) in core/lib"),
    # Die Prüfung auf veraltete Ausnahmen bleibt; die Fälle setzen dafür eine Ausnahme ins Skript.
    ("gelistete Ausnahme mit Treffer ist erlaubt",
     {C + "calendar/calendar_day.dart": "DateTime calendarDay(DateTime t) => t.toLocal();\n"}, 0, 0, None, _EXC),
    ("Ausnahme ohne Treffer ist veraltet", {}, 0, 0,
     r"calendar/calendar_day\.dart: Ausnahme in LOCAL_TIME_EXCEPTIONS ohne Treffer", _EXC),
    ("Ausnahme-Datei fehlt", {C + "calendar/calendar_day.dart": None}, 0, 0,
     r"calendar/calendar_day\.dart: Ausnahme in LOCAL_TIME_EXCEPTIONS ohne Treffer oder Datei fehlt", _EXC),
    ("lib/ui fehlt", {U + "ui.dart": None, U + "format/f.dart": None}, 0, 0, r"app/lib/ui/: Suchpfad fehlt"),
    ("Suchpfad fehlt", {A + "x/x_screen.dart": None, A + "y/y.dart": None}, 0, 0, r"app/lib/features/: Suchpfad fehlt"),
]

def build(extra):
    d = tempfile.mkdtemp(prefix="check_arch_")
    for rel, content in {**BASE, **extra}.items():
        if content is None:
            continue
        p = os.path.join(d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        if isinstance(content, tuple):  # ("link", Ziel relativ zum Ordner des Links)
            os.symlink(content[1], p)
            continue
        open(p, "w" if isinstance(content, str) else "wb").write(content)
    for rel, content in extra.items():  # leere Ordner nach Entfernen aufräumen
        if content is None:
            par = os.path.dirname(os.path.join(d, rel))
            while os.path.isdir(par) and not os.listdir(par) and par != d:
                os.rmdir(par)
                par = os.path.dirname(par)
    return d

def script(tmp, core, app, exc=None):
    text = open(CHECK, encoding="utf-8").read()
    if exc is not None:
        text, n = re.subn(r"^LOCAL_TIME_EXCEPTIONS = \{\}$", f"LOCAL_TIME_EXCEPTIONS = {exc}", text, flags=re.M)
        if n != 1:
            sys.exit("FEHLER: LOCAL_TIME_EXCEPTIONS nicht genau einmal leer in check_architecture.py")
    for const, val in (("CORE_CYCLE_MODULES", core), ("APP_CYCLE_FEATURES", app)):
        text, n = re.subn(rf"^{const} = \d+$", f"{const} = {val}", text, flags=re.M)
        if n != 1:
            sys.exit(f"FEHLER: Konstante {const} nicht genau einmal in check_architecture.py")
    p = os.path.join(tmp, "check_architecture.py")
    open(p, "w", encoding="utf-8").write(text)
    return p

def run(path, d):
    r = subprocess.run([sys.executable, path, d], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr

def main():
    fails = 0
    tmp = tempfile.mkdtemp(prefix="check_arch_bin_")
    try:
        cases = list(CASES)
        for name, extra, core, app, want, *exc in cases:
            d = build(extra)
            try:
                rc, out = run(script(tmp, core, app, *exc), d)
            finally:
                shutil.rmtree(d)
            ok = (rc == 0) if want is None else (rc == 1 and re.search(want, out))
            print(("ok  " if ok else "FEHL") + f"  {name}")
            if not ok:
                fails += 1
                print(f"      Exit {rc}, erwartet {'grün' if want is None else want!r}\n" + out)
        # Symbolischer Link auf ein Verzeichnis
        d = build({})
        try:
            os.symlink(os.path.join(d, C, "a"), os.path.join(d, C, "z"))
            rc, out = run(script(tmp, 0, 0), d)
        finally:
            shutil.rmtree(d)
        ok = rc == 1 and "src/z: symbolischer Link" in out
        print(("ok  " if ok else "FEHL") + "  symbolischer Link")
        fails += 0 if ok else 1
        if not ok:
            print(out)
    finally:
        shutil.rmtree(tmp)
    rc, out = run(CHECK, REPO)
    print(("ok  " if rc == 0 else "FEHL") + "  echter Baum mit den Grundlinien im Skript")
    if rc != 0:
        fails += 1
        print(out)
    if fails:
        print(f"{fails} Fall/Fälle falsch")
        sys.exit(1)
    print(f"{len(CASES) + 2} Fälle richtig")

main()
