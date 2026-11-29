#!/usr/bin/env python3
"""Gate-Schritt "Kanalvertrag": Kanal- und Methodennamen zwischen Dart und Kotlin gegen die Tabelle in
docs/contracts/channels.md. Aufruf: check_channels.py [Repo-Wurzel].

Gelesen werden die Tabellen "Kanäle" (Kanal, Art, Dart, Kotlin) und "Methoden" (Kanal, Methode, Argumente, Antwort)
sowie "Ereignisse" (Kanal, Argumente beim Abonnieren, Ereignisse) für jeden Kanal der Art Event. Dart-Pfade stehen
relativ zu app/, Kotlin-Pfade relativ zu KOTLIN_BASE. Durchsucht werden alle Dart-Dateien unter DART_DIRS und alle
Kotlin-Dateien unter KOTLIN_DIR, ohne Kommentare; Zeichenketten werden wie im Quelltext gelesen.

Gefunden wird auf beiden Seiten:
- Kanalname: jede Zeichenkette, die mit "ramuri/" beginnt.
- Art: Konstruktor MethodChannel/OptionalMethodChannel (Method) bzw. EventChannel (Event) mit dem Namen als Literal
  oder als Bezeichner, der auf genau ein Literal auflöst (Dart: erstes Argument, Kotlin: zweites Argument).
- Methode (Dart): erstes Argument von invokeMethod, invokeMapMethod, invokeListMethod als Literal; ist es ein
  Parameter der umgebenden Funktion (Helfer wie _call(String method, …)), zählt dieses Argument an jedem Aufruf des
  Helfers in derselben Datei, und es muss dort ein Literal sein.
- Methode (Kotlin): im Rückruf setMethodCallHandler { call, result -> … } die Marken von when (call.method) { … }
  ("a" -> bzw. "a", "b" ->), Vergleiche call.method == "a" und die Marken von when (p) bzw. p == "a" in einer
  Funktion fun f(p: String, …), an die call.method als erstes Argument geht.
Zuordnung zum Kanal: über die Dateien der Tabellenzeile (eine Datei darf mehrere Kanäle bedienen).

Rot ist jeder Name, der in der Tabelle fehlt (auch ein Konstruktor-Name ohne PREFIX), nur in der Tabelle steht oder auf einer Seite fehlt; dazu falsche Art,
eine Datei, die einen Kanal nutzt, aber nicht in seiner Zeile steht, eine Datei der Zeile ohne Bezug zum Kanal und
eine Dart-Datei der Tabelle außerhalb der Kanalregel (check_architecture.CHANNEL_ALLOWED).
Fail-closed: fehlende Tabelle oder Spalten, doppelte Zeilen, fehlende oder unlesbare Dateien, symbolische Links,
Kanalnamen mit Ausdrücken, nicht auflösbare Namen und jede andere Form von Methodenaufruf, call.method,
setMethodCallHandler oder Rückrufen von Kotlin nach Dart (invokeMethod in Kotlin, Handler in Dart)."""
import os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_architecture as ca  # Lexer für Kommentare und Zeichenketten (Dart; für Kotlin genügt er ebenso)

CONTRACT = "docs/contracts/channels.md"
DART_BASE = "app/"
DART_DIRS = ("app/lib/", "app/packages/adapters/lib/")
KOTLIN_DIR = "app/android/app/src/main/kotlin/"
KOTLIN_BASE = "app/android/app/src/main/kotlin/io/github/brokoskokoli/ramuri/"
PREFIX = "ramuri/"
ARTS = ("Method", "Event")

errors = []

def err(rel, line, msg):
    errors.append(f"{rel}:{line}: {msg}" if line else f"{rel}: {msg}")

PH = re.compile(r"\x01(\d+)\x02")
LIT = re.compile(r"^\s*\x01(\d+)\x02\s*$")
IDENT = re.compile(r"^\s*(?:[A-Za-z_]\w*\s*\.\s*)*([A-Za-z_]\w*)\s*$")

