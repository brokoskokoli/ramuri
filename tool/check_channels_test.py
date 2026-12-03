#!/usr/bin/env python3
"""Selbsttest für tool/check_channels.py. Aufruf: check_channels_test.py [Repo-Wurzel]

Baut kleine Beispielbäume (Dart unter app/packages/adapters/lib/, Kotlin im Paketordner, Tabelle in
docs/contracts/channels.md) und prüft sie mit einer Kopie von check_channels.py und check_architecture.py (Lexer).
Jeder Fall erwartet grün oder rot mit bestimmten Meldungen (und ohne bestimmte andere). Zuletzt läuft das echte Skript auf dem echten Baum
(grün). Wird eine Prüfung in check_channels.py entfernt oder aufgeweicht, wird der zugehörige Fall grün und dieser
Test rot."""
import os, re, shutil, subprocess, sys, tempfile

REPO = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
TOOL = os.path.join(REPO, "tool")
DART = "app/packages/adapters/lib/src/a.dart"
DART_B = "app/packages/adapters/lib/src/b.dart"
KT = "app/android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/A.kt"
DOC = "docs/contracts/channels.md"

# Grundbaum: Method-Kanal ramuri/a mit den Methoden m (direkt) und n (über einen Helfer), Event-Kanal ramuri/e.
BASE = {
    "app/lib/x.dart": "class X {}\n",
    DART: "import 'package:flutter/services.dart';\n"
          "const _ch = MethodChannel('ramuri/a');\n"
          "const _ev = EventChannel('ramuri/e');\n"
          "// _ch.invokeMethod('im_kommentar');\n"
          "Future<void> m() => _ch.invokeMethod<void>('m');\n"
          "Future<void> _call(String method, [Object? a]) => _ch.invokeMethod(method, a);\n"
          "Future<void> n() => _call('n', 1);\n"
          "Stream<dynamic> e() => _ev.receiveBroadcastStream();\n",
    KT: "package io.github.brokoskokoli.ramuri\n"
        "import io.flutter.plugin.common.MethodChannel\n"
        "import io.flutter.plugin.common.EventChannel\n"
        "class A(messenger: BinaryMessenger) {\n"
        "    companion object { const val CHANNEL = \"ramuri/a\" }\n"
        "    init {\n"
        "        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->\n"
        "            when (call.method) {\n"
        "                \"m\", \"n\" -> result.success(null)\n"
        "                else -> result.notImplemented()\n"
        "            }\n"
        "        }\n"
        "        EventChannel(messenger, \"ramuri/e\").setStreamHandler(null)\n"
        "    }\n"
        "}\n",
    DOC: "# Kanäle\n\n## Kanäle\n\n"
         "| Kanal | Art | Dart | Kotlin |\n|---|---|---|---|\n"
         "| `ramuri/a` | Method | `packages/adapters/lib/src/a.dart` | `A.kt` |\n"
         "| `ramuri/e` | Event | `packages/adapters/lib/src/a.dart` | `A.kt` |\n\n"
         "## Methoden\n\n"
         "| Kanal | Methode | Argumente | Antwort |\n|---|---|---|---|\n"
         "| `ramuri/a` | `m` | – | – |\n"
         "| `ramuri/a` | `n` | Zahl | – |\n\n"
         "## Ereignisse\n\n"
         "| Kanal | Argumente beim Abonnieren | Ereignisse |\n|---|---|---|\n"
         "| `ramuri/e` | – | Zahl |\n",
}

def sub(path, old, new):
    """Änderung an einer Datei des Grundbaums; old muss genau einmal vorkommen."""
    if BASE[path].count(old) != 1:
        sys.exit(f"FEHLER: {old!r} nicht genau einmal in {path} des Grundbaums")
    return {path: BASE[path].replace(old, new)}

def both(*changes):
    out = {}
    for c in changes:
        for k, v in c.items():
            if k in out:  # zweite Änderung an derselben Datei auf die erste anwenden
                old, new = v
                if out[k].count(old) != 1:
                    sys.exit(f"FEHLER: {old!r} nicht genau einmal in {k} nach der ersten Änderung")
                out[k] = out[k].replace(old, new)
            else:
                out[k] = v
    return out

ROW_A = "| `ramuri/a` | Method | `packages/adapters/lib/src/a.dart` | `A.kt` |\n"
ROW_E = "| `ramuri/e` | Event | `packages/adapters/lib/src/a.dart` | `A.kt` |\n"
WHEN = ("            when (call.method) {\n"
        "                \"m\", \"n\" -> result.success(null)\n"
        "                else -> result.notImplemented()\n"
        "            }\n")
