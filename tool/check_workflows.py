#!/usr/bin/env python3
"""Prüft die Anschlüsse der Werkzeug-Schritte in den Workflows (.github/workflows/), statisch und fail-closed.

Aufruf: python3 tool/check_workflows.py [<wurzel>]   (Standard: Wurzel des Repos)

Nur Standardbibliothek, kein YAML-Parser (YAML 1.1 liest den Schlüssel `on` als `true`): Die Workflows werden
zeilenweise gelesen; der Block `steps:` eines benannten Jobs wird an den Einrückungen von `jobs:`, `<job>:` und
`steps:` in Schritte zerlegt (Beginn `- ` auf der Einrückung der Schrittliste; je Schritt `name`, `uses`, `if`,
`continue-on-error`, `env`, `run` samt mehrzeiligem `run: |`, und Zeilennummer). Kommentarzeilen zählen nie als
Aufruf.

Regeln (Meldung `<datei>:<zeile>: <regel> …`, ohne Zeile, wenn etwas fehlt):
  R1 release.yml, Job release: genau ein Schritt ruft tool/check_e2e_green.sh auf, mit dem Argument
     "$(git rev-parse 'HEAD^{commit}')" und GH_TOKEN: ${{ github.token }} im env des Schritts.
  R2 Dieser Schritt hat kein if: und kein continue-on-error; der Job release hat kein continue-on-error.
  R3 Dieser Schritt liegt nach „Tag prüfen“ und vor jedem Schritt mit tool/gate.sh, tool/build_signed.sh (ohne
     --print-version), gh release oder secrets.
  R4 release.yml hat unter on: nur den Auslöser push.
  R5 e2e.yml, Job e2e: genau ein Schritt mit bash tool/ci_sysimage.sh ${{ matrix.api }} und genau einer mit
     bash tool/ci_ndk.sh, ohne if: und continue-on-error, beide vor dem ersten Emulator-Schritt.
  R6 release.yml (Job release) und nightly.yml (Job nightly): genau ein Schritt mit bash tool/ci_ndk.sh, ohne if:
     und continue-on-error, vor dem Schritt mit sh tool/gate.sh.
Fehlt eine Datei, ein Job oder ein Bezugsschritt, ist das rot. Exit 0 mit „Workflow-Anschlüsse ok“, sonst alle
Meldungen und Exit 1.
"""
import os
import re
import sys

WF = ".github/workflows"
E2E_CALL = "tool/check_e2e_green.sh"
E2E_ARG = "tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\""
GH_TOKEN = "${{ github.token }}"
SYSIMAGE = "bash tool/ci_sysimage.sh ${{ matrix.api }}"
NDK = "bash tool/ci_ndk.sh"
GATE = "sh tool/gate.sh"
EMULATOR = "ReactiveCircus/android-emulator-runner@"
TAG_STEP = "Tag prüfen"


class Fehler(Exception):
    pass


def indent(line):
    return len(line) - len(line.lstrip(" "))


def is_skip(line):
    s = line.strip()
    return not s or s.startswith("#")


def unquote(v):
    v = v.strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
        return v[1:-1]
    return v


def shell_code(line):
    """Befehlszeile ohne Shell-Kommentar (# am Anfang oder nach Leerraum)."""
    return re.split(r"(?:^|\s)#", line, maxsplit=1)[0]


def split_key(text):
    """'key: value' -> (key, value) bzw. None, wenn die Zeile kein Schlüssel ist."""
    m = re.match(r"""^("[^"]*"|'[^']*'|[A-Za-z0-9_.-]+)\s*:(?:\s+(.*)|\s*)$""", text)
    if not m:
        return None
    return unquote(m.group(1)), (m.group(2) or "").strip()


def strip_comment(value):
    """Entfernt einen YAML-Kommentar ` # …` am Ende eines einfachen Werts."""
    return re.split(r"\s+#", value, maxsplit=1)[0].strip()