def line_of(code, pos):
    return code.count("\n", 0, pos) + 1

def matching(code, i):
    """Index nach der zu code[i] passenden Klammer (( [ { <), oder -1."""
    pairs = {"(": ")", "[": "]", "{": "}", "<": ">"}
    stack = [pairs[code[i]]]
    j = i + 1
    while j < len(code):
        c = code[j]
        if code[i] == "<":
            if c == "<":
                stack.append(">")
            elif c == ">":
                stack.pop()
            elif c in "{};":
                return -1
        elif c in pairs and c != "<":
            stack.append(pairs[c])
        elif c in ")]}":
            if not stack or stack[-1] != c:
                return -1
            stack.pop()
        j += 1
        if not stack:
            return j
    return -1

def split_args(inner):
    """Argumente auf oberster Ebene (Kommata außerhalb von Klammern)."""
    out, depth, cur = [], 0, []
    for c in inner:
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        if c == "," and depth == 0:
            out.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    out.append("".join(cur))
    return [a for a in out] if "".join(out).strip() else []

def call_args(code, j):
    """Ab code[j] (nach dem Namen): optionaler Typparameter, dann ( … ). Rückgabe (Argumente, Ende) oder None."""
    k = j
    while k < len(code) and code[k] in " \t\n":
        k += 1
    if k < len(code) and code[k] == "<":
        e = matching(code, k)
        if e < 0:
            return None
        k = e
        while k < len(code) and code[k] in " \t\n":
            k += 1
    if k >= len(code) or code[k] != "(":
        return None
    e = matching(code, k)
    if e < 0:
        return None
    return split_args(code[k + 1:e - 1]), e

def literal(arg, strs, rel, line, what):
    m = LIT.match(arg)
    if not m:
        return None
    s = strs[int(m.group(1))]
    if "\x03" in s:
        err(rel, line, f"{what} mit Ausdruck in der Zeichenkette (fail-closed)")
        return None
    return s

