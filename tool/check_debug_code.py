#!/usr/bin/env python3
"""Debug-Quellen (app/lib/debug/) gehören nur in den Debug-Einstieg, nie in den Release-Build (SEC-0009).

Aufruf:
  check_debug_code.py static [<repo>]             Gate, statisch: Nur app/lib/main_debug.dart und Dateien unter
                                                  app/lib/debug/ dürfen eine Datei aus app/lib/debug/ per import,
                                                  export oder part einbinden (auch bedingt, relativ oder über
                                                  package:running_app/debug/; Package-URIs normalisiert wie in
                                                  Dart). Fail-closed rot: %, ?, #, Backslash, fremde Schemata
                                                  (auch file:), absolute Pfade und Package-URIs, die das Paket
                                                  verlassen oder mit leerem Pfadabschnitt beginnen, sowie
                                                  aneinandergereihte Zeichenketten als URI ('a' 'b').
  check_debug_code.py artifact <apk|aab> [<repo>]  Release-Artefakt: Jede Datei app/lib/debug/*.dart trägt einen
                                                  Marker (const String <name>Marker = '…';). Keiner davon darf in
                                                  einer Datei des Artefakts stehen.

<repo> ist die Repo-Wurzel (Vorgabe: Elternordner von tool/). Fail-closed: fehlender Ordner, Datei ohne Marker oder
unlesbares Artefakt ist rot. Der Selbsttest tool/check_debug_code_test.py belegt jede Regel als rot."""
import os, posixpath, re, sys, zipfile

PACKAGE = "running_app"
LIB = os.path.join("app", "lib")
DEBUG = os.path.join(LIB, "debug")
ENTRY = os.path.join(LIB, "main_debug.dart")

_DIRECTIVE = re.compile(r"^\s*(?:import|export|part)\b([^;]*);", re.M | re.S)
_STRING = re.compile(r"""(?:'([^']*)'|"([^"]*)")""")
_COMMENT = re.compile(r"/\*.*?(?:\*/|$)|//[^\n]*", re.S)
_MARKER = re.compile(r"^const String (\w+Marker) = '([^']+)';$", re.M)


_SCHEME = re.compile(r"[A-Za-z][\w+.\-]*:")


def check_uri(source, uri):
    """None, wenn die URI aus der Datei source (relativ zur Repo-Wurzel) keine Datei unter app/lib/debug/ meint; sonst
    die Meldung. Fail-closed: jede Form, die sich nicht sicher auflösen lässt, ist rot."""
    bad = [c for c in "%?#" if c in uri]
    if bad:  # Prozent-Kodierung, Abfrage und Fragment könnten Pfade verdecken
        return f"{source}: Zeichen {bad[0]!r} in URI nicht erlaubt: {uri!r} (fail-closed)"
    if "\\" in uri:
        return f"{source}: Backslash in URI nicht erlaubt: {uri!r} (fail-closed)"
    if uri.startswith("dart:"):
        return None
    if uri.startswith("package:"):
        m = re.match(r"package:([^/]+)/(.*)$", uri, re.S)
        if not m:
            return f"{source}: Package-URI ohne Paketname oder Pfad: {uri!r} (fail-closed)"
        name, path = m.groups()
        norm = posixpath.normpath(path)  # wie Dart: ./, ../ und // auflösen
        if norm.startswith("/"):
            return f"{source}: Package-URI mit leerem Pfadabschnitt: {uri!r} (fail-closed)"
        if norm in (".", "..") or norm.startswith("../"):
            return f"{source}: Package-URI verlässt das Paket: {uri!r} (fail-closed)"
        if name != PACKAGE:
            return None
        target = os.path.join(LIB, *norm.split("/"))
    elif _SCHEME.match(uri):
        return f"{source}: URI-Schema nicht erlaubt: {uri!r} (fail-closed)"
    elif uri.startswith("/"):
        return f"{source}: absoluter Pfad in URI nicht erlaubt: {uri!r} (fail-closed)"
    else:
        target = os.path.normpath(os.path.join(os.path.dirname(source), uri))
    if target == DEBUG or target.startswith(DEBUG + os.sep):
        return f"{source} bindet die Debug-Quelle {uri} ein (nur {ENTRY} und {DEBUG}/ dürfen das)"
    return None