KT_EV = "        EventChannel(messenger, \"ramuri/e\").setStreamHandler(null)\n"
DART_EV = "const _ev = EventChannel('ramuri/e');\n"

# Zwei Method-Kanäle an einer Datei (wie die PPG-Kamera): ramuri/ppg_camera über _method, ramuri/permissions über
# _permissions aus dem exportierten permissionChannel (c.dart); Aufrufe direkt und über den Helfer _ask(c, name).
DART_C = "app/packages/adapters/lib/src/c.dart"
KT_B = KT.replace("A.kt", "B.kt")
ASK_P = "_ask(_permissions, 'requestCamera')"
KT_PERM = "            if (call.method == \"requestCamera\") result.success(null) else result.notImplemented()\n"
TWO = {
    DART_B: "import 'package:flutter/services.dart';\n"
            "import 'c.dart';\n"
            "class P {\n"
            "  P({MethodChannel? method, MethodChannel? permissions})\n"
            "    : _method = method ?? const MethodChannel('ramuri/ppg_camera'),\n"
            "      _permissions = permissions ?? permissionChannel;\n"
            "  final MethodChannel _method;\n"
            "  final MethodChannel _permissions;\n"
            "  Future<String?> availability() => _ask(_method, 'availability');\n"
            "  Future<String?> request() => " + ASK_P + ";\n"
            "  Future<String?> _ask(MethodChannel c, String name) async {\n"
            "    return await c.invokeMethod<String>(name);\n"
            "  }\n"
            "  Future<void> stop() => _method.invokeMethod<void>('stop');\n"
            "}\n",
    DART_C: "import 'package:flutter/services.dart';\n"
            "const MethodChannel permissionChannel = MethodChannel('ramuri/permissions');\n",
    KT_B: "package io.github.brokoskokoli.ramuri\n"
          "import io.flutter.plugin.common.MethodChannel\n"
          "class B(messenger: BinaryMessenger) {\n"
          "    private val perm = MethodChannel(messenger, \"ramuri/permissions\")\n"
          "    init {\n"
          "        MethodChannel(messenger, \"ramuri/ppg_camera\")\n"
          "            .setMethodCallHandler { call, result ->\n"
          "                when (call.method) {\n"
          "                    \"availability\", \"stop\" -> result.success(null)\n"
          "                    else -> result.notImplemented()\n"
          "                }\n"
          "            }\n"
          "        perm.setMethodCallHandler { call, result ->\n" + KT_PERM +
          "        }\n"
          "    }\n"
          "}\n",
    DOC: BASE[DOC].replace(ROW_E, ROW_E +
         "| `ramuri/ppg_camera` | Method | `packages/adapters/lib/src/b.dart` | `B.kt` |\n"
         "| `ramuri/permissions` | Method | `packages/adapters/lib/src/b.dart`<br>`packages/adapters/lib/src/c.dart` "
         "| `B.kt` |\n").replace("| `ramuri/a` | `n` | Zahl | – |\n", "| `ramuri/a` | `n` | Zahl | – |\n"
         "| `ramuri/ppg_camera` | `availability` | – | Text |\n"
         "| `ramuri/ppg_camera` | `stop` | – | – |\n"
         "| `ramuri/permissions` | `requestCamera` | – | Text |\n"),
}

def two(*changes):
    """Änderungen am Baum mit zwei Method-Kanälen: (Pfad → (alt, neu)) wie bei both()."""
    return both(TWO, *changes)

