#!/usr/bin/env python3
"""Gate-Schritt "Architektur": Zyklen-Ratsche für core-Module und App-Features, lib/ui ohne Feature-Importe, Fakes
nur in Debug und Tests, Plattformkanäle nur in adapters, Ortszeit in core nur über Clock.
Aufruf: check_architecture.py [Repo-Wurzel].

Modulbegriff (Regel in docs/architecture/code-map.md):
- core: Ordner unter app/packages/core/lib/src/<modul>/. ports, fakes, testing und Barrels (core.dart, fakes.dart …)
  liegen außerhalb von src/ und sind keine Module. Dateien direkt in src/ (z. B. algorithm_category.dart) sind keine
  Module; Kanten über sie hinweg werden durchgereicht (A → src/x.dart → B zählt als A → B).
- App: Ordner unter app/lib/features/<feature>/.
- Kante: import, export oder part einer Datei des anderen Moduls, relativ oder über package:core/src/… bzw.
  package:running_app/features/…; bedingte Importe zählen mit jeder URI. Erzeugte Dateien (*.g.dart) zählen mit.

Ratsche: Gezählt werden Module in starken Zusammenhangskomponenten mit mehr als einem Knoten (Tarjan). Mehr als die
Grundlinie ist rot (mit Komponente, Modulnamen und je Modul der Kante Datei:Zeile, die seinen Zyklus schließt), weniger
ebenfalls rot mit "Grundlinie auf <n> senken" - so sinkt sie mit jedem Fix.

Blattmodule (CORE_LEAF_MODULES): importieren kein anderes core-Modul, auch nicht über Dateien direkt in src/. Fehlt
ein Blattmodul im Baum, ist das rot.

Obere Module (CORE_TOP_MODULES): kein anderes core-Modul importiert sie, auch nicht über Dateien direkt in src/
(z. B. algorithms: die Registry liegt über fitness, plan und prediction). Fehlt ein oberes Modul im Baum, ist das rot.

Gemeinsame Oberfläche (APP_UI): Dateien unter app/lib/ui/ (auch ui/format/, ui/charts/) importieren, exportieren und
binden nichts aus app/lib/features/ ein, weder relativ noch über package:running_app/features/…, auch nicht über
Dateien unter app/lib/ außerhalb von features/ und ui/ (Wurzeldateien wie app_dependencies.dart, Ordner wie debug/):
Diese werden transitiv verfolgt (jede Datei höchstens einmal). Rot ist die Direktive der ui-Datei, die die Kette
beginnt, mit Feature und Kette. Ein fehlendes oder unlesbares Ziel in der Kette ist rot, außer unter app/lib/l10n/
(generierte Lokalisierung, nicht eingecheckt). Fehlt app/lib/ui/, ist das rot.

Fakes (CORE_FAKES): Das Barrel package:core/fakes.dart und Dateien unter app/packages/core/lib/fakes/ dürfen nur
app/lib/main_debug.dart, Dateien unter app/lib/debug/ (FAKES_ALLOWED) sowie die Fakes selbst importieren, exportieren
oder einbinden; Testordner und integration_test/ liegen außerhalb von lib/ und werden nicht geprüft. Jede andere Datei
unter app/lib/ oder app/packages/<paket>/lib/ mit einer solchen Direktive (relativ, über package:core/… oder in einem
bedingten Import) ist rot, auch core.dart selbst. Gibt es unter app/packages/ kein Paket mit lib/, ist das rot.

Plattformkanäle (CHANNEL_ALLOWED): Die Bezeichner MethodChannel, OptionalMethodChannel, EventChannel,
BasicMessageChannel, BinaryMessenger und defaultBinaryMessenger (CHANNEL_TYPES) sowie die Kanalaufrufe invokeMethod,
invokeMapMethod, invokeListMethod, receiveBroadcastStream, setMethodCallHandler, setMessageHandler und binaryMessenger
(CHANNEL_CALLS, auch an einem aus adapters exportierten Kanal) stehen im Code (ohne Kommentare und Zeichenketten) nur
unter app/packages/adapters/lib/ und in app/lib/app_dependencies.dart. Jede andere Datei unter
app/lib/ oder app/packages/<paket>/lib/ mit einem solchen Bezeichner ist rot, auch qualifiziert (services.MethodChannel)
oder in show/hide. Ausnahmen stehen ausdrücklich in CHANNEL_ALLOWED; der Messweg unter Validierungssperre
(method_channel_ppg_camera.dart) liegt schon unter adapters und braucht keine.

Ortszeit (LOCAL_TIME_ALLOWED): Unter app/packages/core/lib/ stehen toLocal, timeZoneOffset, DateTime.now und
DateTime.timestamp (LOCAL_TIME_WORD, im Code ohne Kommentare und Zeichenketten, auch als Tear-off oder qualifiziert)
nur in ports/clock.dart und in den ausdrücklich gelisteten Ausnahmen (LOCAL_TIME_EXCEPTIONS, je mit Begründung).
Fachlogik nimmt Zeit und Zone nur über den Port Clock (now, utcOffsetAt); Hilfen in src/calendar/local_time.dart.
Eine Ausnahme, deren Datei fehlt oder keinen Treffer mehr hat, ist rot (veraltet).

Fail-closed: fehlende Suchpfade, unlesbare Dateien, symbolische Links, Direktiven ohne lesbare URI, unbekannte
URI-Schemata und der Barrel-Import package:core/core.dart innerhalb von core/lib/src sind rot."""
import os, re, sys

