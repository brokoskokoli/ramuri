#!/usr/bin/env python3
"""Selbsttest für tool/check_workflows.py.

Kopiert die echten Workflows (.github/workflows/) in ein temporäres Verzeichnis und verändert die Kopie je Fall per
Textersetzung; die echten Dateien bleiben unberührt. Jede Ersetzung muss ihren Ausgangstext genau einmal finden,
sonst ist der Fall selbst rot (damit kein Fall still ins Leere geht, wenn sich ein Workflow ändert). Erwartet wird je
Fall Exit 1 mit einer Meldung, die Datei und Regel nennt, bzw. Exit 0 für die Gegenfälle. Wird eine Regel im
Prüfskript entfernt oder aufgeweicht, wird der zugehörige Fall grün und dieser Test rot.
Aufruf: python3 tool/check_workflows_test.py"""
import os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check_workflows.py")
REPO = os.path.dirname(HERE)
WF = os.path.join(".github", "workflows")
REL = ".github/workflows/release.yml"
E2E = ".github/workflows/e2e.yml"
NIGHTLY = ".github/workflows/nightly.yml"

E2E_STEP = ("      - name: e2e grün auf dem Tag-Commit\n"
            "        env:\n"
            "          GH_TOKEN: ${{ github.token }}\n"
            "        run: bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n")
E2E_RUN = "        run: bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n"
TAG = "      - name: Tag prüfen\n"
GATE = "      - name: Gate\n        run: sh tool/gate.sh\n"
NDK = "      - name: Android-NDK installieren\n        run: bash tool/ci_ndk.sh\n"
SYSIMAGE = "      - name: Systemimage installieren\n        run: bash tool/ci_sysimage.sh ${{ matrix.api }}\n"
EMU_NEXT = "      # Reste des gescheiterten Versuchs"
HARMLESS = "      - name: Harmlos\n        run: echo nichts\n"


def sub(old, new):
    return ("sub", old, new)


def move(text, anchor, after=False):
    """Block text entfernen und vor (bzw. nach) anchor wieder einfügen."""
    return ("move", text, anchor, after)


def delete(path):
    return ("delete", path)


