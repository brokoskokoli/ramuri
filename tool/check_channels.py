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
Zuordnung zum Kanal je Kanal-Objekt, nicht je Datei (eine Datei darf mehrere Kanäle bedienen):
- Dart: über den Empfänger von invoke…Method, einen Bezeichner. Aufgelöst werden ein Feld oder eine Variable aus
  [const] MethodChannel(<Name>) bzw. <p> ?? [const] MethodChannel(<Name>) oder <p> ?? <Kanal-Objekt> (p ist ein
  Parameter MethodChannel?), ein Kanal-Objekt einer anderen Datei unter app/packages/adapters/lib/ mit
  Kanal-Konstruktor (öffentlicher Name wie permissionChannel, Zuweisung außerhalb aller Klassen; andere Dateien
  zählen nicht, ein Name ohne Fundstelle ist nicht auflösbar), ein Parameter MethodChannel mit Vorgabewert (der Vorgabewert) und ein Parameter MethodChannel ohne Vorgabe in einem
  Helfer derselben Datei (wie _ask(MethodChannel c, String name)): Kanal und Methode je Aufruf des Helfers aus seinen
  Argumenten. Zuweisungen gelten in der Klasse des Aufrufs, sonst außerhalb aller Klassen; alle müssen auf denselben
  Kanal führen.
- Kotlin: über das Objekt, an dem setMethodCallHandler hängt: Verkettung
  MethodChannel(…, <Name>).setMethodCallHandler oder eine Variable mit genau einem Konstruktor (val/var x = MethodChannel(…), keine weitere Zuweisung). call.method
  zählt nur im Rumpf eines Handlers.
Jede Methode muss in der Tabelle Methoden für ihren Kanal stehen; eine Methode der Tabelle muss auf jeder Seite an
einem Objekt dieses Kanals vorkommen.

