#!/usr/bin/env python3
"""Selbsttest für tool/check_debug_code.py.

Statisch: Ein kleiner Nachbau von app/lib/ (Einstieg main_debug.dart, Debug-Quellen unter debug/, Release-Code
daneben) ist grün; jede Einbindung einer Debug-Quelle aus einer anderen Datei ist rot. Artefakt: Ein ZIP ohne Marker
ist grün; ein ZIP mit dem Marker einer Debug-Quelle des Repos (auch debug_ppg_panel.dart) ist rot. Wird eine Regel im
Prüfskript entfernt oder aufgeweicht, wird der zugehörige Fall grün und dieser Test rot."""
import os, subprocess, sys, tempfile, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check_debug_code.py")
REPO = os.path.dirname(HERE)

BASE = {
    "app/lib/main.dart": "import 'app.dart';\n\nvoid main() {}\n",
    "app/lib/main_debug.dart": "import 'app.dart';\nimport 'debug/debug_a.dart';\n"
                               "import 'package:running_app/debug/debug_b.dart';\n",
    "app/lib/app.dart": "import 'package:flutter/widgets.dart';\nimport 'features/x/x.dart';\n"
                        "// import 'debug/debug_a.dart';\n/// Siehe debug/debug_a.dart\n",
    "app/lib/features/x/x.dart": "import '../../ui/debugging_hint.dart';\nimport 'package:other/debug/y.dart';\n",
    "app/lib/ui/debugging_hint.dart": "const String hint = 'debug/';\n",
    "app/lib/debug/debug_a.dart": "import 'debug_b.dart';\n\nconst String aMarker = 'TEST-DEBUG-A-111111';\n",
    "app/lib/debug/debug_b.dart": "import '../app.dart';\n\nconst String bMarker = 'TEST-DEBUG-B-222222';\n",
    "app/test/debug_a_test.dart": "import 'package:running_app/debug/debug_a.dart';\n",
}


def with_file(path, content):
    out = dict(BASE)
    out[path] = content
    return out