# Grundlinie: gemessener Stand. Nur senken (der Hinweis nennt den neuen Wert), nie erhöhen.
CORE_CYCLE_MODULES = 3
APP_CYCLE_FEATURES = 8

# Blattmodule in core: keine Kante zu einem anderen Modul unter src/ (Regel in docs/architecture/code-map.md).
CORE_LEAF_MODULES = ("calendar",)

# Obere Module in core: kein anderes Modul unter src/ hat eine Kante zu ihnen (Regel in docs/architecture/code-map.md).
CORE_TOP_MODULES = ("algorithms",)

CORE_SRC = "app/packages/core/lib/src/"
APP_FEATURES = "app/lib/features/"
APP_UI = "app/lib/ui/"
APP_PACKAGE = "running_app"

errors = []

def err(rel, line, msg):
    errors.append(f"{rel}:{line}: {msg}" if line else f"{rel}: {msg}")

# --- Lexer: Kommentare entfernen, Zeichenketten durch Platzhalter ersetzen ----------------------------------
PH = re.compile(r"\x01(\d+)\x02")

def lex(text, rel):
    """Rückgabe (code, strs): Kommentare entfernt, Zeichenketten als \\x01N\\x02 (Inhalt in strs[N], ein Ausdruck
    ${…} als \\x03). Zeilenumbrüche bleiben erhalten. Unbeendete Kommentare oder Zeichenketten sind rot."""
    code, strs = [], []
    t, n, i, line = text, len(text), 0, 1
    stack, depth, ctx = [], 0, None  # ctx = [quote, triple, raw, buf, startline]
    while i < n:
        c = t[i]
        if ctx is None:
            if t.startswith("//", i):
                j = t.find("\n", i)
                i = n if j < 0 else j
                continue
            if t.startswith("/*", i):
                lvl, j = 1, i + 2
                while j < n and lvl:
                    if t.startswith("/*", j):
                        lvl, j = lvl + 1, j + 2
                    elif t.startswith("*/", j):
                        lvl, j = lvl - 1, j + 2
                    else:
                        j += 1
                if lvl:
                    err(rel, line, "Kommentar nicht beendet (fail-closed)")
                    return "".join(code), strs
                k = t.count("\n", i, j)
                code.append("\n" * k)
                line += k
                i = j
                continue
            raw, k = False, i
            if c == "r" and t[i + 1:i + 2] in ("'", '"') and not (i > 0 and re.match(r"[\w$]", t[i - 1])):
                raw, k = True, i + 1
            if t[k:k + 1] in ("'", '"') and (k == i or raw):
                q = t[k]
                triple = t.startswith(q * 3, k)
                ctx = [q, triple, raw, [], line]
                i = k + (3 if triple else 1)
                continue
            if stack and c == "{":
                depth += 1
            elif stack and c == "}":
                if depth == 0:
                    ctx, depth = stack.pop()
                    i += 1
                    continue
                depth -= 1
            if c == "\n":
                line += 1
            code.append(c)
            i += 1
            continue
        q, triple, raw, buf, _ = ctx
        if c == "\\" and not raw and i + 1 < n:
            buf.append(t[i:i + 2])
            line += t[i:i + 2].count("\n")
            i += 2
            continue
        if not raw and t.startswith("${", i):
            buf.append("\x03")
            stack.append((ctx, depth))
            ctx, depth = None, 0
            i += 2
            continue
        if not raw and c == "$" and re.match(r"[A-Za-z_]", t[i + 1:i + 2]):
            buf.append("\x03")
        end = t.startswith(q * 3, i) if triple else (c == q)
        if end or (c == "\n" and not triple):
            if not end:
                err(rel, ctx[4], "Zeichenkette nicht beendet (fail-closed)")
            body = "".join(buf)
            strs.append(body)
            code.append("\x01%d\x02" % (len(strs) - 1) + "\n" * body.count("\n"))
            i += (3 if triple else 1) if end else 0
            ctx = None
            continue
        buf.append(c)
        if c == "\n":
            line += 1
        i += 1
    if ctx is not None or stack:
        err(rel, ctx[4] if ctx else line, "Zeichenkette nicht beendet (fail-closed)")
    return "".join(code), strs