def block(lines, start, parent_indent):
    """Index-Ende des Blocks nach Zeile start: alle folgenden Zeilen, die tiefer als parent_indent stehen."""
    i = start + 1
    while i < len(lines) and (is_skip(lines[i]) or indent(lines[i]) > parent_indent):
        i += 1
    return i


def find_key(lines, lo, hi, col, key):
    """Erste Zeile in [lo, hi) mit genau dieser Einrückung und diesem Schlüssel."""
    for i in range(lo, hi):
        if is_skip(lines[i]) or indent(lines[i]) != col:
            continue
        kv = split_key(lines[i].strip())
        if kv and kv[0] == key:
            return i
    return None


def child_indent(lines, lo, hi):
    for i in range(lo, hi):
        if not is_skip(lines[i]):
            return indent(lines[i])
    return None


class Step:
    def __init__(self, line):
        self.line = line          # 1-basiert
        self.keys = {}            # Schlüssel -> (Zeile, einfacher Wert)
        self.run = []             # Zeilen des run-Werts (ohne Kommentarzeilen)
        self.env = {}             # Name -> Wert
        self.raw = []             # alle Zeilen des Schritts

    @property
    def name(self):
        return self.keys.get("name", (0, ""))[1]

    @property
    def uses(self):
        return self.keys.get("uses", (0, ""))[1]

    def calls(self, text):
        return any(text in shell_code(l) for l in self.run)

    def has(self, key):
        return key in self.keys


def parse_step(lines, lo, hi, item_col):
    st = Step(lo + 1)
    first = lines[lo]
    rest = first[item_col + 1:]
    key_col = item_col + 1 + (len(rest) - len(rest.lstrip(" ")))
    # erste Zeile: Inhalt nach "- " als Schlüsselzeile auf key_col behandeln
    items = [(lo, first[key_col:])] + [(i, lines[i]) for i in range(lo + 1, hi)]
    st.raw = [lines[i] for i in range(lo, hi)]
    j = 0
    while j < len(items):
        i, text = items[j]
        if is_skip(text):
            j += 1
            continue
        col = key_col if i == lo else indent(text)
        if col != key_col:
            j += 1
            continue
        kv = split_key(text.strip())
        if not kv:
            j += 1
            continue
        key, value = kv
        # Fortsetzungszeilen dieses Schlüssels
        k = j + 1
        while k < len(items) and (is_skip(items[k][1]) or indent(items[k][1]) > key_col):
            k += 1
        cont = [t for _, t in items[j + 1:k]]
        st.keys[key] = (i + 1, strip_comment(value) if not value.startswith(("|", ">")) else value)
        if key == "run":
            if value.startswith(("|", ">")):
                st.run = [t.strip() for t in cont if not is_skip(t)]
            elif value:
                v = unquote(strip_comment(value)) if value[0] in "'\"" else value
                st.run = [v] if not v.startswith("#") else []
        elif key == "env":
            for t in cont:
                if is_skip(t):
                    continue
                ekv = split_key(t.strip())
                if ekv:
                    st.env[ekv[0]] = unquote(strip_comment(ekv[1]))
        j = k
    return st


class Job:
    def __init__(self, name, line, keys, steps):
        self.name, self.line, self.keys, self.steps = name, line, keys, steps


def read(root, rel):
    path = os.path.join(root, rel)
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().splitlines()
    except (OSError, UnicodeDecodeError):
        raise Fehler(f"{rel}: Datei fehlt oder ist nicht lesbar")