# (Name, {Datei: [Änderungen]} bzw. [delete(...)], erwartete Meldung oder None für grün)
CASES = [
    ("Ausgangslage grün", {}, None),
    # R1
    ("e2e-Schritt gelöscht", {REL: [sub(E2E_STEP, "")]}, f"{REL}: R1 Job release: kein Schritt mit tool/check_e2e_green.sh"),
    ("Argument durch \"$GITHUB_SHA\" ersetzt",
     {REL: [sub("\"$(git rev-parse 'HEAD^{commit}')\"\n", "\"$GITHUB_SHA\"\n")]},
     f"{REL}:37: R1 Schritt „e2e grün auf dem Tag-Commit“ ruft tool/check_e2e_green.sh nicht mit dem Argument"),
    ("GH_TOKEN entfernt", {REL: [sub(E2E_STEP, E2E_STEP.replace("        env:\n          GH_TOKEN: ${{ github.token }}\n", ""))]},
     f"{REL}:37: R1 Schritt „e2e grün auf dem Tag-Commit“ ohne GH_TOKEN"),
    ("GH_TOKEN mit anderem Wert",
     {REL: [sub(E2E_STEP, E2E_STEP.replace("${{ github.token }}", "${{ github.sha }}"))]},
     f"{REL}:37: R1 Schritt „e2e grün auf dem Tag-Commit“ ohne GH_TOKEN"),
    ("GH_TOKEN im env eines anderen Schritts statt im e2e-Schritt",
     {REL: [sub(E2E_STEP, E2E_STEP.replace("        env:\n          GH_TOKEN: ${{ github.token }}\n", "")),
            sub("    env:\n      TAG: ${{ github.ref_name }}\n",
                "    env:\n      TAG: ${{ github.ref_name }}\n      GH_TOKEN: ${{ github.token }}\n")]},
     f"{REL}:38: R1 Schritt „e2e grün auf dem Tag-Commit“ ohne GH_TOKEN"),
    ("Aufruf nur im Kommentar eines mehrzeiligen run: |",
     {REL: [sub(E2E_RUN, "        run: |\n          # bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n"
                         "          true\n")]},
     f"{REL}: R1 Job release: kein Schritt mit tool/check_e2e_green.sh"),
    ("Aufruf nur im Shell-Kommentar hinter einem Befehl",
     {REL: [sub(E2E_RUN, "        run: true # bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n")]},
     f"{REL}: R1 Job release: kein Schritt mit tool/check_e2e_green.sh"),
    ("zweiter Schritt mit demselben Aufruf", {REL: [sub(E2E_STEP, E2E_STEP + E2E_STEP)]},
     f"{REL}:41: R1 Job release: mehr als ein Schritt mit tool/check_e2e_green.sh"),
    # R2
    ("if: false am e2e-Schritt",
     {REL: [sub("      - name: e2e grün auf dem Tag-Commit\n", "      - name: e2e grün auf dem Tag-Commit\n        if: false\n")]},
     f"{REL}:38: R2 Schritt „e2e grün auf dem Tag-Commit“ hat if:"),
    ("continue-on-error am e2e-Schritt", {REL: [sub(E2E_RUN, E2E_RUN + "        continue-on-error: true\n")]},
     f"{REL}:41: R2 Schritt „e2e grün auf dem Tag-Commit“ hat continue-on-error:"),
    ("continue-on-error am Job release",
     {REL: [sub("    timeout-minutes: 105\n", "    timeout-minutes: 105\n    continue-on-error: true\n")]},
     f"{REL}:17: R2 Job release hat continue-on-error:"),
    # R3
    ("e2e-Schritt hinter Gate verschoben", {REL: [move(E2E_STEP, GATE, after=True)]},
     f"R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Gate“"),
    ("e2e-Schritt vor „Tag prüfen“ verschoben", {REL: [move(E2E_STEP, TAG)]},
     f"{REL}:29: R3 Schritt „e2e grün auf dem Tag-Commit“ liegt vor dem Schritt „Tag prüfen“"),
    ("Schritt „Tag prüfen“ fehlt", {REL: [sub(TAG, "      - name: Tag ansehen\n")]},
     f"{REL}: R3 Job release: kein Schritt „Tag prüfen“"),
    ("Schritt mit Secrets vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        env:\n          X: ${{ secrets.SIGNING_KEY_ALIAS }}\n"
                          "        run: echo x\n" + E2E_STEP)]},
     f"R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“"),
    ("signierter Build vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        run: tool/build_signed.sh \"$TAG\"\n" + E2E_STEP)]},
     f"R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“"),
    ("gh release vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        run: |\n          gh release view \"$TAG\"\n" + E2E_STEP)]},
     f"R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“"),
    # R4
    ("workflow_dispatch mit inputs",
     {REL: [sub("on:\n  push:\n    tags: ['v*']\n",
                "on:\n  push:\n    tags: ['v*']\n  workflow_dispatch:\n    inputs:\n      tag:\n        type: string\n")]},
     f"{REL}:6: R4 Auslöser workflow_dispatch unter on:"),
    ("inputs unter workflow_dispatch gemeldet",
     {REL: [sub("on:\n  push:\n    tags: ['v*']\n",
                "on:\n  push:\n    tags: ['v*']\n  workflow_dispatch:\n    inputs:\n      tag:\n        type: string\n")]},
     f"{REL}:7: R4 inputs unter on:"),
    ("on: als Liste mit workflow_dispatch",
     {REL: [sub("on:\n  push:\n    tags: ['v*']\n", "on: [push, workflow_dispatch]\n")]},
     f"{REL}:3: R4 Auslöser außer push unter on:"),
    ("on: ohne Auslöser", {REL: [sub("on:\n  push:\n    tags: ['v*']\n", "on:\n")]}, f"{REL}: R4 kein Auslöser push unter on:"),
    ("on: mit Listeneintrag statt Schlüssel", {REL: [sub("on:\n  push:\n    tags: ['v*']\n", "on:\n  - push\n")]},
     f"{REL}:4: R4 unerwartete Zeile unter on:"),
    ("on: fehlt", {REL: [sub("on:\n  push:\n    tags: ['v*']\n", "")]}, f"{REL}: R4 kein Abschnitt on:"),
    # R5
    ("ci_sysimage-Schritt gelöscht", {E2E: [sub(SYSIMAGE, "")]},
     f"{E2E}: R5 Job e2e: kein Schritt mit bash tool/ci_sysimage.sh ${{{{ matrix.api }}}}"),
    ("ci_sysimage-Schritt mit if:",
     {E2E: [sub(SYSIMAGE, SYSIMAGE.replace("installieren\n", "installieren\n        if: matrix.api == 31\n"))]},
     f"{E2E}:80: R5 Schritt „Systemimage installieren“ hat if:"),
    ("ci_sysimage-Schritt hinter den ersten Emulator-Schritt verschoben", {E2E: [move(SYSIMAGE, EMU_NEXT)]},
     f"R5 Schritt „Systemimage installieren“ liegt nach dem Schritt mit uses: ReactiveCircus/android-emulator-runner@"),
    ("ci_ndk-Schritt in e2e.yml mit continue-on-error",
     {E2E: [sub(NDK, NDK + "        continue-on-error: true\n")]},
     f"{E2E}:66: R5 Schritt „Android-NDK installieren“ hat continue-on-error:"),
    ("ci_ndk-Schritt in e2e.yml hinter den ersten Emulator-Schritt verschoben", {E2E: [move(NDK, EMU_NEXT)]},
     f"R5 Schritt „Android-NDK installieren“ liegt nach dem Schritt mit uses: ReactiveCircus/android-emulator-runner@"),
    ("kein Emulator-Schritt in e2e.yml", {E2E: [("all", "ReactiveCircus/android-emulator-runner@", "x/emu@")]},
     f"{E2E}: R5 Job e2e: kein Schritt mit uses: ReactiveCircus/android-emulator-runner@"),
    # R6
    ("ci_ndk-Schritt in nightly.yml gelöscht", {NIGHTLY: [sub(NDK, "")]},
     f"{NIGHTLY}: R6 Job nightly: kein Schritt mit bash tool/ci_ndk.sh"),
    ("ci_ndk-Schritt in nightly.yml mit if:",
     {NIGHTLY: [sub(NDK, NDK.replace("installieren\n", "installieren\n        if: false\n"))]},
     f"{NIGHTLY}:75: R6 Schritt „Android-NDK installieren“ hat if:"),
    ("ci_ndk-Schritt in nightly.yml doppelt", {NIGHTLY: [sub(NDK, NDK + NDK)]},
     f"{NIGHTLY}:76: R6 Job nightly: mehr als ein Schritt mit bash tool/ci_ndk.sh"),
    ("ci_ndk-Schritt in release.yml hinter Gate verschoben", {REL: [move(NDK, GATE, after=True)]},
     f"R6 Schritt „Android-NDK installieren“ liegt nach dem Schritt mit sh tool/gate.sh"),
    ("Gate-Schritt in nightly.yml fehlt", {NIGHTLY: [sub(GATE, "")]},
     f"{NIGHTLY}: R6 Job nightly: kein Schritt mit sh tool/gate.sh"),
    # fail-closed
    ("release.yml fehlt", [delete(REL)], f"{REL}: Datei fehlt"),
    ("e2e.yml fehlt", [delete(E2E)], f"{E2E}: Datei fehlt"),
    ("nightly.yml fehlt", [delete(NIGHTLY)], f"{NIGHTLY}: Datei fehlt"),
    ("Job release umbenannt", {REL: [sub("\n  release:\n", "\n  freigabe:\n")]}, f"{REL}: Job release fehlt"),
    ("Job nightly ohne steps:", {NIGHTLY: [sub("    steps:\n      - uses: actions/checkout", "    schritte:\n      - uses: actions/checkout")]},
     f"{NIGHTLY}: Job nightly ohne steps:"),
    # Gegenfälle
    ("Kommentarzeilen in Schritten und zwischen Schritten grün",
     {REL: [sub(E2E_STEP, "  # Kommentar ganz links\n      # Kommentar vor dem Schritt\n"
                          "      - name: e2e grün auf dem Tag-Commit\n            # eingerückter Kommentar\n"
                          "        env:\n          # Kommentar im env\n          GH_TOKEN: ${{ github.token }}\n"
                          "        # Kommentar vor run\n" + E2E_RUN)]}, None),
    ("harmloser Schritt zwischen „Tag prüfen“ und e2e-Schritt grün", {REL: [sub(E2E_STEP, HARMLESS + E2E_STEP)]}, None),
    ("geänderte Einrückung des env-Blocks grün",
     {REL: [sub("          GH_TOKEN: ${{ github.token }}\n        run: bash tool/check_e2e_green.sh",
                "              GH_TOKEN: ${{ github.token }}\n        run: bash tool/check_e2e_green.sh")]}, None),
    ("Aufruf in mehrzeiligem run: | grün",
     {REL: [sub(E2E_RUN, "        run: |\n          set -eu\n"
                         "          bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n")]}, None),
    ("Schlüssel in anderer Reihenfolge grün",
     {REL: [sub(E2E_STEP, "      - run: bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n"
                          "        env:\n          GH_TOKEN: ${{ github.token }}\n"
                          "        name: e2e grün auf dem Tag-Commit\n")]}, None),
]