DIRECTIVE = re.compile(r"(?<![\w$.])(import|export|part)(?!\s+of\b)\s*(?=\x01)([^;]*);")

def directives(rel, text):
    """[(Zeile, URI)] aller import/export/part-Direktiven."""
    code, strs = lex(text, rel)
    out = []
    for m in DIRECTIVE.finditer(code):
        kind, body = m.groups()
        line = code.count("\n", 0, m.start()) + 1
        uris = [strs[int(x)] for x in PH.findall(body)]
        if re.search(r"\x02\s*\x01", body):
            err(rel, line, f"{kind}: aneinandergereihte Zeichenketten im URI (fail-closed)")
            continue
        if not uris or any("\x03" in u for u in uris):
            err(rel, line, f"{kind} ohne lesbare URI (fail-closed)")
            continue
        out += [(line, u) for u in uris]
    # Direktive am Zeilenanfang (dart format setzt sie in Spalte 0) ohne Zeichenkette als URI ist unbekannt.
    for m in re.finditer(r"^(import|export)\b(?!\s*\x01)", code, re.M):
        err(rel, code.count("\n", 0, m.start()) + 1, f"{m.group(1)}: unbekannte Form (fail-closed)")
    return out

# --- Dateien ------------------------------------------------------------------------------------------------
def collect(root, rel_dir):
    base = os.path.join(root, rel_dir)
    if os.path.islink(base.rstrip("/")) or not os.path.isdir(base):
        err(rel_dir, 0, "Suchpfad fehlt (fail-closed)")
        return []
    out = []
    for d, dn, fs in os.walk(base):
        reld = os.path.relpath(d, root).replace(os.sep, "/")
        for x in list(dn):
            if os.path.islink(os.path.join(d, x)):
                err(f"{reld}/{x}", 0, "symbolischer Link auf ein Verzeichnis in einem Suchpfad (fail-closed)")
                dn.remove(x)
        dn.sort()
        for f in sorted(fs):
            p = os.path.join(d, f)
            if f.endswith(".dart"):
                if os.path.islink(p):
                    err(f"{reld}/{f}", 0, "symbolischer Link (fail-closed)")
                else:
                    out.append(f"{reld}/{f}")
    if not out:
        err(rel_dir, 0, "keine Dart-Dateien gefunden (fail-closed)")
    return out