Rot ist jeder Name, der in der Tabelle fehlt (auch ein Konstruktor-Name ohne PREFIX), nur in der Tabelle steht oder auf einer Seite fehlt; dazu falsche Art,
eine Datei, die einen Kanal nutzt, aber nicht in seiner Zeile steht, eine Datei der Zeile ohne Bezug zum Kanal und
eine Dart-Datei der Tabelle außerhalb der Kanalregel (check_architecture.CHANNEL_ALLOWED).
Fail-closed: fehlende Tabelle oder Spalten, doppelte Zeilen, fehlende oder unlesbare Dateien, symbolische Links,
Kanalnamen mit Ausdrücken, nicht auflösbare Namen, jeder andere Empfänger (Ausdruck, Parameter ohne Typ
MethodChannel, mehrdeutige oder andere Zuweisung), ein Kotlin-Handler ohne auflösbaren Konstruktor und jede andere
Form von Methodenaufruf, call.method, setMethodCallHandler oder Rückrufen von Kotlin nach Dart (invokeMethod in Kotlin, Handler in Dart)."""
import os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_architecture as ca  # Lexer für Kommentare und Zeichenketten (Dart; für Kotlin genügt er ebenso)

CONTRACT = "docs/contracts/channels.md"
DART_BASE = "app/"
DART_DIRS = ("app/lib/", "app/packages/adapters/lib/")
# Suchraum für ein öffentliches Kanal-Objekt einer anderen Datei: Adapter-Dateien mit Kanal-Konstruktor im Code.
CHANNEL_HOME = "app/packages/adapters/lib/"
CHANNEL_CTOR = re.compile(r"(?<![\w$])(?:Optional)?MethodChannel\s*\(")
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

def ctor_name(consts, rel, strs, line, kind, args, name_arg, side):
    """Kanalname aus den Argumenten eines Konstruktors (Literal oder eindeutig auflösbarer Bezeichner); sonst None."""
    if len(args) <= name_arg:
        err(rel, line, f"{kind} ohne Namensargument ({side}, fail-closed)")
        return None
    arg = args[name_arg]
    name = literal(arg, strs, rel, line, "Kanalname")
    if name is None:
        ident = IDENT.match(arg)
        vals = resolve(consts, rel, ident.group(1)) if ident else set()
        if len(vals) != 1:
            err(rel, line, f"{kind}: Kanalname {arg.strip()!r} nicht eindeutig auflösbar ({side}, fail-closed)")
            return None
        name = next(iter(vals))
    return name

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
            name = ctor_name(consts, rel, strs, line, m.group(1), args, name_arg, side)
            if name is None:
                continue
            art = "Event" if m.group(1) == "EventChannel" else "Method"
            out.setdefault(name, {}).setdefault(art, (rel, line))
    return out

# --- Dart: Methoden -----------------------------------------------------------------------------------------
INVOKE = re.compile(r"(?<![\w$])invoke(?:Map|List)?Method(?![\w$])")
DECL = re.compile(r"(?<![\w$.])([A-Za-z_]\w*)\s*(?=[<(])")
PARAM = re.compile(r"(?:(?:final|required|covariant)\s+)*(?P<type>[A-Za-z_][\w$.]*(?:<[^=]*>)?\??)\s+"
                   r"(?P<name>[A-Za-z_$][\w$]*)\s*(?:=\s*(?P<default>.+))?", re.S)
CHANNEL_TYPES = ("MethodChannel", "MethodChannel?")
COMPOUND = r"\s*(?:\?\?|~/|<<|>>>?|[-+*/%&|^])="

def dart_params(args):
    """Parameter einer Deklaration: [{name, type, default, index}]; index = Stelle unter den positionalen
    Parametern, None bei benannten. Ein Parameter ohne Typ hat type None."""
    out, idx = [], 0
    for a in args:
        t = a.strip()
        group = None
        if t and t[0] in "[{":
            group = t[0]
            t = t[1:].rstrip()
            t = t[:-1] if t.endswith("]" if group == "[" else "}") else t
            parts = split_args(t)
        else:
            parts = [t]
        for p in parts:
            p = p.strip()
            if not p:
                continue
            m = PARAM.fullmatch(p)
            if m:
                d = m.group("default")
                prm = {"name": m.group("name"), "type": m.group("type"), "default": d and d.strip()}
            elif re.fullmatch(r"[A-Za-z_$][\w$]*", p):
                prm = {"name": p, "type": None, "default": None}
            else:
                continue
            prm["index"] = None if group == "{" else idx
            if group != "{":
                idx += 1
            out.append(prm)
    return out

def dart_functions(code):
    """Deklarationen mit Rumpf: [{name, start, params, plist, body, end}] (plist: Bereich der Parameterliste)."""
    out = []
    for m in DECL.finditer(code):
        got = call_args(code, m.end())
        if got is None:
            continue
        args, end = got
        tail = re.match(r"\s*(?:async\s*)?(\{|=>)", code[end:])
        if not tail:
            continue
        body = end + tail.start(1)
        body_end = matching(code, body) if tail.group(1) == "{" else code.find(";", body)
        out.append({"name": m.group(1), "start": m.start(), "params": dart_params(args),
                    "plist": (m.end(), end), "body": body, "end": body_end})
    return out

def dart_classes(code):
    """Bereiche der Rümpfe von class, mixin, extension und enum: [(Anfang, Ende)]."""
    out = []
    for m in re.finditer(r"(?<![\w$])(?:class|mixin|extension|enum)\s[^{;]*\{", code):
        e = matching(code, m.end() - 1)
        if e > 0:
            out.append((m.end() - 1, e))
    return out

def enclosing_param(funcs, pos, name):
    """(Funktion, Parameter) der innersten Deklaration um pos mit einem Parameter dieses Namens, sonst None."""
    best = None
    for f in funcs:
        if f["body"] < pos < f["end"]:
            for p in f["params"]:
                if p["name"] == name and (best is None or f["start"] > best[0]["start"]):
                    best = (f, p)
    return best

def rhs(code, i):
    """Ausdruck ab code[i] bis zum Komma, Semikolon oder Block auf oberster Ebene."""
    depth, j = 0, i
    while j < len(code):
        c = code[j]
        if c in "([":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif depth == 0 and c in ",;{":
            break
        j += 1
    return code[i:j]

class Dart:
    """Ordnet Empfänger von Methodenaufrufen einem Kanal zu (nur Method-Kanäle)."""

    def __init__(self, srcs, consts):
        self.srcs, self.consts = srcs, consts
        self.funcs = {rel: dart_functions(code) for rel, (code, _) in srcs.items()}
        self.classes = {rel: dart_classes(code) for rel, (code, _) in srcs.items()}

    def nullable_param(self, rel, name):
        code = self.srcs[rel][0]
        return re.search(r"(?<![\w$])MethodChannel\s*\?\s*" + re.escape(name) + r"(?![\w$])", code) is not None

    def expr(self, rel, pos, text, depth, allow_param=False):
        """Kanal eines Ausdrucks: Name, ("param", Funktion, Parameter) oder None (mit Meldung)."""
        code, strs = self.srcs[rel]
        line = line_of(code, pos)
        e = text.strip()
        if depth > 8:
            err(rel, line, f"Kanal-Objekt {e!r}: Auflösung zu tief verschachtelt (fail-closed)")
            return None
        m = re.match(r"(?:const\s+)?(MethodChannel|OptionalMethodChannel)(?![\w$])", e)
        if m:
            got = call_args(e, m.end())
            if got is not None and not e[got[1]:].strip():
                return ctor_name(self.consts, rel, strs, line, m.group(1), got[0], 0, "Dart")
        m = re.fullmatch(r"([A-Za-z_$][\w$]*)\s*\?\?\s*(.+)", e, re.S)
        if m:
            if not self.nullable_param(rel, m.group(1)):
                err(rel, line, f"Kanal-Objekt {e!r}: links von ?? steht kein Parameter MethodChannel? (fail-closed)")
                return None
            return self.expr(rel, pos, m.group(2), depth + 1)
        if re.fullmatch(r"[A-Za-z_$][\w$]*", e):
            got = self.ident(rel, pos, e, depth + 1)
            if isinstance(got, tuple) and not allow_param:
                err(rel, line, f"Kanal-Objekt {e!r} ist ein Parameter ohne Vorgabewert (fail-closed)")
                return None
            return got
        err(rel, line, f"Kanal-Objekt {e!r} in unbekannter Form (fail-closed)")
        return None

    def assignments(self, rel, name, pos, use=None):
        """Zuweisungen an name in rel, die für pos gelten: [(Position des Werts)]; None bei Zuweisung in anderer
        Form. Innerhalb einer Klasse zuerst die der Klasse, sonst die außerhalb aller Klassen. use = (Datei, Zeile)
        des Aufrufs, wenn rel eine andere Datei ist: dann steht die Meldung beim Aufruf."""
        code = self.srcs[rel][0]
        m = re.search(r"(?<![\w$])" + re.escape(name) + COMPOUND, code)
        if m:
            if use:
                err(use[0], use[1], f"Empfänger {name}: Kanal-Objekt in {rel}:{line_of(code, m.start())} mit "
                                    f"Zuweisung in anderer Form (fail-closed)")
            else:
                err(rel, line_of(code, m.start()), f"Kanal-Objekt {name}: Zuweisung in anderer Form (fail-closed)")
            return None
        plists = [f["plist"] for f in self.funcs[rel]]
        found = [m for m in re.finditer(r"(?<![\w$])" + re.escape(name) + r"\s*=(?![=>])", code)
                 if not any(a <= m.start() < b for a, b in plists)]
        classes = self.classes[rel]
        own = [c for c in classes if c[0] < pos < c[1]] if pos is not None else []
        if own:
            inner = max(own, key=lambda c: c[0])
            mine = [m for m in found if inner[0] < m.start() < inner[1]]
            if mine:
                return [m.end() for m in mine]
        return [m.end() for m in found if not any(a < m.start() < b for a, b in classes)]

    def channel_home(self, rel):
        """Darf rel das Kanal-Objekt einer anderen Datei liefern? Nur eine Adapter-Datei mit Kanal-Konstruktor im
        Code (ohne Kommentare und Zeichenketten)."""
        return rel.startswith(CHANNEL_HOME) and bool(CHANNEL_CTOR.search(self.srcs[rel][0]))

    def ident(self, rel, pos, name, depth):
        code = self.srcs[rel][0]
        line = line_of(code, pos)
        got = enclosing_param(self.funcs[rel], pos, name) if pos is not None else None
        if got:
            f, p = got
            if p["type"] not in CHANNEL_TYPES:
                err(rel, line, f"Empfänger {name}: Parameter ohne Typ MethodChannel (fail-closed)")
                return None
            if p["default"]:
                return self.expr(rel, f["plist"][0], p["default"], depth + 1)
            return ("param", f, p)
        own = self.assignments(rel, name, pos)
        if own is None:
            return None
        places = [(rel, v) for v in own]
        if not places and not name.startswith("_"):  # öffentlich: aus einer anderen Datei (etwa permissionChannel)
            for other in sorted(self.srcs):
                if other != rel and self.channel_home(other):
                    got = self.assignments(other, name, None, (rel, line))
                    if got is None:
                        return None
                    places += [(other, v) for v in got]
        if not places:
            err(rel, line, f"Empfänger {name} nicht auflösbar (fail-closed)")
            return None
        vals = set()
        for r, v in places:
            val = self.expr(r, v, rhs(self.srcs[r][0], v), depth + 1)
            if val is None:
                return None
            vals.add(val)
        if len(vals) != 1:
            err(rel, line, f"Empfänger {name} mehrdeutig: {', '.join(sorted(vals))} (fail-closed)")
            return None
        return next(iter(vals))

def receiver(code, pos):
    """Bezeichner vor .invokeMethod, sonst None (Ausdruck, ?., Kette)."""
    m = re.search(r"(?<![\w$])([A-Za-z_$][\w$]*)\s*\.\s*$", code[:pos])
    if not m or m.group(1) in ("this", "super"):
        return None
    if re.search(r"[.?!)\]}]\s*$", code[:m.start()]):
        return None
    return m.group(1)

def helper_calls(rel, code, f):
    """Aufrufe des Helfers f in derselben Datei: [(Position, Argumente)]; Tear-off ist rot."""
    out = []
    for m in re.finditer(r"(?<![\w$])" + re.escape(f["name"]) + r"(?![\w$])", code):
        if m.start() == f["start"]:
            continue
        got = call_args(code, m.end())
        if got is None:
            err(rel, line_of(code, m.start()), f"Helfer {f['name']} ohne Aufruf mit Argumenten (Tear-off, "
                                               f"fail-closed)")
            continue
        out.append((m.start(), got[0]))
    return out

def dart_methods(srcs, consts):
    """{Kanal: {Datei: {Methode: Zeile}}}: jeder Aufruf über seinen Empfänger dem Kanal zugeordnet."""
    out, dart = {}, Dart(srcs, consts)

    def add(ch, rel, name, line):
        out.setdefault(ch, {}).setdefault(rel, {}).setdefault(name, line)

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
            mparam = None
            if name is None:
                ident = re.fullmatch(r"\s*([A-Za-z_]\w*)\s*", arg)
                hit = enclosing_param(dart.funcs[rel], m.start(), ident.group(1)) if ident else None
                if hit is None or hit[1]["index"] is None or not re.fullmatch(r"String", hit[1]["type"] or ""):
                    err(rel, line, f"Methodenname {arg.strip()!r} weder Literal noch Parameter eines Helfers "
                                   f"(fail-closed)")
                    continue
                mparam = hit
            recv = receiver(code, m.start())
            if recv is None:
                err(rel, line, "Empfänger des Methodenaufrufs in unbekannter Form; erwartet Bezeichner.invokeMethod "
                               "(fail-closed)")
                continue
            ch = dart.ident(rel, m.start(), recv, 0)
            if ch is None:
                continue
            cparam = ch if isinstance(ch, tuple) else None
            if cparam is None and mparam is None:
                add(ch, rel, name, line)
                continue
            helpers = {id(f): f for f in (cparam and cparam[1], mparam and mparam[0]) if f}
            if len(helpers) != 1:
                err(rel, line, "Kanal und Methodenname aus Parametern verschiedener Funktionen (fail-closed)")
                continue
            f = next(iter(helpers.values()))
            if cparam and cparam[2]["index"] is None:
                err(rel, line, f"Empfänger {recv}: benannter Parameter ohne Vorgabewert (fail-closed)")
                continue
            for pos, args in helper_calls(rel, code, f):
                cl = line_of(code, pos)
                n = name
                if mparam:
                    idx = mparam[1]["index"]
                    n = literal(args[idx], strs, rel, cl, "Methodenname") if idx < len(args) else None
                    if n is None:
                        err(rel, cl, f"Helfer {f['name']}: Methodenname (Argument {idx + 1}) ist kein Literal "
                                     f"(fail-closed)")
                        continue
                c = ch
                if cparam:
                    idx = cparam[2]["index"]
                    if idx >= len(args):
                        err(rel, cl, f"Helfer {f['name']}: Kanal (Argument {idx + 1}) fehlt (fail-closed)")
                        continue
                    c = dart.expr(rel, pos, args[idx], 0)
                    if c is None:
                        continue
                add(c, rel, n, cl)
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

def opening(code, j):
    """Index der öffnenden Klammer zu code[j] ( ) ] } ), rückwärts gesucht; -1, wenn keine passt."""
    pairs = {")": "(", "]": "[", "}": "{"}
    stack, i = [], j
    while i >= 0:
        c = code[i]
        if c in pairs:
            stack.append(pairs[c])
        elif c in "([{":
            if not stack or stack[-1] != c:
                return -1
            stack.pop()
            if not stack:
                return i
        i -= 1
    return -1

def kotlin_channel(rel, code, strs, consts, pos):
    """Kanal, an dessen MethodChannel der Handler bei pos hängt: Verkettung MethodChannel(…).setMethodCallHandler
    oder eine Variable mit genau einem Konstruktor; sonst None (mit Meldung)."""
    line = line_of(code, pos)
    head = re.sub(r"\.\s*$", "", code[:pos])
    if head == code[:pos]:
        err(rel, line, "setMethodCallHandler ohne Kanal-Objekt (Kotlin, fail-closed)")
        return None
    head = head.rstrip()
    if head.endswith(")"):
        o = opening(code, len(head) - 1)
        k = re.search(r"(?<![\w$.])(MethodChannel|OptionalMethodChannel)\s*$", code[:o]) if o >= 0 else None
        if not k:
            err(rel, line, "setMethodCallHandler hängt an keinem MethodChannel-Konstruktor (Kotlin, fail-closed)")
            return None
        return ctor_name(consts, rel, strs, line, k.group(1), split_args(code[o + 1:len(head) - 1]), 1, "Kotlin")
    v = re.search(r"(?<![\w$.])([A-Za-z_]\w*)$", head)
    if not v:
        err(rel, line, "setMethodCallHandler an einem Kanal-Objekt in unbekannter Form (Kotlin, fail-closed)")
        return None
    var = re.escape(v.group(1))
    decls = list(re.finditer(r"(?<![\w$])(?:val|var)\s+" + var + r"\s*(?::\s*[\w.]+\??\s*)?=\s*"
                             r"(MethodChannel|OptionalMethodChannel)\s*(?=\()", code))
    others = [m for m in re.finditer(r"(?<![\w$])" + var + r"\s*=(?!=)", code)
              if not any(d.start() <= m.start() < d.end() for d in decls)]
    got = call_args(code, decls[0].end()) if len(decls) == 1 else None
    if got is None or others:
        err(rel, line, f"setMethodCallHandler an {v.group(1)}: keine Variable mit genau einem MethodChannel-"
                       f"Konstruktor (Kotlin, fail-closed)")
        return None
    return ctor_name(consts, rel, strs, line_of(code, decls[0].start()), decls[0].group(1), got[0], 1, "Kotlin")

def kotlin_methods(srcs):
    """{Kanal: {Datei: {Methode: Zeile}}}: Methoden je Handler dem Kanal zugeordnet, an dem er hängt."""
    out, consts = {}, constants(srcs)
    for rel, (code, strs) in srcs.items():
        for m in re.finditer(r"(?<![\w$])invokeMethod(?![\w$])", code):
            err(rel, line_of(code, m.start()), "invokeMethod in Kotlin: Rückrufe von Kotlin nach Dart sind im "
                                               "Kanalvertrag nicht vorgesehen (fail-closed)")
        handlers, calls = [], set()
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
            brace = m.end() + rest.index("{")
            end = matching(code, brace)
            if end < 0:
                err(rel, line_of(code, m.start()), "Rumpf von setMethodCallHandler nicht beendet (fail-closed)")
                end = len(code)
            handlers.append((brace, end, lam.group(1), kotlin_channel(rel, code, strs, consts, m.start())))
        for var in sorted(calls):
            for m in re.finditer(r"(?<![\w$])" + re.escape(var) + r"\s*\.\s*method(?![\w$])", code):
                line = line_of(code, m.start())
                own = [h for h in handlers if h[0] < m.start() < h[1] and h[2] == var]
                if not own:
                    err(rel, line, f"{var}.method außerhalb eines Handlers (fail-closed)")
                    continue
                ch = max(own, key=lambda h: h[0])[3]
                found = []
                before, after = code[:m.start()], code[m.end():]
                if re.search(r"(?<![\w$.])when\s*\(\s*$", before) and re.match(r"\s*\)\s*\{", after):
                    found = when_labels(rel, code, strs, m.end() + re.match(r"\s*\)\s*", after).end())
                elif re.match(r"\s*==\s*\x01(\d+)\x02", after):
                    eq = re.match(r"\s*==\s*\x01(\d+)\x02", after)
                    name = literal(after[eq.start(0):eq.end(0)].split("==", 1)[1], strs, rel, line, "Methodenname")
                    if name is not None:
                        found = [(name, line)]
                else:
                    fn = re.search(r"(?<![\w$.])([A-Za-z_]\w*)\s*\(\s*$", before)
                    decl = None
                    if fn and re.match(r"\s*[,)]", after):
                        decl = re.search(r"(?<![\w$])fun\s+" + re.escape(fn.group(1)) + r"\s*\(\s*([A-Za-z_]\w*)\s*:"
                                         r"\s*String\b", code)
                    if decl:
                        nxt = re.search(r"(?<![\w$])fun(?![\w$])", code[decl.end():])
                        body_end = decl.end() + nxt.start() if nxt else len(code)
                        found = kotlin_param(rel, code, strs, decl.group(1), decl.end(), body_end)
                    if not found:
                        err(rel, line, f"{var}.method in unbekannter Form (fail-closed)")
                        continue
                if ch is None:
                    continue  # Kanal nicht auflösbar, schon gemeldet
                for name, l in found:
                    out.setdefault(ch, {}).setdefault(rel, {}).setdefault(name, l)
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
            if f not in names[name] and not meths.get(name, {}).get(f):
                err(CONTRACT, c["line"], f"Kanal {name}: Datei {f} ({side}) nutzt den Kanal nicht")
    for name, per in sorted(meths.items()):
        for f, ms in sorted(per.items()):
            if name in channels and f not in channels[name][key] and f not in names.get(name, {}):
                f0, l0 = min(ms.items(), key=lambda x: x[1])
                err(f, l0, f"Kanal {name}: Datei steht nicht in der Spalte {side} der Tabelle {CONTRACT}")
            for m, l in sorted(ms.items()):
                if m not in methods.get(name, {}):
                    err(f, l, f"Methode {m} ({side}) auf Kanal {name} fehlt in der Tabelle Methoden für {name}")
    for name, ms in sorted(methods.items()):
        for m, l in sorted(ms.items()):
            if not any(m in per for per in meths.get(name, {}).values()):
                err(CONTRACT, l, f"Methode {m} von {name} nur in der Tabelle, fehlt in {side}")

def main():
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    channels, methods = read_contract(root)
    dart = {}
    for d in DART_DIRS:
        dart.update(collect(root, d, ".dart"))
    kotlin = collect(root, KOTLIN_DIR, ".kt")
    compare(channels, methods, "Dart", "dart", names_in(dart, "Dart"), constructors(dart, "Dart", 0),
            dart_methods(dart, constants(dart)))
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