def parse_job(lines, rel, job):
    jobs = find_key(lines, 0, len(lines), 0, "jobs")
    if jobs is None:
        raise Fehler(f"{rel}: kein Abschnitt jobs:")
    end = block(lines, jobs, 0)
    jcol = child_indent(lines, jobs + 1, end)
    j = find_key(lines, jobs + 1, end, jcol, job) if jcol is not None else None
    if j is None:
        raise Fehler(f"{rel}: Job {job} fehlt")
    jend = block(lines, j, jcol)
    kcol = child_indent(lines, j + 1, jend)
    keys = {}
    if kcol is not None:
        for i in range(j + 1, jend):
            if not is_skip(lines[i]) and indent(lines[i]) == kcol:
                kv = split_key(lines[i].strip())
                if kv:
                    keys[kv[0]] = (i + 1, kv[1])
    s = find_key(lines, j + 1, jend, kcol, "steps") if kcol is not None else None
    if s is None:
        raise Fehler(f"{rel}: Job {job} ohne steps:")
    send = block(lines, s, kcol)
    starts = [i for i in range(s + 1, send) if not is_skip(lines[i])]
    if not starts:
        raise Fehler(f"{rel}: Job {job} ohne Schritte")
    item_col = indent(lines[starts[0]])
    steps = []
    begin = None
    for i in range(s + 1, send):
        if is_skip(lines[i]):
            continue
        c = indent(lines[i])
        if c < item_col or (c == item_col and not lines[i].lstrip(" ").startswith("-")):
            send = i
            break
        if c == item_col and re.match(r"-(\s|$)", lines[i].lstrip(" ")):
            if begin is not None:
                steps.append(parse_step(lines, begin, i, item_col))
            begin = i
    if begin is not None:
        steps.append(parse_step(lines, begin, send, item_col))
    return Job(job, j + 1, keys, steps)


def load(root, rel, job, out):
    try:
        return parse_job(read(root, rel), rel, job)
    except Fehler as e:
        out.append(str(e))
        return None


def one(job, rel, rule, pred, what, out):
    """Genau ein Schritt erfüllt pred; sonst Meldung. Rückgabe (Index, Schritt) oder None."""
    hits = [(i, st) for i, st in enumerate(job.steps) if pred(st)]
    if not hits:
        out.append(f"{rel}: {rule} Job {job.name}: kein Schritt {what}")
        return None
    if len(hits) > 1:
        for _, st in hits[1:]:
            out.append(f"{rel}:{st.line}: {rule} Job {job.name}: mehr als ein Schritt {what} (genau einer erlaubt)")
        return None
    return hits[0]


def unconditional(rel, rule, st, what, out):
    for key in ("if", "continue-on-error"):
        if st.has(key):
            out.append(f"{rel}:{st.keys[key][0]}: {rule} Schritt {what} hat {key}: (nicht erlaubt)")


def first_index(job, pred):
    return next((i for i, st in enumerate(job.steps) if pred(st)), None)


def before(rel, rule, job, hit, pred, ref, what, out):
    """Schritt hit liegt vor dem ersten Schritt mit pred; fehlt der Bezugsschritt, ist das rot."""
    k = first_index(job, pred)
    if k is None:
        out.append(f"{rel}: {rule} Job {job.name}: kein Schritt {ref} (Bezug für {what})")
    elif hit[0] > k:
        out.append(f"{rel}:{hit[1].line}: {rule} Schritt {what} liegt nach dem Schritt {ref} "
                   f"(Zeile {job.steps[k].line})")


def release_sensitive(st):
    if st.calls(GATE) or any("gh release" in l for l in st.run):
        return True
    if any("tool/build_signed.sh" in l and "--print-version" not in l for l in st.run):
        return True
    return any("secrets." in l for l in st.raw if not is_skip(l))


def check_on(root, rel, out):
    try:
        lines = read(root, rel)
    except Fehler as e:
        out.append(str(e))
        return
    on = None
    for i, l in enumerate(lines):
        if not is_skip(l) and indent(l) == 0:
            kv = split_key(l.strip())
            if kv and kv[0] in ("on", "true"):
                on = (i, kv[1])
                break
    if on is None:
        out.append(f"{rel}: R4 kein Abschnitt on:")
        return
    i, value = on
    value = strip_comment(value)
    if value:
        triggers = [unquote(t) for t in value.strip("[]").split(",") if t.strip()]
        if triggers != ["push"]:
            out.append(f"{rel}:{i + 1}: R4 Auslöser außer push unter on: ({value})")
        return
    end = block(lines, i, 0)
    col = child_indent(lines, i + 1, end)
    found = []
    for k in range(i + 1, end):
        l = lines[k]
        if is_skip(l):
            continue
        kv = split_key(l.strip())
        if indent(l) == col:
            if not kv:
                out.append(f"{rel}:{k + 1}: R4 unerwartete Zeile unter on:")
                continue
            found.append(kv[0])
            if kv[0] != "push":
                out.append(f"{rel}:{k + 1}: R4 Auslöser {kv[0]} unter on: (nur push erlaubt)")
        elif kv and kv[0] == "inputs":
            out.append(f"{rel}:{k + 1}: R4 inputs unter on: (nicht erlaubt)")
    if "push" not in found:
        out.append(f"{rel}: R4 kein Auslöser push unter on:")