CASES = [
    # (Name, Änderungen am Grundbaum (Pfad → Inhalt, None = entfernen), erwartete Meldungen; [] = grün;
    #  "!muster" = diese Meldung darf nicht vorkommen)
    ("Grundbaum", {}, []),
    ("Methode nur auf der Kotlin-Seite umbenannt", sub(KT, '"m", "n"', '"mm", "n"'),
     [r"A\.kt:9: Methode mm \(Kotlin\) auf Kanal ramuri/a fehlt in der Tabelle Methoden für ramuri/a",
      r"channels\.md:\d+: Methode m von ramuri/a nur in der Tabelle, fehlt in Kotlin"]),
    ("Methode nur auf der Dart-Seite umbenannt", sub(DART, "('m')", "('mx')"),
     [r"a\.dart:5: Methode mx \(Dart\) auf Kanal ramuri/a fehlt in der Tabelle Methoden für ramuri/a",
      r"Methode m von ramuri/a nur in der Tabelle, fehlt in Dart"]),
    ("Methode über den Helfer umbenannt", sub(DART, "_call('n', 1)", "_call('nx', 1)"),
     [r"a\.dart:7: Methode nx \(Dart\) auf Kanal ramuri/a fehlt in der Tabelle Methoden für ramuri/a"]),
    ("Methode nur in der Tabelle", sub(DOC, "| `ramuri/a` | `n` | Zahl | – |\n",
                                       "| `ramuri/a` | `n` | Zahl | – |\n| `ramuri/a` | `p` | – | – |\n"),
     [r"Methode p von ramuri/a nur in der Tabelle, fehlt in Dart",
      r"Methode p von ramuri/a nur in der Tabelle, fehlt in Kotlin"]),
    ("Kanal ohne Tabellenzeile", sub(DOC, ROW_E, ""),
     [r"a\.dart:3: Kanal ramuri/e \(Dart\) fehlt in der Tabelle",
      r"A\.kt:13: Kanal ramuri/e \(Kotlin\) fehlt in der Tabelle"]),
    ("Kanal ohne Präfix und ohne Tabellenzeile",
     both({DART_B: "import 'package:flutter/services.dart';\nconst _z = EventChannel('app/zz_stream');\n"},
          sub(KT, KT_EV, KT_EV + "        EventChannel(messenger, \"app/zz_stream\").setStreamHandler(null)\n")),
     [r"b\.dart:2: Kanal app/zz_stream \(Dart, Event\) fehlt in der Tabelle",
      r"A\.kt:14: Kanal app/zz_stream \(Kotlin, Event\) fehlt in der Tabelle"]),
    ("Method-Kanal ohne Präfix, nur in Kotlin",
     sub(KT, KT_EV, KT_EV + "        MethodChannel(messenger, \"zz\").setMethodCallHandler(null)\n"),
     [r"A\.kt:14: Kanal zz \(Kotlin, Method\) fehlt in der Tabelle"]),
    ("Dart-Datei der Tabelle unter app/lib/features",
     both({"app/lib/features/x/p.dart": "Future<void> s() => permissionChannel.invokeMethod('m');\n"},
          sub(DOC, ROW_A, ROW_A.replace("a.dart`", "a.dart`<br>`lib/features/x/p.dart`"))),
     [r"channels\.md:\d+: Datei app/lib/features/x/p\.dart von ramuri/a liegt außerhalb von "
      r"app/packages/adapters/lib/ und app/lib/app_dependencies\.dart"]),
    ("Dart-Datei der Tabelle neben app_dependencies",
     both({"app/lib/app_dependencies_x.dart": "const c = MethodChannel('ramuri/a');\n"},
          sub(DOC, ROW_A, ROW_A.replace("a.dart`", "a.dart`<br>`lib/app_dependencies_x.dart`"))),
     [r"Datei app/lib/app_dependencies_x\.dart von ramuri/a liegt außerhalb"]),
    ("Dart-Datei der Tabelle in einem Ordner app_dependencies.dart",
     both({"app/lib/app_dependencies.dart/x.dart": "const c = MethodChannel('ramuri/a');\n"},
          sub(DOC, ROW_A, ROW_A.replace("a.dart`", "a.dart`<br>`lib/app_dependencies.dart/x.dart`"))),
     [r"Datei app/lib/app_dependencies\.dart/x\.dart von ramuri/a liegt außerhalb"]),
    ("Dart-Datei der Tabelle ist app_dependencies",
     both({"app/lib/app_dependencies.dart": "const c = MethodChannel('ramuri/a');\n"},
          sub(DOC, ROW_A, ROW_A.replace("a.dart`", "a.dart`<br>`lib/app_dependencies.dart`"))), []),
    ("Kanal nur in der Tabelle",
     both(sub(DOC, ROW_E, ROW_E + ROW_E.replace("ramuri/e", "ramuri/z")),
          {DOC: ("| `ramuri/e` | – | Zahl |\n", "| `ramuri/e` | – | Zahl |\n| `ramuri/z` | – | – |\n")}),
     [r"Kanal ramuri/z nur in der Tabelle, fehlt in Dart", r"Kanal ramuri/z nur in der Tabelle, fehlt in Kotlin"]),
    ("Kanal nur in Dart", sub(KT, KT_EV, ""), [r"Kanal ramuri/e nur in der Tabelle, fehlt in Kotlin"]),
    ("Kanal nur in Kotlin", sub(DART, DART_EV, "\n"), [r"Kanal ramuri/e nur in der Tabelle, fehlt in Dart"]),
    ("Kanal nur als Zeichenkette, ohne Konstruktor", sub(DART, DART_EV, "const _ev = 'ramuri/e';\n"),
     [r"Kanal ramuri/e: kein Konstruktor der Art Event in Dart"]),
    ("falsche Art in Dart", sub(DART, DART_EV, "const _ev = MethodChannel('ramuri/e');\n"),
     [r"a\.dart:3: Kanal ramuri/e: Art Method in Dart, Tabelle sagt Event"]),
    ("falsche Art in Kotlin", sub(KT, "EventChannel(messenger", "MethodChannel(messenger"),
     [r"A\.kt:13: Kanal ramuri/e: Art Method in Kotlin, Tabelle sagt Event"]),
    ("unbekannte Art in der Tabelle", sub(DOC, ROW_E, ROW_E.replace("Event", "Stream")),
     [r"Art 'Stream' unbekannt"]),
    ("Kanal ohne Präfix in der Tabelle", sub(DOC, ROW_A, ROW_A + "| `x/a` | Method | `x.dart` | `A.kt` |\n"),
     [r"Kanal x/a beginnt nicht mit ramuri/"]),
    ("Kanal nicht als `…`", sub(DOC, "| `ramuri/a` | Method", "| ramuri/a | Method"),
     [r"Kanal nicht als `…` angegeben: 'ramuri/a'"]),
    ("Datei nutzt den Kanal, steht nicht in der Zeile", {DART_B: "const n = 'ramuri/a';\n"},
     [r"b\.dart:1: Kanal ramuri/a: Datei steht nicht in der Spalte Dart"]),
    ("Datei der Zeile ohne Bezug zum Kanal",
     both({DART_B: "class B {}\n"},
          sub(DOC, ROW_A, ROW_A.replace("a.dart`", "a.dart`<br>`packages/adapters/lib/src/b.dart`"))),
     [r"Kanal ramuri/a: Datei app/packages/adapters/lib/src/b\.dart \(Dart\) nutzt den Kanal nicht"]),
    ("Datei der Zeile fehlt", sub(DOC, ROW_A, ROW_A.replace("`A.kt`", "`A.kt`<br>`B.kt`")),
     [r"Datei app/android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/B\.kt von ramuri/a fehlt"]),
    ("Datei doppelt in der Zeile", sub(DOC, ROW_A, ROW_A.replace("`A.kt`", "`A.kt`<br>`A.kt`")),
     [r"Datei doppelt: A\.kt"]),
    ("Methode in einer Datei außerhalb der Zeile ihres Kanals",
     both(sub(DART, DART_EV, DART_EV + "const MethodChannel shared = _ch;\n"),
          {DART_B: "Future<void> b() => shared.invokeMethod('m');\n"}),
     [r"b\.dart:1: Kanal ramuri/a: Datei steht nicht in der Spalte Dart"]),
    ("Empfänger ist ein Parameter ohne Typ MethodChannel", {DART_B: "Future<void> b(c) => c.invokeMethod('m');\n"},
     [r"b\.dart:1: Empfänger c: Parameter ohne Typ MethodChannel \(fail-closed\)"]),
    ("Tabelle Ereignisse fehlt", sub(DOC, "| Kanal | Argumente beim Abonnieren | Ereignisse |",
                                     "| Kanal | Abo | Ereignisse |"),
     [r"Tabelle mit Kopf \| Kanal \| Argumente beim Abonnieren \| Ereignisse \| fehlt"]),
    ("Tabelle Kanäle fehlt", sub(DOC, "| Kanal | Art | Dart | Kotlin |", "| Kanal | Art | Dart |"),
     [r"Tabelle mit Kopf \| Kanal \| Art \| Dart \| Kotlin \| fehlt",
      r"Kanal ramuri/a \(Dart\) fehlt in der Tabelle"]),
    ("Trennzeile fehlt", sub(DOC, "| Kanal | Methode | Argumente | Antwort |\n|---|---|---|---|\n",
                             "| Kanal | Methode | Argumente | Antwort |\n"),
     [r"Trennzeile fehlt"]),
    ("Zeile mit falscher Zellenzahl", sub(DOC, "| `ramuri/a` | `n` | Zahl | – |", "| `ramuri/a` | `n` | Zahl |"),
     [r"Zeile hat 3 statt 4 Zellen"]),
    ("Kanal doppelt in der Tabelle", sub(DOC, ROW_A, ROW_A + ROW_A), [r"Kanal ramuri/a doppelt in der Tabelle"]),
    ("Methode doppelt in der Tabelle", sub(DOC, "| `ramuri/a` | `m` | – | – |\n",
                                           "| `ramuri/a` | `m` | – | – |\n| `ramuri/a` | `m` | x | – |\n"),
     [r"Methode m von ramuri/a doppelt in der Tabelle"]),
    ("Ereignisse doppelt in der Tabelle", sub(DOC, "| `ramuri/e` | – | Zahl |\n",
                                              "| `ramuri/e` | – | Zahl |\n| `ramuri/e` | – | Zahl |\n"),
     [r"Ereignisse von ramuri/e doppelt in der Tabelle"]),
    ("Method-Kanal ohne Methoden",
     sub(DOC, "| `ramuri/a` | `m` | – | – |\n| `ramuri/a` | `n` | Zahl | – |\n", ""),
     [r"Method-Kanal ramuri/a ohne Zeile in der Tabelle Methoden"]),
    ("Event-Kanal ohne Ereigniszeile", sub(DOC, "| `ramuri/e` | – | Zahl |\n", ""),
     [r"Event-Kanal ramuri/e ohne Zeile in der Tabelle Ereignisse"]),
    ("Methode für einen Event-Kanal", sub(DOC, "| `ramuri/a` | `m` | – | – |\n",
                                          "| `ramuri/a` | `m` | – | – |\n| `ramuri/e` | `x` | – | – |\n"),
     [r"Methode x: Kanal ramuri/e ist kein Method-Kanal"]),
    ("Methode für einen unbekannten Kanal", sub(DOC, "| `ramuri/a` | `m` | – | – |\n",
                                                "| `ramuri/a` | `m` | – | – |\n| `ramuri/q` | `x` | – | – |\n"),
     [r"Methode x: Kanal ramuri/q steht nicht in der Tabelle Kanäle"]),
    ("Ereignisse für einen Method-Kanal", sub(DOC, "| `ramuri/e` | – | Zahl |\n",
                                              "| `ramuri/e` | – | Zahl |\n| `ramuri/a` | – | – |\n"),
     [r"Ereignisse: ramuri/a ist kein Event-Kanal"]),
    ("Tabelle fehlt", {DOC: None}, [r"channels\.md: fehlt oder nicht lesbar"]),
    ("Kanalname nicht auflösbar", sub(DART, "MethodChannel('ramuri/a')", "MethodChannel(_name)"),
     [r"a\.dart:2: MethodChannel: Kanalname '_name' nicht eindeutig auflösbar \(Dart"]),
    ("Kanalname mehrdeutig", both(sub(KT, "MethodChannel(messenger, CHANNEL)", "MethodChannel(messenger, NAME)"),
                                  {KT.replace("A.kt", "B.kt"): "const val NAME = \"ramuri/a\"\n",
                                   KT.replace("A.kt", "C.kt"): "const val NAME = \"ramuri/e\"\n"}),
     [r"A\.kt:7: MethodChannel: Kanalname 'NAME' nicht eindeutig auflösbar \(Kotlin"]),
    ("Kanalname aus Konstante einer anderen Datei", both(
        sub(KT, "MethodChannel(messenger, CHANNEL)", "MethodChannel(messenger, Names.A)"),
        {KT: ("companion object { const val CHANNEL = \"ramuri/a\" }", "companion object { }")},
        {KT.replace("A.kt", "Names.kt"): "object Names { const val A = \"ramuri/a\" }\n"},
        sub(DOC, ROW_A, ROW_A.replace("`A.kt`", "`A.kt`<br>`Names.kt`"))), []),
    ("Kanalname mit Ausdruck", sub(DART, "MethodChannel('ramuri/a')", "MethodChannel('ramuri/${x}')"),
     [r"a\.dart:2: Kanalname mit Ausdruck \(Dart, fail-closed\)"]),
    ("Kanalname mit $-Bezeichner in Kotlin", sub(KT, "\"ramuri/e\"", "\"ramuri/$x\""),
     [r"A\.kt:13: Kanalname mit Ausdruck \(Kotlin, fail-closed\)"]),
    ("Konstruktor ohne Namensargument", sub(KT, "EventChannel(messenger, \"ramuri/e\")", "EventChannel(messenger)"),
     [r"A\.kt:13: EventChannel ohne Namensargument \(Kotlin"]),
    ("BasicMessageChannel", {DART_B: "final b = BasicMessageChannel('x', c);\n"},
     [r"b\.dart:1: BasicMessageChannel ist im Kanalvertrag nicht vorgesehen"]),
    ("Methodenname als Ausdruck", sub(DART, "invokeMethod<void>('m')", "invokeMethod<void>(k ? 'm' : 'n')"),
     [r"a\.dart:5: Methodenname .* weder Literal noch Parameter eines Helfers"]),
    ("Methodenname als Variable ohne Helfer", sub(DART, "invokeMethod<void>('m')", "invokeMethod<void>(k)"),
     [r"a\.dart:5: Methodenname 'k' weder Literal noch Parameter eines Helfers"]),
    ("Methodenname mit Ausdruck", sub(DART, "invokeMethod<void>('m')", "invokeMethod<void>('m$k')"),
     [r"a\.dart:5: Methodenname mit Ausdruck in der Zeichenkette"]),
    ("Methodenaufruf ohne Argumente", sub(DART, "invokeMethod<void>('m')", "invokeMethod<void>()"),
     [r"a\.dart:5: Methodenaufruf in unbekannter Form"]),
    ("Methodenaufruf als Tear-off", {DART_B: "final f = c.invokeMethod;\n"},
     [r"b\.dart:1: Methodenaufruf in unbekannter Form"]),
    ("Helfer mit Nicht-Literal", sub(DART, "_call('n', 1)", "_call(name, 1)"),
     [r"a\.dart:7: Helfer _call: Methodenname \(Argument 1\) ist kein Literal"]),
    ("Helfer als Tear-off", sub(DART, "Future<void> n() => _call('n', 1);\n",
                               "Future<void> n() => _call('n', 1);\nfinal f = _call;\n"),
     [r"a\.dart:8: Helfer _call ohne Aufruf mit Argumenten \(Tear-off"]),
    ("Handler in Dart", sub(DART, "Stream<dynamic>", "void h() => _ch.setMethodCallHandler(null);\nStream<dynamic>"),
     [r"a\.dart:8: setMethodCallHandler in Dart"]),
    ("Rückruf aus Kotlin", sub(KT, KT_EV, KT_EV + "        ch.invokeMethod(\"x\", null)\n"),
     [r"A\.kt:14: invokeMethod in Kotlin"]),
    ("Kotlin-Handler in anderer Form", sub(KT, ".setMethodCallHandler { call, result ->",
                                           ".setMethodCallHandler(this)\n        run {"),
     [r"A\.kt:7: setMethodCallHandler in unbekannter Form"]),
    ("call.method in unbekannter Form", sub(KT, WHEN, "            val x = call.method\n" + WHEN),
     [r"A\.kt:8: call\.method in unbekannter Form"]),
    ("when-Marke in unbekannter Form", sub(KT, '"m", "n" ->', 'NAME, "n" ->'),
     [r"A\.kt:9: when-Marke in unbekannter Form: 'NAME, "]),
    ("when-Marke über zwei Zeilen", sub(KT, '"m", "n" ->', '"m",\n                "n" ->'),
     [r"A\.kt:9: when-Marke ohne -> in derselben Zeile"]),
    ("when-Block nicht beendet", {KT: BASE[KT].split(WHEN)[0] + "            when (call.method) {\n"},
     [r"A\.kt:8: when-Block nicht beendet"]),
    ("Vergleich call.method == \"…\"", sub(KT, WHEN, "            if (call.method == \"m\" || call.method == \"n\") "
                                                    "result.success(null) else result.notImplemented()\n"), []),
    ("Weitergabe an eine Funktion mit when (p)",
     sub(KT, WHEN + "        }\n", "            dispatch(call.method, result)\n        }\n"
                                   "    }\n    private fun dispatch(method: String, result: MethodChannel.Result) {\n"
                                   "        when (method) {\n            \"m\" -> result.success(null)\n"
                                   "            else -> if (method == \"n\") result.success(null)\n        }\n"),
     []),
    ("Weitergabe an eine Funktion ohne erkennbare Marken",
     sub(KT, WHEN + "        }\n", "            dispatch(call.method, result)\n        }\n"
                                   "    }\n    private fun dispatch(method: String, result: MethodChannel.Result) {\n"
                                   "        result.success(method)\n"),
     [r"A\.kt:8: call\.method in unbekannter Form"]),
    ("zwei Method-Kanäle in einer Datei, Helfer mit Kanal-Parameter", TWO, []),
    ("Methode am Objekt des falschen Kanals (Dart)",
     two({DART_B: ("  Future<void> stop()", "  Future<String?> a2() => _permissions.invokeMethod('availability');\n"
                                         "  Future<void> stop()")}),
     [r"b\.dart:14: Methode availability \(Dart\) auf Kanal ramuri/permissions fehlt in der Tabelle Methoden für "
      r"ramuri/permissions"]),
    ("Helfer mit Kanal-Parameter auf dem falschen Kanal", two({DART_B: (ASK_P, "_ask(_method, 'requestCamera')")}),
     [r"b\.dart:10: Methode requestCamera \(Dart\) auf Kanal ramuri/ppg_camera fehlt in der Tabelle Methoden für "
      r"ramuri/ppg_camera", r"Methode requestCamera von ramuri/permissions nur in der Tabelle, fehlt in Dart"]),
    ("Handler des falschen Kanals (Kotlin)",
     two({KT_B: (KT_PERM, KT_PERM.replace('"requestCamera")', '"requestCamera" || call.method == "availability")'))}),
     [r"B\.kt:14: Methode availability \(Kotlin\) auf Kanal ramuri/permissions fehlt in der Tabelle Methoden für "
      r"ramuri/permissions"]),
    ("Methode der Tabelle nur am Objekt eines anderen Kanals derselben Datei",
     two({DOC: ("| `ramuri/permissions` | `requestCamera` | – | Text |\n",
                "| `ramuri/permissions` | `requestCamera` | – | Text |\n"
                "| `ramuri/permissions` | `stop` | – | – |\n")}),
     [r"Methode stop von ramuri/permissions nur in der Tabelle, fehlt in Dart",
      r"Methode stop von ramuri/permissions nur in der Tabelle, fehlt in Kotlin"]),
    ("Parameter mit Vorgabewert als Kanal",
     two({DART_C: ("MethodChannel('ramuri/permissions');\n", "MethodChannel('ramuri/permissions');\n"
                   "Future<void> v([MethodChannel ch = permissionChannel]) => ch.invokeMethod('stop');\n")}),
     [r"c\.dart:3: Methode stop \(Dart\) auf Kanal ramuri/permissions fehlt"]),
    ("Empfänger als Ausdruck", two({DART_B: ("  Future<void> stop()", "  Future<void> x() => (_method ?? "
                                                                 "_permissions).invokeMethod('stop');\n"
                                                                 "  Future<void> stop()")}),
     [r"b\.dart:14: Empfänger des Methodenaufrufs in unbekannter Form"]),
    ("Empfänger nicht auflösbar",
     two({DART_B: ("_method.invokeMethod<void>('stop')", "_other.invokeMethod<void>('stop')")}),
     [r"b\.dart:14: Empfänger _other nicht auflösbar \(fail-closed\)"]),
    ("Empfänger mehrdeutig", two({DART_B: ("  final MethodChannel _method;\n", "  final MethodChannel _method;\n"
                                           "  void swap() { _method = _permissions; }\n")}),
     [r"b\.dart:15: Empfänger _method mehrdeutig: ramuri/permissions, ramuri/ppg_camera"]),
    ("Kanal-Objekt links von ?? ohne Parameter MethodChannel?",
     two({DART_B: ("permissions ?? permissionChannel", "_method ?? permissionChannel")}),
     [r"b\.dart:6: Kanal-Objekt '_method \?\? permissionChannel': links von \?\? steht kein Parameter"]),
    ("Helfer: Kanal-Argument nicht auflösbar", two({DART_B: (ASK_P, "_ask(_nope, 'requestCamera')")}),
     [r"b\.dart:10: Empfänger _nope nicht auflösbar"]),
    # Öffentliches Kanal-Objekt einer anderen Datei: nur Adapter-Dateien mit Kanal-Konstruktor zählen.
    ("Kanal-Objekt einer Adapter-Datei mit OptionalMethodChannel",
     two({DART_C: ("const MethodChannel permissionChannel = MethodChannel(",
                   "const MethodChannel permissionChannel = OptionalMethodChannel(")}), []),
    ("Laufvariable als Empfänger, gleichnamige Zuweisung unter app/lib",
     both(sub(DART, "Stream<dynamic>", "Future<void> z() async { for (final d in [_ch]) { await d.invokeMethod('m'); "
                                       "} }\nStream<dynamic>"),
          {"app/lib/x.dart": "class X {}\nvoid f() { var d = 0; d += 1; }\n"}),
     [r"src/a\.dart:8: Empfänger d nicht auflösbar \(fail-closed\)", r"!app/lib/x\.dart"]),
    ("Kanal-Objekt unter app/lib ordnet keinen Empfänger zu",
     both(sub(DART, "Stream<dynamic>", "Future<void> z() => x.invokeMethod('m');\nStream<dynamic>"),
          {"app/lib/y.dart": "final x = const MethodChannel('ramuri/b');\n"}),
     [r"src/a\.dart:8: Empfänger x nicht auflösbar \(fail-closed\)", r"!auf Kanal ramuri/b"]),
    ("Adapter-Datei ohne Kanal-Konstruktor ordnet keinen Empfänger zu",
     two({"app/packages/adapters/lib/src/d.dart": "import 'c.dart';\nfinal x = permissionChannel;\n",
          "app/packages/adapters/lib/src/e.dart": "Future<void> s() => x.invokeMethod('requestCamera');\n"}),
     [r"src/e\.dart:1: Empfänger x nicht auflösbar \(fail-closed\)", r"!auf Kanal ramuri/permissions"]),
    ("Kanal-Objekt im Suchraum mit Zuweisung in anderer Form",
     two({DART_C: ("MethodChannel('ramuri/permissions');\n", "MethodChannel('ramuri/permissions');\n"
                   "void f() { permissionChannel ??= null; }\n"),
          "app/packages/adapters/lib/src/e.dart":
              "Future<void> s() => permissionChannel.invokeMethod('requestCamera');\n"}),
     [r"src/e\.dart:1: Empfänger permissionChannel: Kanal-Objekt in app/packages/adapters/lib/src/c\.dart:3 mit "
      r"Zuweisung in anderer Form \(fail-closed\)"]),
    ("Kotlin-Handler an keinem auflösbaren Konstruktor",
     two({KT_B: ("perm.setMethodCallHandler", "channelFor(messenger).setMethodCallHandler")}),
     [r"B\.kt:13: setMethodCallHandler hängt an keinem MethodChannel-Konstruktor"]),
    ("Kotlin-Handler an einer Variable ohne Konstruktor",
     two({KT_B: ("private val perm = MethodChannel(messenger, \"ramuri/permissions\")", "private val perm = other")}),
     [r"B\.kt:13: setMethodCallHandler an perm: keine Variable mit genau einem MethodChannel-Konstruktor"]),
    ("Kotlin-Handler an einer Variable mit zweitem Wert",
     two({KT_B: ("    init {\n", "    init {\n        perm = MethodChannel(messenger, \"ramuri/ppg_camera\")\n")}),
     [r"B\.kt:14: setMethodCallHandler an perm: keine Variable mit genau einem MethodChannel-Konstruktor"]),
    ("call.method außerhalb eines Handlers",
     two({KT_B: ("    init {\n", "    fun f(call: MethodCall) = call.method == \"stop\"\n    init {\n")}),
     [r"B\.kt:5: call\.method außerhalb eines Handlers"]),
    ("symbolischer Link", {"app/packages/adapters/lib/src/l.dart": ("link", "a.dart")},
     [r"src/l\.dart: symbolischer Link \(fail-closed\)"]),
    ("symbolischer Link auf ein Verzeichnis", {"app/packages/adapters/lib/sub": ("link", "src")},
     [r"lib/sub: symbolischer Link auf ein Verzeichnis"]),
    ("unlesbare Datei", {DART_B: b"\xff\xfe\x00"}, [r"b\.dart: nicht lesbar \(fail-closed\)"]),
    ("Suchpfad fehlt", {KT: None}, [r"app/android/app/src/main/kotlin/: Suchpfad fehlt"]),
    ("Suchpfad ohne Dateien", {KT: None, KT.replace("A.kt", "README.txt"): "x\n"},
     [r"keine \.kt-Dateien gefunden"]),
    ("Zeichenkette nicht beendet", sub(DART, "Stream<dynamic>", "final s = 'offen\nStream<dynamic>"),
     [r"a\.dart:8: Zeichenkette nicht beendet"]),
]