def check_static(root):
    lib = os.path.join(root, LIB)
    if not os.path.isdir(os.path.join(root, DEBUG)):
        return [f"{DEBUG} fehlt"]
    errors = []
    for d, _, files in os.walk(lib):
        for name in sorted(files):
            if not name.endswith(".dart"):
                continue
            rel = os.path.relpath(os.path.join(d, name), root)
            if rel == ENTRY or rel.startswith(DEBUG + os.sep):
                continue
            with open(os.path.join(root, rel), encoding="utf-8") as f:
                text = f.read()
            for m in _DIRECTIVE.finditer(text):
                body, prev = m.group(1), None
                for s in _STRING.finditer(body):
                    if prev is not None and not _COMMENT.sub("", body[prev:s.start()]).strip():
                        # Dart fügt direkt aufeinanderfolgende Zeichenketten zu einer URI zusammen; Teilstücke
                        # einzeln zu prüfen hieße, 'package:running_app/de' 'bug/…' zu übersehen.
                        errors.append(f"{rel}: aneinandergereihte Zeichenketten im URI nicht erlaubt: "
                                      f"{m.group(0).strip()!r} (fail-closed)")
                        break
                    prev = s.end()
                else:
                    for s in _STRING.finditer(body):
                        uri = s.group(1) if s.group(1) is not None else s.group(2)
                        error = check_uri(rel, uri)
                        if error:
                            errors.append(error)
    return errors


def markers(root):
    """(Marker je Datei unter app/lib/debug/, Fehler). Jede .dart-Datei braucht genau einen Marker."""
    debug = os.path.join(root, DEBUG)
    if not os.path.isdir(debug):
        return [], [f"{DEBUG} fehlt"]
    found, errors = [], []
    for d, _, files in os.walk(debug):
        for name in sorted(files):
            if not name.endswith(".dart"):
                continue
            rel = os.path.relpath(os.path.join(d, name), root)
            with open(os.path.join(root, rel), encoding="utf-8") as f:
                hits = _MARKER.findall(f.read())
            if len(hits) != 1:
                errors.append(f"{rel}: genau ein Marker (const String <name>Marker = '…';) erwartet, gefunden: "
                              f"{len(hits)}")
                continue
            found.append((rel, hits[0][0], hits[0][1]))
    if not found and not errors:
        errors.append(f"{DEBUG}: keine Debug-Quelle gefunden")
    return found, errors


def check_artifact(path, root):
    found, errors = markers(root)
    if errors:
        return errors
    try:
        with zipfile.ZipFile(path) as z:
            for entry in z.namelist():
                data = z.read(entry)
                for rel, name, marker in found:
                    if marker.encode() in data:
                        errors.append(f"{os.path.basename(path)} enthält die Debug-Quelle {rel} ({name} in {entry})")
    except (OSError, zipfile.BadZipFile) as e:
        return [f"{path}: nicht lesbar ({e})"]
    return errors


def main(argv):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if len(argv) in (2, 3) and argv[1] == "static":
        root = argv[2] if len(argv) == 3 else here
        errors = check_static(root)
        ok = f"Debug-Quellen nur aus {ENTRY} und {DEBUG}/ eingebunden"
    elif len(argv) in (3, 4) and argv[1] == "artifact":
        root = argv[3] if len(argv) == 4 else here
        errors = check_artifact(argv[2], root)
        ok = f"Keine Debug-Quelle aus {DEBUG}/ in {os.path.basename(argv[2])} (Marker je Datei geprüft)"
    else:
        print(__doc__.split("\n\n")[1])
        return 2
    for e in errors:
        print(e)
    if not errors:
        print(ok)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