# --- Dateien ------------------------------------------------------------------------------------------------
def collect(root, rel_dir, ext):
    base = os.path.join(root, rel_dir)
    if os.path.islink(base.rstrip("/")) or not os.path.isdir(base):
        err(rel_dir, 0, "Suchpfad fehlt (fail-closed)")
        return {}
    out = {}
    for d, dn, fs in os.walk(base):
        reld = os.path.relpath(d, root).replace(os.sep, "/")
        for x in list(dn):
            if os.path.islink(os.path.join(d, x)):
                err(f"{reld}/{x}", 0, "symbolischer Link auf ein Verzeichnis in einem Suchpfad (fail-closed)")
                dn.remove(x)
        dn.sort()
        for f in sorted(fs):
            if not f.endswith(ext):
                continue
            rel, p = f"{reld}/{f}", os.path.join(d, f)
            if os.path.islink(p):
                err(rel, 0, "symbolischer Link (fail-closed)")
                continue
            try:
                text = open(p, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                err(rel, 0, "nicht lesbar (fail-closed)")
                continue
            out[rel] = ca.lex(text, rel)
    if not out:
        err(rel_dir, 0, f"keine {ext}-Dateien gefunden (fail-closed)")
    return out

# --- Tabelle ------------------------------------------------------------------------------------------------
TICK = re.compile(r"^`([^`]+)`$")

def table(lines, header):
    """Zeilen der Tabelle mit genau diesem Kopf als [(Zeilennummer, [Zellen])]; None, wenn der Kopf fehlt."""
    want = [h.strip() for h in header]
    for i, l in enumerate(lines):
        cells = [c.strip() for c in l.strip().strip("|").split("|")]
        if l.strip().startswith("|") and cells == want:
            if i + 1 >= len(lines) or not re.match(r"^\|(\s*:?-+:?\s*\|)+\s*$", lines[i + 1].strip()):
                err(CONTRACT, i + 1, f"Tabelle {header[0]} …: Trennzeile fehlt (fail-closed)")
                return []
            rows, j = [], i + 2
            while j < len(lines) and lines[j].strip().startswith("|"):
                cells = [c.strip() for c in lines[j].strip().strip("|").split("|")]
                if len(cells) != len(want):
                    err(CONTRACT, j + 1, f"Zeile hat {len(cells)} statt {len(want)} Zellen (fail-closed)")
                else:
                    rows.append((j + 1, cells))
                j += 1
            return rows
    err(CONTRACT, 0, f"Tabelle mit Kopf | {' | '.join(header)} | fehlt (fail-closed)")
    return None

def tick(cell, line, what):
    m = TICK.match(cell)
    if not m:
        err(CONTRACT, line, f"{what} nicht als `…` angegeben: {cell!r} (fail-closed)")
        return None
    return m.group(1)

def files(cell, line, base):
    out = []
    for part in cell.split("<br>"):
        p = tick(part.strip(), line, "Datei")
        if p is None:
            return None
        norm = os.path.normpath(base + p).replace(os.sep, "/")
        if norm in out:
            err(CONTRACT, line, f"Datei doppelt: {p} (fail-closed)")
        out.append(norm)
    return out

def read_contract(root):
    """{Kanal: {art, dart, kotlin, line}}, {Kanal: {Methode: Zeile}}."""
    try:
        lines = open(os.path.join(root, CONTRACT), encoding="utf-8").read().split("\n")
    except (OSError, UnicodeDecodeError):
        err(CONTRACT, 0, "fehlt oder nicht lesbar (fail-closed)")
        return {}, {}
    channels, methods = {}, {}
    for line, cells in table(lines, ["Kanal", "Art", "Dart", "Kotlin"]) or []:
        name = tick(cells[0], line, "Kanal")
        dart = files(cells[2], line, DART_BASE)
        kotlin = files(cells[3], line, KOTLIN_BASE)
        if name is None or dart is None or kotlin is None:
            continue
        if not name.startswith(PREFIX):
            err(CONTRACT, line, f"Kanal {name} beginnt nicht mit {PREFIX}")
        if cells[1] not in ARTS:
            err(CONTRACT, line, f"Art {cells[1]!r} unbekannt, erlaubt: {', '.join(ARTS)}")
            continue
        if name in channels:
            err(CONTRACT, line, f"Kanal {name} doppelt in der Tabelle")
            continue
        for f in dart:
            if not any(f == a or (a.endswith("/") and f.startswith(a)) for a in ca.CHANNEL_ALLOWED):
                err(CONTRACT, line, f"Datei {f} von {name} liegt außerhalb von {' und '.join(ca.CHANNEL_ALLOWED)}")
        for f in dart + kotlin:
            p = os.path.join(root, f)
            if os.path.islink(p) or not os.path.isfile(p):
                err(CONTRACT, line, f"Datei {f} von {name} fehlt (fail-closed)")
        channels[name] = {"art": cells[1], "dart": dart, "kotlin": kotlin, "line": line}
    for line, cells in table(lines, ["Kanal", "Methode", "Argumente", "Antwort"]) or []:
        name, method = tick(cells[0], line, "Kanal"), tick(cells[1], line, "Methode")
        if name is None or method is None:
            continue
        if name not in channels:
            err(CONTRACT, line, f"Methode {method}: Kanal {name} steht nicht in der Tabelle Kanäle")
        elif channels[name]["art"] != "Method":
            err(CONTRACT, line, f"Methode {method}: Kanal {name} ist kein Method-Kanal")
        elif method in methods.setdefault(name, {}):
            err(CONTRACT, line, f"Methode {method} von {name} doppelt in der Tabelle")
        else:
            methods[name][method] = line
    events = set()
    for line, cells in table(lines, ["Kanal", "Argumente beim Abonnieren", "Ereignisse"]) or []:
        name = tick(cells[0], line, "Kanal")
        if name is None:
            continue
        if name not in channels or channels[name]["art"] != "Event":
            err(CONTRACT, line, f"Ereignisse: {name} ist kein Event-Kanal der Tabelle Kanäle")
        elif name in events:
            err(CONTRACT, line, f"Ereignisse von {name} doppelt in der Tabelle")
        events.add(name)
    for name, c in channels.items():
        if c["art"] == "Method" and not methods.get(name):
            err(CONTRACT, c["line"], f"Method-Kanal {name} ohne Zeile in der Tabelle Methoden")
        if c["art"] == "Event" and name not in events:
            err(CONTRACT, c["line"], f"Event-Kanal {name} ohne Zeile in der Tabelle Ereignisse")
    return channels, methods

# --- Gemeinsam: Kanalnamen und Konstruktoren ----------------------------------------------------------------
def names_in(srcs, side):
    """{Kanal: {Datei: erste Zeile}} aller Zeichenketten mit PREFIX."""
    out = {}
    for rel, (code, strs) in srcs.items():
        for m in PH.finditer(code):
            s = strs[int(m.group(1))]
            if not s.startswith(PREFIX):
                continue
            if "\x03" in s:
                err(rel, line_of(code, m.start()), f"Kanalname mit Ausdruck ({side}, fail-closed)")
                continue
            out.setdefault(s, {}).setdefault(rel, line_of(code, m.start()))
    return out

def constants(srcs):
    """{Datei: {Bezeichner: {Literal}}} für Zuweisungen NAME = "ramuri/…" (Dart const/final, Kotlin val/const val)."""
    out = {}
    for rel, (code, strs) in srcs.items():
        for m in re.finditer(r"(?<![\w$.])([A-Za-z_]\w*)\s*(?::\s*\w+\??\s*)?=\s*\x01(\d+)\x02", code):
            s = strs[int(m.group(2))]
            if s.startswith(PREFIX):
                out.setdefault(rel, {}).setdefault(m.group(1), set()).add(s)
    return out

def resolve(consts, rel, ident):
    """Wert eines Bezeichners: aus derselben Datei, sonst eindeutig aus allen Dateien; sonst leer."""
    own = consts.get(rel, {}).get(ident)
    if own is not None:
        return own
    vals = set()
    for per in consts.values():
        vals |= per.get(ident, set())
    return vals

CTOR = re.compile(r"(?<![\w$])(MethodChannel|OptionalMethodChannel|EventChannel|BasicMessageChannel)(?![\w$])")

def constructors(srcs, side, name_arg):
    """{Kanal: {Art}} aus Konstruktoraufrufen; name_arg: Index des Namensarguments."""
    consts, out = constants(srcs), {}
    for rel, (code, strs) in srcs.items():
        for m in CTOR.finditer(code):
            got = call_args(code, m.end())
            if got is None:
                continue  # Typangabe, Import, MethodChannel.Result …
            args, _ = got
            line = line_of(code, m.start())
            if m.group(1) == "BasicMessageChannel":
                err(rel, line, f"BasicMessageChannel ist im Kanalvertrag nicht vorgesehen ({side}, fail-closed)")
                continue
            if len(args) <= name_arg:
                err(rel, line, f"{m.group(1)} ohne Namensargument ({side}, fail-closed)")
                continue
            arg = args[name_arg]
            name = literal(arg, strs, rel, line, "Kanalname")
            if name is None:
                ident = IDENT.match(arg)
                vals = resolve(consts, rel, ident.group(1)) if ident else set()
                if len(vals) != 1:
                    err(rel, line, f"{m.group(1)}: Kanalname {arg.strip()!r} nicht eindeutig auflösbar ({side}, "
                                   f"fail-closed)")
                    continue
                name = next(iter(vals))
            art = "Event" if m.group(1) == "EventChannel" else "Method"
            out.setdefault(name, {}).setdefault(art, (rel, line))
    return out

# --- Dart: Methoden -----------------------------------------------------------------------------------------
INVOKE = re.compile(r"(?<![\w$])invoke(?:Map|List)?Method(?![\w$])")
DECL = re.compile(r"(?<![\w$.])([A-Za-z_]\w*)\s*(?=[<(])")

def dart_helper(rel, code, strs, pos, param):
    """Literale am Parameter `param` der Funktion um pos, an allen Aufrufen in der Datei: [(Name, Zeile)]."""
    best = None
    for m in DECL.finditer(code, 0, pos):
        got = call_args(code, m.end())
        if got is None:
            continue
        args, end = got
        tail = re.match(r"\s*(?:async\s*)?(\{|=>)", code[end:])
        if not tail:
            continue
        positional, idx = [], None
        for a in args:
            a2 = a.strip().lstrip("[").rstrip("]").strip()
            if a2.startswith("{"):
                break
            positional.append(a2)
        for k, a in enumerate(positional):
            if re.fullmatch(r"(?:final\s+)?String\s+" + re.escape(param), a):
                idx = k
        if idx is None:
            continue
        body = end + tail.start(1)
        body_end = matching(code, body) if tail.group(1) == "{" else code.find(";", body)
        if body < pos < body_end:
            best = (m.group(1), idx, m.start())
    if best is None:
        return None
    helper, idx, decl = best
    out = []
    for m in re.finditer(r"(?<![\w$])" + re.escape(helper) + r"(?![\w$])", code):
        if m.start() == decl:
            continue
        line = line_of(code, m.start())
        got = call_args(code, m.end())
        if got is None:
            err(rel, line, f"Helfer {helper} ohne Aufruf mit Argumenten (Tear-off, fail-closed)")
            continue
        args, _ = got
        name = literal(args[idx], strs, rel, line, "Methodenname") if idx < len(args) else None
        if name is None:
            err(rel, line, f"Helfer {helper}: Methodenname (Argument {idx + 1}) ist kein Literal (fail-closed)")
            continue
        out.append((name, line))
    return out

def dart_methods(srcs):
    """{Datei: {Methode: Zeile}}."""
    out = {}
    for rel, (code, strs) in srcs.items():
        for m in re.finditer(r"(?<![\w$])(setMethodCallHandler|setMessageHandler)(?![\w$])",
                             code):
            err(rel, line_of(code, m.start()), f"{m.group(1)} in Dart: Rückrufe von Kotlin nach Dart sind im "
                                               f"Kanalvertrag nicht vorgesehen (fail-closed)")
        for m in INVOKE.finditer(code):
            line = line_of(code, m.start())
            got = call_args(code, m.end())
            if got is None or not got[0]:
                err(rel, line, "Methodenaufruf in unbekannter Form (fail-closed)")
                continue
            arg = got[0][0]
            name = literal(arg, strs, rel, line, "Methodenname")
            if name is not None:
                out.setdefault(rel, {}).setdefault(name, line)
                continue
            ident = re.fullmatch(r"\s*([A-Za-z_]\w*)\s*", arg)
            found = dart_helper(rel, code, strs, m.start(), ident.group(1)) if ident else None
            if found is None:
                err(rel, line, f"Methodenname {arg.strip()!r} weder Literal noch Parameter eines Helfers "
                               f"(fail-closed)")
                continue
            for n, l in found:
                out.setdefault(rel, {}).setdefault(n, l)
    return out

# --- Kotlin: Methoden ---------------------------------------------------------------------------------------
def when_labels(rel, code, strs, brace):
    """Marken eines when-Blocks ab der öffnenden Klammer: [(Name, Zeile)]."""
    end = matching(code, brace)
    if end < 0:
        err(rel, line_of(code, brace), "when-Block nicht beendet (fail-closed)")
        return []
    out, depth, start, i = [], 0, brace + 1, brace + 1
    segments = []
    while i < end - 1:
        c = code[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif depth == 0 and c == "\n":
            segments.append((start, i))
            start = i + 1
        i += 1
    segments.append((start, end - 1))
    for s, e in segments:
        seg, d, arrow = code[s:e], 0, None
        for k, c in enumerate(seg):
            if c in "([{":
                d += 1
            elif c in ")]}":
                d -= 1
            elif d == 0 and seg.startswith("->", k):
                arrow = k
                break
        line = line_of(code, s)
        if arrow is None:
            if seg.strip().startswith("\x01"):
                err(rel, line, "when-Marke ohne -> in derselben Zeile (fail-closed)")
            continue
        cond = seg[:arrow].strip()
        if cond == "else":
            continue
        parts = [p.strip() for p in cond.split(",")]
        if not parts or not all(LIT.match(p) for p in parts):
            err(rel, line, f"when-Marke in unbekannter Form: {cond!r} (fail-closed)")
            continue
        for p in parts:
            name = literal(p, strs, rel, line, "Methodenname")
            if name is not None:
                out.append((name, line))
    return out

def kotlin_param(rel, code, strs, var, start, end):
    """Marken von when (var) { … } und Vergleichen var == "…" zwischen start und end: [(Name, Zeile)]."""
    out = []
    for m in re.compile(r"(?<![\w$.])when\s*\(\s*" + re.escape(var) + r"\s*\)\s*\{").finditer(code, start, end):
        out += when_labels(rel, code, strs, m.end() - 1)
    for m in re.compile(r"(?<![\w$.])" + re.escape(var) + r"\s*==\s*\x01(\d+)\x02").finditer(code, start, end):
        name = literal(m.group(0).split("==", 1)[1], strs, rel, line_of(code, m.start()), "Methodenname")
        if name is not None:
            out.append((name, line_of(code, m.start())))
    return out

def kotlin_methods(srcs):
    """{Datei: {Methode: Zeile}}."""
    out = {}
    for rel, (code, strs) in srcs.items():
        found = []
        for m in re.finditer(r"(?<![\w$])invokeMethod(?![\w$])", code):
            err(rel, line_of(code, m.start()), "invokeMethod in Kotlin: Rückrufe von Kotlin nach Dart sind im "
                                               "Kanalvertrag nicht vorgesehen (fail-closed)")
        calls = set()
        for m in re.finditer(r"(?<![\w$])setMethodCallHandler(?![\w$])", code):
            rest = code[m.end():]
            if re.match(r"\s*\(\s*null\s*\)", rest):
                continue
            lam = re.match(r"\s*\{\s*([A-Za-z_]\w*)\s*,\s*[A-Za-z_]\w*\s*->", rest)
            if not lam:
                err(rel, line_of(code, m.start()), "setMethodCallHandler in unbekannter Form; erwartet "
                                                   "{ call, result -> … } (fail-closed)")
                continue
            calls.add(lam.group(1))
        for var in sorted(calls):
            for m in re.finditer(r"(?<![\w$])" + re.escape(var) + r"\s*\.\s*method(?![\w$])", code):
                line = line_of(code, m.start())
                before, after = code[:m.start()], code[m.end():]
                if re.search(r"(?<![\w$.])when\s*\(\s*$", before) and re.match(r"\s*\)\s*\{", after):
                    found += when_labels(rel, code, strs, m.end() + re.match(r"\s*\)\s*", after).end())
                    continue
                eq = re.match(r"\s*==\s*\x01(\d+)\x02", after)
                if eq:
                    name = literal(after[eq.start(0):eq.end(0)].split("==", 1)[1], strs, rel, line, "Methodenname")
                    if name is not None:
                        found.append((name, line))
                    continue
                fn = re.search(r"(?<![\w$.])([A-Za-z_]\w*)\s*\(\s*$", before)
                if fn and re.match(r"\s*[,)]", after):
                    decl = re.search(r"(?<![\w$])fun\s+" + re.escape(fn.group(1)) + r"\s*\(\s*([A-Za-z_]\w*)\s*:\s*"
                                     r"String\b", code)
                    if decl:
                        nxt = re.search(r"(?<![\w$])fun(?![\w$])", code[decl.end():])
                        body_end = decl.end() + nxt.start() if nxt else len(code)
                        labels = kotlin_param(rel, code, strs, decl.group(1), decl.end(), body_end)
                        if labels:
                            found += labels
                            continue
                err(rel, line, f"{var}.method in unbekannter Form (fail-closed)")
        for name, line in found:
            out.setdefault(rel, {}).setdefault(name, line)
    return out

# --- Abgleich -----------------------------------------------------------------------------------------------
def compare(channels, methods, side, key, names, ctors, meths):
    for name, where in sorted(names.items()):
        if name not in channels:
            f, l = next(iter(sorted(where.items())))
            err(f, l, f"Kanal {name} ({side}) fehlt in der Tabelle {CONTRACT}")
            continue
        for f, l in sorted(where.items()):
            if f not in channels[name][key]:
                err(f, l, f"Kanal {name}: Datei steht nicht in der Spalte {side} der Tabelle {CONTRACT}")
    for name, arts in sorted(ctors.items()):
        if name not in channels and name not in names:  # Name ohne PREFIX: nur über den Konstruktor gefunden
            for art, (f, l) in sorted(arts.items()):
                err(f, l, f"Kanal {name} ({side}, {art}) fehlt in der Tabelle {CONTRACT}")
    for name, c in sorted(channels.items()):
        if name not in names:
            err(CONTRACT, c["line"], f"Kanal {name} nur in der Tabelle, fehlt in {side}")
            continue
        arts = ctors.get(name, {})
        if c["art"] not in arts:
            err(CONTRACT, c["line"], f"Kanal {name}: kein Konstruktor der Art {c['art']} in {side}")
        for art, (f, l) in sorted(arts.items()):
            if art != c["art"]:
                err(f, l, f"Kanal {name}: Art {art} in {side}, Tabelle sagt {c['art']}")
        for f in c[key]:
            own = set(methods.get(name, {}))
            if f not in names[name] and not (own & set(meths.get(f, {}))):
                err(CONTRACT, c["line"], f"Kanal {name}: Datei {f} ({side}) nutzt den Kanal nicht")
    for f, ms in sorted(meths.items()):
        mine = [n for n, c in channels.items() if c["art"] == "Method" and f in c[key]]
        for m, l in sorted(ms.items()):
            if not any(m in methods.get(n, {}) for n in mine):
                which = ", ".join(sorted(mine)) or "keinem Kanal (Datei steht in keiner Zeile)"
                err(f, l, f"Methode {m} ({side}) fehlt in der Tabelle Methoden für {which}")
    for name, ms in sorted(methods.items()):
        for m, l in sorted(ms.items()):
            if not any(m in meths.get(f, {}) for f in channels[name][key]):
                err(CONTRACT, l, f"Methode {m} von {name} nur in der Tabelle, fehlt in {side}")

def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    channels, methods = read_contract(root)
    dart = {}
    for d in DART_DIRS:
        dart.update(collect(root, d, ".dart"))
    kotlin = collect(root, KOTLIN_DIR, ".kt")
    compare(channels, methods, "Dart", "dart", names_in(dart, "Dart"), constructors(dart, "Dart", 0),
            dart_methods(dart))
    compare(channels, methods, "Kotlin", "kotlin", names_in(kotlin, "Kotlin"), constructors(kotlin, "Kotlin", 1),
            kotlin_methods(kotlin))
    errs = list(dict.fromkeys(ca.errors + errors))
    if errs:
        print("Kanalvertrag rot (Tabelle: docs/contracts/channels.md):")
        print("\n".join(errs[:80]))
        sys.exit(1)
    n = sum(len(v) for v in methods.values())
    print(f"Kanalvertrag: {len(channels)} Kanäle, {n} Methoden, {len(dart)} Dart- und {len(kotlin)} Kotlin-Dateien "
          f"geprüft, beide Seiten wie {CONTRACT}")

if __name__ == "__main__":
    main()