def build(extra):
    d = tempfile.mkdtemp(prefix="check_channels_")
    tree = dict(BASE)
    tree.update(extra)
    for rel, content in tree.items():
        if content is None:
            continue
        p = os.path.join(d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        if isinstance(content, tuple):  # ("link", Ziel relativ zum Ordner des Links)
            os.symlink(content[1], p)
            continue
        open(p, "w" if isinstance(content, str) else "wb").write(content)
    return d

def run(path, d):
    r = subprocess.run([sys.executable, path, d], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr

def main():
    for name, extra, _ in CASES:  # Änderungen, die nicht auf den Grundbaum passten, wären sonst stumm
        for v in extra.values():
            if isinstance(v, tuple) and v[0] != "link":
                sys.exit(f"FEHLER: Fall {name!r}: Änderung {v!r} ohne Grundlage")
    fails = 0
    tmp = tempfile.mkdtemp(prefix="check_channels_bin_")
    try:
        for f in ("check_channels.py", "check_architecture.py"):
            shutil.copy(os.path.join(TOOL, f), tmp)
        script = os.path.join(tmp, "check_channels.py")
        for name, extra, want in CASES:
            d = build(extra)
            try:
                rc, out = run(script, d)
            finally:
                shutil.rmtree(d)
            missing = [w for w in want if not w.startswith("!") and not re.search(w, out)]
            missing += [w for w in want if w.startswith("!") and re.search(w[1:], out)]
            ok = (rc == 0) if not want else (rc == 1 and not missing)
            print(("ok  " if ok else "FEHL") + f"  {name}")
            if not ok:
                fails += 1
                print(f"      Exit {rc}, erwartet {'grün' if not want else missing!r}\n" + out)
    finally:
        shutil.rmtree(tmp)
    rc, out = run(os.path.join(TOOL, "check_channels.py"), REPO)
    print(("ok  " if rc == 0 else "FEHL") + "  echter Baum")
    if rc != 0:
        fails += 1
        print(out)
    if fails:
        print(f"{fails} Fall/Fälle falsch")
        sys.exit(1)
    print(f"{len(CASES) + 1} Fälle richtig")

main()