def apply(root, changes):
    """Wendet die Änderungen an; Rückgabe: Fehlertext oder None."""
    if isinstance(changes, list):
        for _, path in changes:
            os.remove(os.path.join(root, path))
        return None
    for path, ops in changes.items():
        full = os.path.join(root, path)
        with open(full, encoding="utf-8") as f:
            text = f.read()
        for op in ops:
            if op[0] == "all":
                if op[1] not in text:
                    return f"Ausgangstext fehlt in {path}: {op[1]!r}"
                text = text.replace(op[1], op[2])
                continue
            old = op[1]
            anchor = op[2] if op[0] == "move" else None
            if text.count(old) != 1:
                return f"Ausgangstext nicht genau einmal in {path}: {old!r}"
            if op[0] == "sub":
                text = text.replace(old, op[2])
                continue
            text = text.replace(old, "")
            if text.count(anchor) != 1:
                return f"Anker nicht genau einmal in {path}: {anchor!r}"
            text = text.replace(anchor, anchor + old if op[3] else old + anchor)
        with open(full, "w", encoding="utf-8") as f:
            f.write(text)
    return None


def run(root):
    r = subprocess.run([sys.executable, "-I", CHECK, root], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def main():
    failed = 0
    src = os.path.join(REPO, WF)
    for name, changes, expect in CASES:
        with tempfile.TemporaryDirectory() as d:
            shutil.copytree(src, os.path.join(d, WF))
            err = apply(d, changes)
            if err:
                print(f"FALSCH {name}: {err}")
                failed += 1
                continue
            rc, out = run(d)
        ok = rc == 0 and "Workflow-Anschlüsse ok" in out if expect is None else (rc == 1 and expect in out)
        print(("OK    " if ok else "FALSCH") + f" {name}" + ("" if ok else f" (rc={rc}): {out.strip()}"))
        failed += not ok
    rc, out = run(REPO)
    ok = rc == 0 and "Workflow-Anschlüsse ok" in out
    print(("OK    " if ok else "FALSCH") + " echte Workflows grün" + ("" if ok else f" (rc={rc}): {out.strip()}"))
    failed += not ok
    print("Selbsttest grün" if not failed else f"Selbsttest rot: {failed} Fälle")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