# (Name, Dateien, erwartete Meldung oder None für grün)
STATIC = [
    ("Ausgangslage grün", BASE, None),
    ("relativer Import aus dem Release-Code", with_file("app/lib/app.dart", "import 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("package-Import aus einem Feature",
     with_file("app/lib/features/x/x.dart", "import 'package:running_app/debug/debug_b.dart';\n"),
     "app/lib/features/x/x.dart bindet die Debug-Quelle package:running_app/debug/debug_b.dart ein"),
    ("relativer Import mit ../", with_file("app/lib/features/x/x.dart", "import '../../debug/debug_a.dart';\n"),
     "bindet die Debug-Quelle ../../debug/debug_a.dart ein"),
    ("Umweg über ./ und ..", with_file("app/lib/ui/u.dart", "import './../debug/./debug_a.dart';\n"),
     "app/lib/ui/u.dart bindet die Debug-Quelle"),
    ("export", with_file("app/lib/app.dart", 'export "debug/debug_b.dart" show bMarker;\n'),
     "bindet die Debug-Quelle debug/debug_b.dart ein"),
    ("part", with_file("app/lib/app.dart", "part 'debug/debug_a.dart';\n"), "bindet die Debug-Quelle debug/debug_a.dart"),
    ("bedingter Import", with_file("app/lib/app.dart", "import 'stub.dart'\n    if (dart.library.io) "
                                   "'debug/debug_a.dart';\n"), "bindet die Debug-Quelle debug/debug_a.dart"),
    ("Import mit Einrückung und as", with_file("app/lib/app.dart", "  import 'debug/debug_a.dart' as d;\n"),
     "bindet die Debug-Quelle debug/debug_a.dart"),
    ("Datei in Unterordner von debug/", with_file("app/lib/app.dart", "import 'debug/sub/c.dart';\n"),
     "bindet die Debug-Quelle debug/sub/c.dart"),
    ("Package-URI mit ../ im Pfad", with_file("app/lib/features/x/x.dart", "import 'package:running_app/x/../debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart bindet die Debug-Quelle package:running_app/x/../debug/debug_a.dart ein"),
    ("Package-URI mit ./ im Pfad", with_file("app/lib/features/x/x.dart", "import 'package:running_app/./debug/debug_b.dart';\n"),
     "app/lib/features/x/x.dart bindet die Debug-Quelle package:running_app/./debug/debug_b.dart ein"),
    ("Package-URI mit leerem erstem Pfadabschnitt", with_file("app/lib/features/x/x.dart", "import 'package:running_app//debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: Package-URI mit leerem Pfadabschnitt: 'package:running_app//debug/debug_a.dart' "
     "(fail-closed)"),
    ("Package-URI verlässt das Paket",
     with_file("app/lib/features/x/x.dart", "import 'package:running_app/../running_app/debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: Package-URI verlässt das Paket: "
     "'package:running_app/../running_app/debug/debug_a.dart' (fail-closed)"),
    ("Package-URI eines anderen Pakets verlässt das Paket",
     with_file("app/lib/features/x/x.dart", "import 'package:other/../running_app/debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: Package-URI verlässt das Paket: 'package:other/../running_app/debug/debug_a.dart'"),
    ("Package-URI ohne Pfad", with_file("app/lib/features/x/x.dart", "import 'package:running_app';\n"),
     "app/lib/features/x/x.dart: Package-URI ohne Paketname oder Pfad: 'package:running_app' (fail-closed)"),
    ("Prozent im URI", with_file("app/lib/features/x/x.dart", "import 'package:running_app/debu%67/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: Zeichen '%' in URI nicht erlaubt: 'package:running_app/debu%67/debug_a.dart' "
     "(fail-closed)"),
    ("Fragezeichen im URI", with_file("app/lib/features/x/x.dart", "import 'package:running_app/debug/debug_a.dart?x=1';\n"),
     "app/lib/features/x/x.dart: Zeichen '?' in URI nicht erlaubt: 'package:running_app/debug/debug_a.dart?x=1'"),
    ("Raute im URI", with_file("app/lib/features/x/x.dart", "import '../../debug/debug_a.dart#x';\n"),
     "app/lib/features/x/x.dart: Zeichen '#' in URI nicht erlaubt: '../../debug/debug_a.dart#x'"),
    ("Backslash im URI", with_file("app/lib/features/x/x.dart", "import '..\\\\..\\\\debug\\\\debug_a.dart';\n"),
     "app/lib/features/x/x.dart: Backslash in URI nicht erlaubt"),
    ("file:-URI", with_file("app/lib/features/x/x.dart", "import 'file:///repo/app/lib/debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: URI-Schema nicht erlaubt: 'file:///repo/app/lib/debug/debug_a.dart' (fail-closed)"),
    ("absoluter Pfad", with_file("app/lib/features/x/x.dart", "import '/repo/app/lib/debug/debug_a.dart';\n"),
     "app/lib/features/x/x.dart: absoluter Pfad in URI nicht erlaubt: '/repo/app/lib/debug/debug_a.dart'"),
    ("Package-URI außerhalb von debug/ nach Normalisierung grün",
     with_file("app/lib/features/x/x.dart", "import 'package:running_app/debug_hint.dart';\n"
                  "import 'package:running_app/features/../ui/debugging_hint.dart';\n"), None),
    ("aneinandergereihte Zeichenketten als Package-URI",
     with_file("app/lib/app.dart", "import 'package:running_app/de' 'bug/debug_a.dart' as zz;\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt: "
     "\"import 'package:running_app/de' 'bug/debug_a.dart' as zz;\" (fail-closed)"),
    ("aneinandergereihte Zeichenketten als relative URI",
     with_file("app/lib/app.dart", "import 'deb'\n    \"ug/debug_a.dart\";\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt"),
    ("aneinandergereihte Zeichenketten mit Kommentar dazwischen",
     with_file("app/lib/app.dart", "import 'deb' /* x */ 'ug/debug_a.dart';\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt"),
    ("aneinandergereihte Zeichenketten im if-Zweig",
     with_file("app/lib/app.dart", "import 'stub.dart'\n    if (dart.library.io) 'deb' 'ug/debug_a.dart';\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt"),
    ("aneinandergereihte Roh-Zeichenketten als Package-URI",
     with_file("app/lib/app.dart", "import r'package:running_app/de' r'bug/debug_a.dart' as zz;\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt: "
     "\"import r'package:running_app/de' r'bug/debug_a.dart' as zz;\" (fail-closed)"),
    ("aneinandergereihte Roh-Zeichenketten als relative URI",
     with_file("app/lib/app.dart", "import R'deb' r\"ug/debug_a.dart\";\n"),
     "app/lib/app.dart: aneinandergereihte Zeichenketten im URI nicht erlaubt"),
    ("Roh-Zeichenkette als URI",
     with_file("app/lib/app.dart", "import r'package:running_app/debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle package:running_app/debug/debug_a.dart ein"),
    ("dreifache Anführungszeichen als URI",
     with_file("app/lib/app.dart", "import '''debug/debug_a.dart''';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Kommentar mit ; vor der URI",
     with_file("app/lib/app.dart", "import /* ; */ 'package:running_app/debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle package:running_app/debug/debug_a.dart ein"),
    ("Kommentar mit Apostroph vor der URI",
     with_file("app/lib/app.dart", "import /* don't */ 'x/../debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle x/../debug/debug_a.dart ein"),
    ("verschachtelter Kommentar vor der URI",
     with_file("app/lib/app.dart", "import /* a /* ; */ ' */ 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Zeilenkommentar mit Apostroph vor der URI",
     with_file("app/lib/app.dart", "import // it's\n    'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Kommentar mit ; zwischen URI und as",
     with_file("app/lib/app.dart", "import 'stub.dart' /* ; */\n    if (dart.library.io) 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Kommentar nicht beendet",
     with_file("app/lib/app.dart", "import 'app2.dart';\n/* offen\n"),
     "app/lib/app.dart: Kommentar nicht beendet (fail-closed)"),
    ("Zeichenkette nicht beendet",
     with_file("app/lib/app.dart", "import 'debug/debug_a.dart;\n"),
     "app/lib/app.dart: Zeichenkette nicht beendet (fail-closed)"),
    ("Interpolation im URI",
     with_file("app/lib/app.dart", "import 'deb${'ug'}/debug_a.dart';\n"),
     "app/lib/app.dart: Interpolation im URI nicht erlaubt"),
    ("Interpolation mit $name im URI",
     with_file("app/lib/app.dart", "import 'deb$u/debug_a.dart';\n"),
     "app/lib/app.dart: Interpolation im URI nicht erlaubt"),
    ("Kommentar mit Apostroph in ${…} vor dem Import",
     with_file("app/lib/app.dart", "@pragma('${ /* ' */ 1}')\nlibrary;\n\n"
                                   "import 'package:running_app/debug/debug_a.dart' as zz;\n"
                                   "const m = zz.aMarker; // } '\n"),
     "app/lib/app.dart bindet die Debug-Quelle package:running_app/debug/debug_a.dart ein"),
    ("verschachtelter Kommentar mit } in ${…} vor dem Import",
     with_file("app/lib/app.dart", "const p = '${ /* a /* } */ ' */ 1}';\n"
                                   "import 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Zeilenkommentar mit Anführungszeichen in ${…} vor dem Import",
     with_file("app/lib/app.dart", "const p = \"\"\"${ 1 // \"\"\" }\n}\"\"\";\n"
                                   "import 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("Kommentar in ${…} nicht beendet",
     with_file("app/lib/app.dart", "const p = '${ /* offen }';\nimport 'debug/debug_a.dart';\n"),
     "app/lib/app.dart: Kommentar nicht beendet (fail-closed)"),
    ("Import ohne Zeichenkette",
     with_file("app/lib/app.dart", "import\n;\n"),
     "app/lib/app.dart: import ohne Zeichenkette als URI (fail-closed)"),
    ("Direktive ohne ;",
     with_file("app/lib/app.dart", "import 'debug/debug_a.dart'\n"),
     "app/lib/app.dart: import ohne abschließendes ; (fail-closed)"),
    ("Direktiven-Text in Zeichenkette und Kommentar grün",
     with_file("app/lib/app.dart", "import 'features/x/x.dart'; // it's ok\n"
                                   "const s = \"import 'debug/debug_a.dart';\";\n"
                                   "const t = r'$x' '${s.length}';\n/* import 'debug/debug_b.dart'; */\n"), None),
    ("bedingter Import mit zwei Zweigen, zweiter Zweig Debug",
     with_file("app/lib/app.dart", "import 'stub.dart'\n    if (dart.library.io) 'io.dart'\n"
                                   "    if (dart.library.js_interop) 'debug/debug_a.dart';\n"),
     "app/lib/app.dart bindet die Debug-Quelle debug/debug_a.dart ein"),
    ("bedingter Import mit zwei Zweigen und Vergleichswert grün",
     with_file("app/lib/app.dart", "import 'stub.dart'\n    if (dart.library.io == 'true') 'io.dart'\n"
                                   "    if (dart.library.js_interop) 'web.dart';\n"), None),
    ("Ordner debug/ fehlt", {k: v for k, v in BASE.items() if "/debug/" not in k}, "app/lib/debug fehlt"),
]

ARTIFACT = [
    # (Name, Dateien, Einträge des Artefakts, erwartete Meldung oder None)
    ("Artefakt ohne Marker grün", BASE, {"lib/arm64-v8a/libapp.so": b"\x7fELF RUNAPP sonst nichts"}, None),
    ("Marker einer Debug-Quelle im Artefakt", BASE,
     {"classes.dex": b"x", "lib/arm64-v8a/libapp.so": b"\x00TEST-DEBUG-B-222222\x00"},
     "enthält die Debug-Quelle app/lib/debug/debug_b.dart (bMarker in lib/arm64-v8a/libapp.so)"),
    ("Marker im AAB-Modul", BASE, {"base/lib/x86_64/libapp.so": b"..TEST-DEBUG-A-111111.."},
     "app/lib/debug/debug_a.dart (aMarker in base/lib/x86_64/libapp.so)"),
    ("Debug-Quelle ohne Marker", with_file("app/lib/debug/debug_c.dart", "class C {}\n"), {"x": b""},
     "app/lib/debug/debug_c.dart: genau ein Marker"),
    ("Debug-Quelle mit zwei Markern",
     with_file("app/lib/debug/debug_c.dart", "const String cMarker = 'C1';\nconst String dMarker = 'C2';\n"),
     {"x": b""}, "app/lib/debug/debug_c.dart: genau ein Marker"),
    ("Debug-Quelle im Unterordner ohne Marker", with_file("app/lib/debug/sub/c.dart", "class C {}\n"), {"x": b""},
     "app/lib/debug/sub/c.dart: genau ein Marker"),
    ("leerer Ordner debug/", {k: v for k, v in BASE.items() if "/debug/" not in k} | {"app/lib/debug/x.txt": ""},
     {"x": b""}, "keine Debug-Quelle gefunden"),
]


def write_tree(root, tree):
    for path, content in tree.items():
        full = os.path.join(root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as f:
            f.write(content)


def run(*args):
    r = subprocess.run([sys.executable, CHECK, *args], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def judge(name, rc, out, expect):
    ok = rc == 0 if expect is None else (rc == 1 and expect in out)
    print(("OK    " if ok else "FALSCH") + f" {name}" + ("" if ok else f" (rc={rc}): {out.strip()}"))
    return not ok


def main():
    failed = 0
    for name, tree, expect in STATIC:
        with tempfile.TemporaryDirectory() as d:
            write_tree(d, tree)
            failed += judge("statisch: " + name, *run("static", d), expect)
    for name, tree, entries, expect in ARTIFACT:
        with tempfile.TemporaryDirectory() as d:
            write_tree(d, tree)
            art = os.path.join(d, "out.apk")
            with zipfile.ZipFile(art, "w", zipfile.ZIP_DEFLATED) as z:
                for entry, data in entries.items():
                    z.writestr(entry, data)
            failed += judge("Artefakt: " + name, *run("artifact", art, d), expect)
    # Mit den echten Debug-Quellen des Repos: jede trägt einen Marker; der Marker von debug_ppg_panel.dart in einem
    # Artefakt ist rot, ein Artefakt ohne Marker grün. Kein lesbares Artefakt ist rot.
    panel = os.path.join(REPO, "app", "lib", "debug", "debug_ppg_panel.dart")
    with open(panel, encoding="utf-8") as f:
        marker = next(l.split("'")[1] for l in f if l.startswith("const String debugPpgPanelMarker = '"))
    with tempfile.TemporaryDirectory() as d:
        art = os.path.join(d, "release.apk")
        with zipfile.ZipFile(art, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("lib/arm64-v8a/libapp.so", b"\x00" + marker.encode() + b"\x00")
        failed += judge("Repo: Marker von debug_ppg_panel.dart im Release-APK", *run("artifact", art, REPO),
                        "enthält die Debug-Quelle app/lib/debug/debug_ppg_panel.dart (debugPpgPanelMarker")
        with zipfile.ZipFile(art, "w") as z:
            z.writestr("lib/arm64-v8a/libapp.so", b"\x00ohne\x00")
        failed += judge("Repo: Artefakt ohne Marker grün", *run("artifact", art, REPO), None)
        with open(art, "wb") as f:
            f.write(b"kein zip")
        failed += judge("Repo: unlesbares Artefakt", *run("artifact", art, REPO), "nicht lesbar")
        failed += judge("Repo: Artefakt fehlt", *run("artifact", os.path.join(d, "fehlt.apk"), REPO), "nicht lesbar")
    failed += judge("Repo: statisch grün", *run("static", REPO), None)
    rc, out = run()
    ok = rc == 2 and "Aufruf" in out
    print(("OK    " if ok else "FALSCH") + " Aufruf ohne Modus: Exit 2 mit Hilfe" + ("" if ok else f" (rc={rc})"))
    failed += not ok
    print("Selbsttest grün" if not failed else f"Selbsttest rot: {failed} Fälle")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