def resolve(rel, line, uri, package_uri):
    """Zielpfad relativ zur Wurzel oder None (außerhalb des Graphen). package_uri: (Paketname, Pfadpräfix im Repo)."""
    if uri.startswith("dart:"):
        return None
    if "%" in uri:  # Prozent-Kodierung könnte Pfade verdecken
        err(rel, line, f"Prozent-Kodierung in URI nicht erlaubt: {uri!r} (fail-closed)")
        return None
    for ch, what in (("?", "Fragezeichen"), ("#", "Raute")):  # Abfrage und Fragment könnten Pfade verdecken
        if ch in uri:
            err(rel, line, f"{what} in URI nicht erlaubt: {uri!r} (fail-closed)")
            return None
    m = re.match(r"package:([^/]+)/(.*)$", uri)
    if m:
        name, path = m.groups()
        norm = os.path.normpath(path).replace(os.sep, "/")  # wie Dart: ./, ../ und // auflösen
        if "\\" in path:
            err(rel, line, f"Backslash in URI nicht erlaubt: {uri!r} (fail-closed)")
            return None
        if norm.startswith("/"):
            err(rel, line, f"Package-URI mit leerem Pfadabschnitt: {uri!r} (fail-closed)")
            return None
        if norm in (".", "..") or norm.startswith("../"):
            err(rel, line, f"Package-URI verlässt das Paket: {uri!r} (fail-closed)")
            return None
        pkg, base = package_uri
        return base + norm if name == pkg else None
    if re.match(r"[A-Za-z][\w+.\-]*:", uri) or uri.startswith("/") or "\\" in uri:
        err(rel, line, f"URI-Schema nicht erlaubt: {uri!r} (fail-closed)")
        return None
    return os.path.normpath(os.path.join(os.path.dirname(rel), uri)).replace(os.sep, "/")

def module_of(path, prefix):
    if not path.startswith(prefix):
        return None
    rest = path[len(prefix):]
    return rest.split("/", 1)[0] if "/" in rest else ("." + rest)  # ".datei.dart" = Datei direkt im Präfix

