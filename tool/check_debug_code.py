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
                                                  aneinandergereihte Zeichenketten als URI ('a' 'b', auch r'a'
                                                  r'b'), Interpolation und nicht lesbare Direktiven. Kommentare
                                                  und Zeichenketten werden wie in Dart zerlegt, auch im
                                                  Ausdruck einer Interpolation ${…}.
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

_MARKER = re.compile(r"^const String (\w+Marker) = '([^']+)';$", re.M)


def tokens(text):
    """(Token, Fehler) eines Dart-Texts. Token: (Art, Wert, Anfang, Ende) mit Art "str" (Wert: Inhalt wie im Quelltext,
    Escapes unverändert; None bei Interpolation ${…}/$name), "word" oder "sym". Kommentare (auch verschachtelt) fallen
    weg. Fail-closed: ein unbeendeter Kommentar oder eine unbeendete Zeichenkette ist ein Fehler."""
    out, t, n, i = [], text, len(text), 0
    while i < n:
        c = t[i]
        if c.isspace():
            i += 1
        elif t.startswith("//", i) or t.startswith("/*", i):
            i = _comment_end(t, i)
            if i is None:
                return out, "Kommentar nicht beendet (fail-closed)"
        elif c in "'\"" or (c in "rR" and t[i + 1:i + 2] in ("'", '"')):
            j, error = _string(t, i)
            if error:
                return out, error
            out.append(("str",) + j)
            i = j[2]
        elif c.isalnum() or c in "_$":
            j = i
            while j < n and (t[j].isalnum() or t[j] in "_$"):
                j += 1
            out.append(("word", t[i:j], i, j))
            i = j
        else:
            out.append(("sym", c, i, i + 1))
            i += 1
    return out, None


def _comment_end(t, i):
    """Ende des Kommentars ab i (// bis zum Zeilenende, /* … */ auch verschachtelt); None, wenn er nicht endet."""
    n = len(t)
    if t.startswith("//", i):
        j = t.find("\n", i)
        return n if j < 0 else j
    lvl, j = 1, i + 2
    while j < n and lvl:
        if t.startswith("/*", j):
            lvl, j = lvl + 1, j + 2
        elif t.startswith("*/", j):
            lvl, j = lvl - 1, j + 2
        else:
            j += 1
    return None if lvl else j


def _string(t, i):
    """((Inhalt oder None, Anfang, Ende), Fehler) der Zeichenkette ab i (mit Präfix r/R, auch dreifach)."""
    start, raw = i, t[i] in "rR"
    i += raw
    q = t[i]
    triple = t.startswith(q * 3, i)
    close = q * 3 if triple else q
    i += len(close)
    begin, interp, depth = i, False, 0
    while i < len(t):
        if depth:  # Ausdruck in ${…}: Kommentare und Zeichenketten darin überspringen, Klammern zählen
            if t.startswith("//", i) or t.startswith("/*", i):
                # wie außerhalb: sonst verschöbe ein ' oder } im Kommentar das Ende der Zeichenkette
                i = _comment_end(t, i)
                if i is None:
                    return None, "Kommentar nicht beendet (fail-closed)"
                continue
            if t[i] in "'\"" or (t[i] in "rR" and t[i + 1:i + 2] in ("'", '"')):
                inner, error = _string(t, i)
                if error:
                    return None, error
                i = inner[2]
                continue
            depth += {"{": 1, "}": -1}.get(t[i], 0)
            i += 1
            continue
        if not raw and t[i] == "\\":
            i += 2
            continue
        if not raw and t.startswith("${", i):
            interp, depth, i = True, 1, i + 2
            continue
        if not raw and t[i] == "$":
            interp = True
        if t.startswith(close, i):
            return (None if interp else t[begin:i], start, i + len(close)), None
        if t[i] == "\n" and not triple:
            break
        i += 1
    return None, "Zeichenkette nicht beendet (fail-closed)"


def directive_uris(rel, text):
    """(URIs, Fehler) aller import-, export- und part-Direktiven der Datei rel, lexikalisch zerlegt (Kommentare und
    Zeichenketten wie in Dart). Fail-closed rot: nicht Lesbares, aneinandergereihte Zeichenketten als URI ('a' 'b',
    auch r'a' r'b' oder mit Kommentar dazwischen), Interpolation und eine Direktive ohne Zeichenkette oder ohne ;."""
    toks, error = tokens(text)
    if error:
        return [], [f"{rel}: {error}"]
    uris, errors = [], []
    for k, (kind, value, start, _) in enumerate(toks):
        if kind != "word" or value not in ("import", "export", "part"):
            continue
        if k and toks[k - 1][1] == ".":
            continue  # Zugriff auf ein Mitglied, keine Direktive
        nxt = k + 1
        if value == "part" and nxt < len(toks) and toks[nxt][1] == "of":
            nxt += 1
        if nxt >= len(toks) or toks[nxt][0] != "str":
            if value != "part" and (start == 0 or text[start - 1] == "\n"):
                errors.append(f"{rel}: {value} ohne Zeichenkette als URI (fail-closed)")
            continue
        end = next((j for j in range(nxt, len(toks)) if toks[j][1] == ";"), None)
        if end is None:
            errors.append(f"{rel}: {value} ohne abschließendes ; (fail-closed)")
            continue
        body = toks[nxt:end]
        shown = text[start:toks[end][3]]
        if any(a[0] == "str" and b[0] == "str" for a, b in zip(body, body[1:])):
            # Dart fügt direkt aufeinanderfolgende Zeichenketten zu einer URI zusammen; Teilstücke einzeln zu prüfen
            # hieße, 'package:running_app/de' 'bug/…' zu übersehen.
            errors.append(f"{rel}: aneinandergereihte Zeichenketten im URI nicht erlaubt: {shown!r} (fail-closed)")
            continue
        strs = [tok[1] for tok in body if tok[0] == "str"]
        if any(s is None for s in strs):
            errors.append(f"{rel}: Interpolation im URI nicht erlaubt: {shown!r} (fail-closed)")
            continue
        uris += strs
    return uris, errors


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
            uris, found = directive_uris(rel, text)
            errors += found
            for uri in uris:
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