def check(root):
    out = []
    rel = f"{WF}/release.yml"
    rel_job = load(root, rel, "release", out)
    if rel_job:
        hit = one(rel_job, rel, "R1", lambda st: st.calls(E2E_CALL), f"mit {E2E_CALL}", out)
        if hit:
            st = hit[1]
            what = f"„{st.name or E2E_CALL}“"
            if not st.calls(E2E_ARG):
                out.append(f"{rel}:{st.line}: R1 Schritt {what} ruft {E2E_CALL} nicht mit dem Argument "
                           f"\"$(git rev-parse 'HEAD^{{commit}}')\" auf")
            if st.env.get("GH_TOKEN") != GH_TOKEN:
                out.append(f"{rel}:{st.line}: R1 Schritt {what} ohne GH_TOKEN: {GH_TOKEN} im env")
            unconditional(rel, "R2", st, what, out)
            tag = first_index(rel_job, lambda s: s.name == TAG_STEP)
            if tag is None:
                out.append(f"{rel}: R3 Job release: kein Schritt „{TAG_STEP}“")
            elif hit[0] < tag:
                out.append(f"{rel}:{st.line}: R3 Schritt {what} liegt vor dem Schritt „{TAG_STEP}“ "
                           f"(Zeile {rel_job.steps[tag].line})")
            for k, other in enumerate(rel_job.steps):
                if k < hit[0] and release_sensitive(other):
                    out.append(f"{rel}:{st.line}: R3 Schritt {what} liegt nach dem Schritt "
                               f"„{other.name or other.uses}“ (Zeile {other.line}; Gate, Build, Release oder Secrets)")
        if "continue-on-error" in rel_job.keys:
            out.append(f"{rel}:{rel_job.keys['continue-on-error'][0]}: R2 Job release hat continue-on-error: "
                       "(nicht erlaubt)")
        ndk_before_gate(rel, rel_job, out)
    check_on(root, rel, out)

    rel = f"{WF}/e2e.yml"
    job = load(root, rel, "e2e", out)
    if job:
        emu = lambda st: st.uses.startswith(EMULATOR)
        for cmd in (SYSIMAGE, NDK):
            hit = one(job, rel, "R5", lambda st, c=cmd: st.calls(c), f"mit {cmd}", out)
            if hit:
                what = f"„{hit[1].name or cmd}“"
                unconditional(rel, "R5", hit[1], what, out)
                before(rel, "R5", job, hit, emu, f"mit uses: {EMULATOR}", what, out)

    rel = f"{WF}/nightly.yml"
    job = load(root, rel, "nightly", out)
    if job:
        ndk_before_gate(rel, job, out)
    return out


def ndk_before_gate(rel, job, out):
    hit = one(job, rel, "R6", lambda st: st.calls(NDK), f"mit {NDK}", out)
    if hit:
        what = f"„{hit[1].name or NDK}“"
        unconditional(rel, "R6", hit[1], what, out)
        before(rel, "R6", job, hit, lambda st: st.calls(GATE), f"mit {GATE}", what, out)


def main(argv):
    if len(argv) > 2:
        print("Aufruf: python3 tool/check_workflows.py [<wurzel>]", file=sys.stderr)
        return 2
    root = argv[1] if len(argv) == 2 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = check(root)
    if out:
        for m in out:
            print(m)
        print(f"Workflow-Anschlüsse rot: {len(out)} Meldungen")
        return 1
    print("Workflow-Anschlüsse ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