def build_graph(root, prefix, package_uri, barrel=None):
    """Kanten {Modul: {Zielmodul: (Datei, Zeile)}} zwischen Modulen; Dateien direkt im Präfix werden durchgereicht."""
    raw = {}  # Knoten (Modul oder .datei) -> {Ziel: (Datei, Zeile)}
    files = collect(root, prefix)
    for rel in files:
        try:
            text = open(os.path.join(root, rel), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            err(rel, 0, "nicht lesbar (fail-closed)")
            continue
        src = module_of(rel, prefix)
        raw.setdefault(src, {})
        for line, uri in directives(rel, text):
            if barrel and resolve(rel, line, uri, package_uri) == resolve(rel, line, barrel, package_uri):
                err(rel, line, f"Barrel {uri} innerhalb der Module verdeckt Kanten; Datei direkt importieren")
                continue
            target = resolve(rel, line, uri, package_uri)
            if target is None:
                continue
            if target.startswith(prefix) and not target.endswith(".dart"):
                err(rel, line, f"Ziel ist keine Dart-Datei: {uri!r} (fail-closed)")
                continue
            dst = module_of(target, prefix)
            if dst is not None and dst != src:
                raw[src].setdefault(dst, (rel, line))
    modules = sorted(m for m in raw if not m.startswith("."))
    graph = {}
    for m in modules:
        out, seen, todo = {}, set(), [(t, loc) for t, loc in raw[m].items()]
        while todo:
            t, loc = todo.pop(0)
            if t in seen:
                continue
            seen.add(t)
            if t.startswith("."):
                todo += [(u, loc) for u in raw.get(t, {})]
            elif t != m:
                out.setdefault(t, loc)
        graph[m] = out
    return graph, len(files)

def sccs(graph):
    """Tarjan (iterativ). Liste der Komponenten, jede sortiert."""
    index, low, on, stack, out, counter = {}, {}, set(), [], [], [0]
    for start in sorted(graph):
        if start in index:
            continue
        work = [(start, iter(sorted(graph[start])))]
        index[start] = low[start] = counter[0]; counter[0] += 1
        stack.append(start); on.add(start)
        while work:
            v, it = work[-1]
            w = next(it, None)
            if w is not None:
                if w not in graph:
                    continue
                if w not in index:
                    index[w] = low[w] = counter[0]; counter[0] += 1
                    stack.append(w); on.add(w)
                    work.append((w, iter(sorted(graph[w]))))
                elif w in on:
                    low[v] = min(low[v], index[w])
                continue
            work.pop()
            if work:
                low[work[-1][0]] = min(low[work[-1][0]], low[v])
            if low[v] == index[v]:
                comp = []
                while True:
                    w = stack.pop(); on.discard(w); comp.append(w)
                    if w == v:
                        break
                out.append(sorted(comp))
    return sorted(out, key=lambda c: (-len(c), c))

def closing_cycle(graph, comp, m):
    """Kürzester Zyklus m → … → m innerhalb der Komponente (Breitensuche)."""
    members, prev, queue = set(comp), {}, [m]
    while queue:
        v = queue.pop(0)
        for w in sorted(graph[v]):
            if w not in members:
                continue
            if w == m:
                path = [v]
                while path[-1] != m:
                    path.append(prev[path[-1]])
                return [m] + list(reversed(path[:-1])) + [m] if v != m else [m, m]
            if w not in prev:
                prev[w] = v
                queue.append(w)
    return [m]

def check(name, graph, comps, baseline, const):
    cyc = [c for c in comps if len(c) > 1]
    n = sum(len(c) for c in cyc)
    print(f"{name}: {len(graph)} Module, {n} in Zyklen (Grundlinie {const} = {baseline})")
    for c in cyc:
        print(f"  Komponente ({len(c)}): {', '.join(c)}")
    if n > baseline:
        err(name, 0, f"{n} Module in Zyklen, Grundlinie {baseline}: neuer Zyklus. Kante entfernen oder Code verschieben "
                     f"(Regeln: docs/architecture/code-map.md)")
        for c in cyc:
            print(f"  Zyklus in {name}: {', '.join(c)}")
            for m in c:
                path = closing_cycle(graph, c, m)
                if len(path) < 2:
                    continue
                f, l = graph[m][path[1]]
                print(f"    {m} → {path[1]}: {f}:{l} (zurück über {' → '.join(path[1:])})")
    elif n < baseline:
        err(name, 0, f"{n} Module in Zyklen, weniger als die Grundlinie: Grundlinie auf {n} senken "
                     f"({const} in tool/check_architecture.py)")

def check_leaves(name, graph, leaves, const):
    for m in leaves:
        if m not in graph:
            err(name, 0, f"Blattmodul {m} fehlt ({const} in tool/check_architecture.py, fail-closed)")
            continue
        for t, (f, l) in sorted(graph[m].items()):
            err(f, l, f"Blattmodul {m} importiert Modul {t} ({const}; Regeln: docs/architecture/code-map.md)")

def check_tops(name, graph, tops, const):
    for m in tops:
        if m not in graph:
            err(name, 0, f"Oberes Modul {m} fehlt ({const} in tool/check_architecture.py, fail-closed)")
            continue
        for src in sorted(graph):
            if src != m and m in graph[src]:
                f, l = graph[src][m]
                err(f, l, f"Modul {src} importiert oberes Modul {m} ({const}; Regeln: docs/architecture/code-map.md)")

APP_LIB = "app/lib/"
APP_PACKAGES = "app/packages/"
CORE_LIB = "app/packages/core/lib/"
CORE_FAKES = (CORE_LIB + "fakes.dart", CORE_LIB + "fakes/")  # Barrel und Ordner der Fakes
FAKES_ALLOWED = ("app/lib/main_debug.dart", "app/lib/debug/")  # Debug-Einstieg; Fakes selbst: CORE_FAKES
# Plattformkanäle nur hier (Regel in docs/architecture/code-map.md, Vertrag docs/contracts/channels.md).
CHANNEL_ALLOWED = ("app/packages/adapters/lib/", "app/lib/app_dependencies.dart")
CHANNEL_TYPES = ("MethodChannel", "OptionalMethodChannel", "EventChannel", "BasicMessageChannel", "BinaryMessenger",
                 "defaultBinaryMessenger")
# Aufrufe an einem Kanal (auch über einen aus adapters exportierten Kanal) zählen wie die Typen selbst.
CHANNEL_CALLS = ("invokeMethod", "invokeMapMethod", "invokeListMethod", "receiveBroadcastStream",
                 "setMethodCallHandler", "setMessageHandler", "binaryMessenger")
CHANNEL_WORD = re.compile(r"(?<![\w$])(" + "|".join(CHANNEL_TYPES + CHANNEL_CALLS) + r")(?![\w$])")
APP_L10N = "app/lib/l10n/"  # generierte Lokalisierung: fehlt sie (nicht eingecheckt), wird sie übersprungen

def lib_targets(root, rel, cache):
    """Ziele unter app/lib/ der Direktiven einer Datei als [(Zeile, Ziel)] oder None (fehlt, Link, nicht lesbar)."""
    if rel not in cache:
        p = os.path.join(root, rel)
        try:
            if os.path.islink(p) or not rel.endswith(".dart"):
                raise OSError
            text = open(p, encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            cache[rel] = None
            return None
        out = []
        for line, uri in directives(rel, text):
            target = resolve(rel, line, uri, (APP_PACKAGE, APP_LIB))
            if target is not None and target.startswith(APP_LIB):
                out.append((line, target))
        cache[rel] = out
    return cache[rel]

def ui_chain(root, first, cache):
    """Breitensuche ab einer Wurzeldatei (unter app/lib/, nicht in features/ oder ui/) durch weitere solche Dateien.
    Rückgabe (Art, Kette): ("feature", [(Datei, Zeile), …, Ziel]) bzw. ("missing", [(Datei, Zeile), …, Ziel]) für ein
    fehlendes oder unlesbares Ziel, oder None. Jede Datei wird höchstens einmal besucht (Zyklen enden)."""
    seen, queue = {first}, [(first, [])]
    while queue:
        cur, hops = queue.pop(0)
        if cur.startswith(APP_FEATURES):
            return "feature", hops + [cur]
        targets = lib_targets(root, cur, cache)
        if targets is None:
            if cur.startswith(APP_L10N) and not os.path.lexists(os.path.join(root, cur)):
                continue
            return "missing", hops + [cur]
        for line, target in targets:
            if target.startswith(APP_UI) or target in seen:
                continue  # Dateien unter app/lib/ui/ prüft check_ui selbst
            seen.add(target)
            queue.append((target, hops + [(cur, line)]))
    return None

def check_ui(root):
    """Keine Datei unter APP_UI erreicht eine Datei unter APP_FEATURES, direkt oder über Wurzeldateien unter app/lib/
    (Regel in docs/architecture/code-map.md)."""
    files = collect(root, APP_UI)
    cache = {}
    short = lambda path: path[len(APP_LIB):] if path.startswith(APP_LIB) else path
    for rel in files:
        try:
            text = open(os.path.join(root, rel), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            err(rel, 0, "nicht lesbar (fail-closed)")
            continue
        for line, uri in directives(rel, text):
            target = resolve(rel, line, uri, (APP_PACKAGE, APP_LIB))
            if target is None or not target.startswith(APP_LIB) or target.startswith(APP_UI):
                continue
            found = ui_chain(root, target, cache)
            if found is None:
                continue
            kind, chain = found
            hops = chain[:-1]  # [(Datei, Zeile der weiterführenden Direktive)], erste Datei ist das Ziel von uri
            via = " → ".join([uri] + [short(f) for f, _ in hops[1:]] + ([short(chain[-1])] if hops else []))
            if hops:
                via += " (Kanten: " + ", ".join(f"{short(f)}:{l}" for f, l in hops) + ")"
            if kind == "feature":
                feature = module_of(chain[-1], APP_FEATURES)
                how = f"über {via}" if len(chain) > 1 else f"({uri})"
                err(rel, line, f"lib/ui importiert Feature {feature.lstrip('.')} {how}; Gemeinsames gehört nach "
                               f"app/lib/ui/, Features nur über Routen bzw. app_dependencies (Regeln: "
                               f"docs/architecture/code-map.md)")
            else:
                err(rel, line, f"lib/ui: Ziel {short(chain[-1])} fehlt oder ist nicht lesbar (über {via}, fail-closed)")
    return len(files)

def is_fake(path):
    return path == CORE_FAKES[0] or path.startswith(CORE_FAKES[1])

def check_fakes(root):
    """Fakes nur im Debug-Einstieg (FAKES_ALLOWED) und in den Fakes selbst; geprüft werden app/lib/ und
    app/packages/<paket>/lib/ (Regel in docs/architecture/code-map.md)."""
    dirs = [APP_LIB]
    base = os.path.join(root, APP_PACKAGES)
    if os.path.isdir(base) and not os.path.islink(base.rstrip("/")):
        for name in sorted(os.listdir(base)):
            if os.path.isdir(os.path.join(base, name, "lib")):
                dirs.append(f"{APP_PACKAGES}{name}/lib/")
    if len(dirs) == 1:
        err(APP_PACKAGES, 0, "keine Pakete mit lib/ gefunden (fail-closed)")
    n = 0
    for d in dirs:
        for rel in collect(root, d):
            if is_fake(rel) or rel == FAKES_ALLOWED[0] or rel.startswith(FAKES_ALLOWED[1]):
                continue
            n += 1
            try:
                text = open(os.path.join(root, rel), encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                err(rel, 0, "nicht lesbar (fail-closed)")
                continue
            for line, uri in directives(rel, text):
                target = resolve(rel, line, uri, ("core", CORE_LIB))  # andere Pakete enthalten keine Fakes
                if target is not None and is_fake(target):
                    err(rel, line, f"Fakes ({uri}) außerhalb von Debug und Tests; nur app/lib/main_debug.dart, "
                                   f"app/lib/debug/ und Testordner (Regeln: docs/architecture/code-map.md)")
    return n

def check_channels(root):
    """Plattformkanäle nur unter CHANNEL_ALLOWED; geprüft werden app/lib/ und app/packages/<paket>/lib/ (Regel in
    docs/architecture/code-map.md)."""
    dirs = [APP_LIB]
    base = os.path.join(root, APP_PACKAGES)
    if os.path.isdir(base) and not os.path.islink(base.rstrip("/")):
        for name in sorted(os.listdir(base)):
            if os.path.isdir(os.path.join(base, name, "lib")):
                dirs.append(f"{APP_PACKAGES}{name}/lib/")
    n = 0
    for d in dirs:
        for rel in collect(root, d):
            if any(rel == a or (a.endswith("/") and rel.startswith(a)) for a in CHANNEL_ALLOWED):
                continue
            n += 1
            try:
                text = open(os.path.join(root, rel), encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                err(rel, 0, "nicht lesbar (fail-closed)")
                continue
            code, _ = lex(text, rel)
            for m in CHANNEL_WORD.finditer(code):
                err(rel, code.count("\n", 0, m.start()) + 1,
                    f"Plattformkanal ({m.group(1)}) außerhalb von app/packages/adapters/lib/ und "
                    f"app/lib/app_dependencies.dart; Kanal als Adapter nach app/packages/adapters/lib/src/<bereich>/ "
                    f"(Regeln: docs/architecture/code-map.md, Vertrag: docs/contracts/channels.md)")
    return n

LOCAL_TIME_ALLOWED = (CORE_LIB + "ports/clock.dart",)
# Ausnahmen mit Begründung: Datei -> Grund. Nur entfernen, nie ohne Begründung ergänzen.
LOCAL_TIME_EXCEPTIONS = {
    CORE_SRC + "calendar/calendar_day.dart":
        "calendarDay/daysBetween: Kalendertag auch von Datumswerten (lokale Mitternacht aus DateTime.parse) mit "
        "Aufrufern in core, adapters und App (gespeicherte Tage von Zielen und Prognosen); bleibt bewusst in der "
        "Zone des Prozesses, die Umstellung auf die Uhr braucht eine Festlegung der Datumsdarstellung und folgt "
        "gesondert",
}
LOCAL_TIME_WORD = re.compile(r"(?<![\w$])(toLocal|timeZoneOffset)(?![\w$])|"
                             r"(?<![\w$])DateTime\s*\.\s*(now|timestamp)(?![\w$])")

def check_local_time(root):
    """Ortszeit in core/lib nur über den Port Clock (Regel in docs/architecture/code-map.md)."""
    n, hits = 0, set()
    for rel in collect(root, CORE_LIB):
        if rel in LOCAL_TIME_ALLOWED:
            continue
        n += 1
        try:
            text = open(os.path.join(root, rel), encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            err(rel, 0, "nicht lesbar (fail-closed)")
            continue
        code, _ = lex(text, rel)
        for m in LOCAL_TIME_WORD.finditer(code):
            if rel in LOCAL_TIME_EXCEPTIONS:
                hits.add(rel)
                continue
            word = m.group(1) or "DateTime." + m.group(2)
            err(rel, code.count("\n", 0, m.start()) + 1,
                f"Ortszeit ({word}) in core/lib außerhalb von ports/clock.dart; Zeit und Zone über Clock "
                f"(now, utcOffsetAt) und src/calendar/local_time.dart (Regeln: docs/architecture/code-map.md)")
    for rel in LOCAL_TIME_EXCEPTIONS:
        if rel not in hits:
            err(rel, 0, "Ausnahme in LOCAL_TIME_EXCEPTIONS ohne Treffer oder Datei fehlt; Eintrag entfernen")
    return n

def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    core, nc = build_graph(root, CORE_SRC, ("core", "app/packages/core/lib/"), barrel="package:core/core.dart")
    app, na = build_graph(root, APP_FEATURES, (APP_PACKAGE, "app/lib/"))
    check("core", core, sccs(core), CORE_CYCLE_MODULES, "CORE_CYCLE_MODULES")
    check_leaves("core", core, CORE_LEAF_MODULES, "CORE_LEAF_MODULES")
    check_tops("core", core, CORE_TOP_MODULES, "CORE_TOP_MODULES")
    check("app", app, sccs(app), APP_CYCLE_FEATURES, "APP_CYCLE_FEATURES")
    nu = check_ui(root)
    nf = check_fakes(root)
    nk = check_channels(root)
    nt = check_local_time(root)
    if errors:
        print("Architekturprüfung rot:")
        print("\n".join(list(dict.fromkeys(errors))[:60]))
        sys.exit(1)
    print(f"{nc + na + nu + nf + nk + nt} Dateien geprüft, keine neuen Zyklen, lib/ui ohne Feature-Importe, Fakes nur in "
          f"Debug und Tests, Plattformkanäle nur in adapters und app_dependencies, Ortszeit in core nur über Clock")

if __name__ == "__main__":
    main()
