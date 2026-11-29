#!/usr/bin/env python3
"""Selbsttest für tool/check_workflows.py.

Kopiert die echten Workflows (.github/workflows/) in ein temporäres Verzeichnis und verändert die Kopie je Fall per
Textersetzung; die echten Dateien bleiben unberührt. Jede Ersetzung muss ihren Ausgangstext genau einmal finden,
sonst ist der Fall selbst rot (damit kein Fall still ins Leere geht, wenn sich ein Workflow ändert). Erwartet wird je
Fall Exit 1 mit einer Meldung, die Datei und Regel nennt, bzw. Exit 0 für die Gegenfälle. Dazu ruft er shell_code direkt
mit Paaren aus Zeile und erwartetem Code auf (SHELL_CODE). Wird eine Regel im
Prüfskript entfernt oder aufgeweicht, wird der zugehörige Fall grün und dieser Test rot.
Aufruf: python3 tool/check_workflows_test.py"""
import importlib.util, os, shutil, subprocess, sys, tempfile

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
E2E_CMD = "bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\""
NOT_EXACT = "(nichts davor, dahinter oder daneben)"
R1_NOT_EXACT = (f"{REL}:40: R1 Schritt „e2e grün auf dem Tag-Commit“: run ist nicht genau „{E2E_CMD}“ "
                + NOT_EXACT)
DEFAULTS = "    defaults:\n      run:\n        shell: bash {0}\n"
TOP_DEFAULTS = "defaults:\n  run:\n    shell: bash {0}\nconcurrency:\n"
GH_TOKEN_LINE = "          GH_TOKEN: ${{ github.token }}\n"
REL_TAG = "      TAG: ${{ github.ref_name }}\n"
E2E_SHARD = "      E2E_SHARD: ${{ matrix.shard }}\n"
NIGHTLY_SHA = "      SHA: ${{ github.sha }}\n"


def before_e2e(run):
    """Schritt „Vorab“ mit diesem run (Inhalt nach „run:“, ggf. mit Folgezeilen) vor dem e2e-Schritt einfügen."""
    return {REL: [sub(E2E_STEP, f"      - name: Vorab\n        run: {run}\n" + E2E_STEP)]}


def bash_env(path, line, rule):
    return f"{path}:{line}: {rule} {path} nennt BASH_ENV (nicht erlaubt; die Shell liest die Datei vor jedem run)"


def e2e_run(new):
    """e2e-Aufruf durch new ersetzen (new: Inhalt nach „run:“, ggf. mit Folgezeilen)."""
    return {REL: [sub(E2E_RUN, f"        run: {new}\n")]}


def e2e_block(*lines):
    return {REL: [sub(E2E_RUN, "        run: |\n" + "".join(f"          {l}\n" for l in lines))]}


def not_exact(path, line, rule, name, cmd):
    return f"{path}:{line}: {rule} Schritt „{name}“: run ist nicht genau „{cmd}“ {NOT_EXACT}"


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
    ("zweiter Schritt nennt den Aufruf entschärft",
     {REL: [sub(E2E_STEP, E2E_STEP + "      - name: Nochmal\n        run: true || bash tool/check_e2e_green.sh x\n")]},
     f"{REL}:41: R1 Job release: mehr als ein Schritt mit tool/check_e2e_green.sh"),
    # R1: genauer Aufruf (kein verschluckter Exit-Code)
    ("Aufruf mit angehängtem || true", e2e_run(E2E_CMD + " || true"), R1_NOT_EXACT),
    ("Aufruf mit angehängtem ; true", e2e_run(E2E_CMD + " ; true"), R1_NOT_EXACT),
    ("Aufruf mit angehängtem || :", e2e_run(E2E_CMD + " || :"), R1_NOT_EXACT),
    ("Aufruf mit angehängtem &", e2e_run(E2E_CMD + " &"), R1_NOT_EXACT),
    ("Aufruf in Klammern mit || true", e2e_run("(" + E2E_CMD + ") || true"), R1_NOT_EXACT),
    ("Aufruf mit vorangestelltem true ||", e2e_run("true || " + E2E_CMD), R1_NOT_EXACT),
    ("run: | mit exit 0 vor dem Aufruf", e2e_block("exit 0", E2E_CMD), R1_NOT_EXACT),
    ("run: | mit set +e vor dem Aufruf", e2e_block("set +e", E2E_CMD), R1_NOT_EXACT),
    ("run: | mit set -eu vor dem Aufruf", e2e_block("set -eu", E2E_CMD), R1_NOT_EXACT),
    ("run: | mit true nach dem Aufruf", e2e_block(E2E_CMD, "true"), R1_NOT_EXACT),
    ("run: > mit zwei Codezeilen",
     {REL: [sub(E2E_RUN, "        run: >\n          " + E2E_CMD + "\n          || true\n")]}, R1_NOT_EXACT),
    ("einzeiliges run: mit || true in der Folgezeile", e2e_run(E2E_CMD + "\n          || true"), R1_NOT_EXACT),
    ("einzeiliges run: mit ; exit 0 in der Folgezeile nach Leerzeile",
     e2e_run(E2E_CMD + "\n\n          ; exit 0"), R1_NOT_EXACT),
    # R2
    ("if: false am e2e-Schritt",
     {REL: [sub("      - name: e2e grün auf dem Tag-Commit\n", "      - name: e2e grün auf dem Tag-Commit\n        if: false\n")]},
     f"{REL}:38: R2 Schritt „e2e grün auf dem Tag-Commit“ hat if:"),
    ("continue-on-error am e2e-Schritt", {REL: [sub(E2E_RUN, E2E_RUN + "        continue-on-error: true\n")]},
     f"{REL}:41: R2 Schritt „e2e grün auf dem Tag-Commit“ hat continue-on-error:"),
    ("continue-on-error am Job release",
     {REL: [sub("    timeout-minutes: 105\n", "    timeout-minutes: 105\n    continue-on-error: true\n")]},
     f"{REL}:17: R2 Job release hat continue-on-error:"),
    ("shell: bash {0} am e2e-Schritt", {REL: [sub(E2E_RUN, E2E_RUN + "        shell: bash {0}\n")]},
     f"{REL}:41: R2 Schritt „e2e grün auf dem Tag-Commit“ hat shell: (nicht erlaubt)"),
    ("defaults: am Job release",
     {REL: [sub("    timeout-minutes: 105\n", "    timeout-minutes: 105\n" + DEFAULTS)]},
     f"{REL}:17: R2 Job release hat defaults: (nicht erlaubt)"),
    ("defaults: auf oberster Ebene von release.yml", {REL: [sub("concurrency:\n", TOP_DEFAULTS)]},
     f"{REL}:8: R2 {REL} hat defaults: auf oberster Ebene (nicht erlaubt)"),
    ("BASH_ENV im env des e2e-Schritts",
     {REL: [sub(E2E_STEP, E2E_STEP.replace(GH_TOKEN_LINE, GH_TOKEN_LINE + "          BASH_ENV: /tmp/x\n"))]},
     bash_env(REL, 40, "R2")),
    ("BASH_ENV im env des Jobs release", {REL: [sub(REL_TAG, REL_TAG + "      BASH_ENV: /tmp/x\n")]},
     bash_env(REL, 24, "R2")),
    ("BASH_ENV im env auf oberster Ebene von release.yml",
     {REL: [sub("concurrency:\n", "env:\n  BASH_ENV: /tmp/x\nconcurrency:\n")]}, bash_env(REL, 9, "R2")),
    ("gequoteter Schlüssel \"BASH_ENV\" im env des e2e-Schritts",
     {REL: [sub(E2E_STEP, E2E_STEP.replace(GH_TOKEN_LINE, GH_TOKEN_LINE + "          \"BASH_ENV\": /tmp/x\n"))]},
     bash_env(REL, 40, "R2")),
    ("BASH_ENV über $GITHUB_ENV in einem Schritt vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        run: echo \"BASH_ENV=/tmp/x\" >> \"$GITHUB_ENV\"\n" + E2E_STEP)]},
     bash_env(REL, 38, "R2")),
    ("BASH_ENV über $GITHUB_ENV hinter \"a #\" in einzeiligem run",
     before_e2e("echo \"a #\"; echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\""), bash_env(REL, 38, "R2")),
    ("BASH_ENV über $GITHUB_ENV hinter \"a #\" in run: |",
     before_e2e("|\n          set -eu\n          echo \"a #\"; echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\""),
     bash_env(REL, 40, "R2")),
    ("BASH_ENV über $GITHUB_ENV hinter 'a #'",
     before_e2e("echo 'a #'; echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\""), bash_env(REL, 38, "R2")),
    ("BASH_ENV über $GITHUB_ENV hinter \"x\\\" #\" (escaptes Anführungszeichen in \"…\")",
     before_e2e("echo \"x\\\" #\"; echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\""), bash_env(REL, 38, "R2")),
    ("BASH_ENV über $GITHUB_ENV vor offenem \"a # am Zeilenende",
     before_e2e("echo BASH_ENV=/tmp/x >> \"$GITHUB_ENV\"; echo \"a #"), bash_env(REL, 38, "R2")),
    ("BASH_ENV hinter offenem \"a # am Zeilenende", before_e2e("echo \"a # BASH_ENV"), bash_env(REL, 38, "R2")),
    ("BASH_ENV im env des Jobs release und des e2e-Schritts: je Zeile eine Meldung",
     {REL: [sub(REL_TAG, REL_TAG + "      BASH_ENV: /tmp/x\n"),
            sub(E2E_STEP, E2E_STEP.replace(GH_TOKEN_LINE, GH_TOKEN_LINE + "          BASH_ENV: /tmp/y\n"))]},
     (bash_env(REL, 24, "R2"), bash_env(REL, 41, "R2"))),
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
    ("--print-version mit ; und signiertem Build vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        run: tool/build_signed.sh --print-version \"$TAG\"; "
                          "tool/build_signed.sh \"$TAG\"\n" + E2E_STEP)]},
     f"{REL}:39: R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“ (Zeile 37;"),
    ("--print-version mit && und signiertem Build vor dem e2e-Schritt",
     {REL: [sub(E2E_STEP, "      - name: Vorab\n        run: tool/build_signed.sh --print-version \"$TAG\" && "
                          "tool/build_signed.sh \"$TAG\"\n" + E2E_STEP)]},
     f"{REL}:39: R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“ (Zeile 37;"),
    ("--print-version mit \" #\" und signiertem Build vor dem e2e-Schritt",
     before_e2e("tool/build_signed.sh --print-version \"$TAG\" \" #\"; tool/build_signed.sh \"$TAG\""),
     f"{REL}:39: R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“ "
     "(Zeile 37; Gate, Build, Release oder Secrets)"),
    ("Gate-Aufruf hinter \" #\" vor dem e2e-Schritt", before_e2e("echo \" #\"; sh tool/gate.sh"),
     f"{REL}:39: R3 Schritt „e2e grün auf dem Tag-Commit“ liegt nach dem Schritt „Vorab“ (Zeile 37"),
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
    ("ci_sysimage-Aufruf mit || true",
     {E2E: [sub(SYSIMAGE, SYSIMAGE.replace("${{ matrix.api }}\n", "${{ matrix.api }} || true\n"))]},
     not_exact(E2E, 80, "R5", "Systemimage installieren", "bash tool/ci_sysimage.sh ${{ matrix.api }}")),
    ("ci_ndk-Aufruf in e2e.yml mit || true", {E2E: [sub(NDK, NDK.replace("ci_ndk.sh\n", "ci_ndk.sh || true\n"))]},
     not_exact(E2E, 65, "R5", "Android-NDK installieren", "bash tool/ci_ndk.sh")),
    ("ci_sysimage-Aufruf mit || true in der Folgezeile",
     {E2E: [sub(SYSIMAGE, SYSIMAGE.replace("matrix.api }}\n", "matrix.api }}\n          || true\n"))]},
     not_exact(E2E, 80, "R5", "Systemimage installieren", "bash tool/ci_sysimage.sh ${{ matrix.api }}")),
    ("ci_sysimage-Aufruf mit sh statt bash",
     {E2E: [sub(SYSIMAGE, SYSIMAGE.replace("run: bash", "run: sh"))]},
     not_exact(E2E, 80, "R5", "Systemimage installieren", "bash tool/ci_sysimage.sh ${{ matrix.api }}")),
    ("shell: am ci_sysimage-Schritt", {E2E: [sub(SYSIMAGE, SYSIMAGE + "        shell: bash {0}\n")]},
     f"{E2E}:81: R5 Schritt „Systemimage installieren“ hat shell: (nicht erlaubt)"),
    ("defaults: auf oberster Ebene von e2e.yml", {E2E: [sub("concurrency:\n", TOP_DEFAULTS)]},
     f"{E2E}:13: R5 {E2E} hat defaults: auf oberster Ebene (nicht erlaubt)"),
    ("BASH_ENV im env des Jobs e2e", {E2E: [sub(E2E_SHARD, E2E_SHARD + "      BASH_ENV: /tmp/x\n")]},
     bash_env(E2E, 25, "R5")),
    ("BASH_ENV im env des ci_sysimage-Schritts",
     {E2E: [sub(SYSIMAGE, SYSIMAGE.replace("installieren\n", "installieren\n        env:\n          BASH_ENV: /tmp/x\n"))]},
     bash_env(E2E, 81, "R5")),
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
    ("ci_ndk-Aufruf in nightly.yml mit || true",
     {NIGHTLY: [sub(NDK, NDK.replace("ci_ndk.sh\n", "ci_ndk.sh || true\n"))]},
     not_exact(NIGHTLY, 75, "R6", "Android-NDK installieren", "bash tool/ci_ndk.sh")),
    ("ci_ndk-Aufruf in nightly.yml mit || true in der Folgezeile",
     {NIGHTLY: [sub(NDK, NDK.replace("ci_ndk.sh\n", "ci_ndk.sh\n          || true\n"))]},
     not_exact(NIGHTLY, 75, "R6", "Android-NDK installieren", "bash tool/ci_ndk.sh")),
    ("ci_ndk-Aufruf in release.yml mit || true", {REL: [sub(NDK, NDK.replace("ci_ndk.sh\n", "ci_ndk.sh || true\n"))]},
     not_exact(REL, 53, "R6", "Android-NDK installieren", "bash tool/ci_ndk.sh")),
    ("shell: am ci_ndk-Schritt in nightly.yml", {NIGHTLY: [sub(NDK, NDK + "        shell: bash {0}\n")]},
     f"{NIGHTLY}:76: R6 Schritt „Android-NDK installieren“ hat shell: (nicht erlaubt)"),
    ("defaults: auf oberster Ebene von nightly.yml", {NIGHTLY: [sub("concurrency:\n", TOP_DEFAULTS)]},
     f"{NIGHTLY}:12: R6 {NIGHTLY} hat defaults: auf oberster Ebene (nicht erlaubt)"),
    ("BASH_ENV im env des Jobs nightly", {NIGHTLY: [sub(NIGHTLY_SHA, NIGHTLY_SHA + "      BASH_ENV: /tmp/x\n")]},
     bash_env(NIGHTLY, 57, "R6")),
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
    ("Aufruf in mehrzeiligem run: | mit Kommentarzeile davor grün",
     e2e_block("# nur dieser eine Befehl", E2E_CMD), None),
    ("Aufruf mit Shell-Kommentar am Zeilenende grün", e2e_run(E2E_CMD + " # Kommentar"), None),
    ("Aufruf mit Leerraum am Zeilenende grün", e2e_run(E2E_CMD + "   "), None),
    ("Aufruf in run: | mit Leerzeile und Leerraum am Zeilenende grün", e2e_block("", E2E_CMD + "  "), None),
    ("„Tag prüfen“ mit --print-version und Shell-Kommentar grün",
     {REL: [sub("          tool/build_signed.sh --print-version \"$TAG\"\n",
                "          tool/build_signed.sh --print-version \"$TAG\" # nur Version\n")]}, None),
    ("Kommentarzeile mit BASH_ENV im Job release grün",
     {REL: [sub(REL_TAG, REL_TAG + "      # BASH_ENV ist hier verboten\n")]}, None),
    ("BASH_ENV im Kommentar am Zeilenende grün",
     {REL: [sub(REL_TAG, "      TAG: ${{ github.ref_name }} # kein BASH_ENV\n")]}, None),
    ("escaptes \\\" vor # BASH_ENV in einem Schritt vor dem e2e-Schritt grün",
     before_e2e("echo \\\"a # BASH_ENV"), None),
    ("BASH_ENV im Kommentar nach 'x\\' grün (kein Escape in '…')", before_e2e("echo 'x\\' # BASH_ENV"), None),
    ("BASH_ENV im Kommentar nach geschlossenen Anführungszeichen grün", before_e2e("echo \"a\" # BASH_ENV"), None),
    ("Schlüssel in anderer Reihenfolge grün",
     {REL: [sub(E2E_STEP, "      - run: bash tool/check_e2e_green.sh \"$(git rev-parse 'HEAD^{commit}')\"\n"
                          "        env:\n          GH_TOKEN: ${{ github.token }}\n"
                          "        name: e2e grün auf dem Tag-Commit\n")]}, None),
]


# shell_code direkt: (Zeile, erwarteter Code)
SHELL_CODE = [
    ("a # b", "a "),
    ("# b", ""),
    ('echo "a #" x', 'echo "a #" x'),
    ("echo 'a #' x", "echo 'a #' x"),
    ('echo \\"a # b', 'echo \\"a '),
    ('echo "a # b', 'echo "a # b'),
    ("version=${TAG#v}", "version=${TAG#v}"),
    ('echo "x\\" #" y # z', 'echo "x\\" #" y '),
    ("echo 'x\\' # z", "echo 'x\\' "),
    ('echo "a"# b', 'echo "a"# b'),
    ("echo \\# b", "echo \\# b"),
    ("echo \\ # b", "echo \\ # b"),
    ("echo 'a # b", "echo 'a # b"),
]


def load_check():
    spec = importlib.util.spec_from_file_location("check_workflows", CHECK)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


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
    shell_code = load_check().shell_code
    for line, want in SHELL_CODE:
        got = shell_code(line)
        ok = got == want
        print(("OK    " if ok else "FALSCH") + f" shell_code({line!r}) == {want!r}" + ("" if ok else f" (ist {got!r})"))
        failed += not ok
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
        expects = (expect,) if isinstance(expect, str) else expect
        ok = (rc == 0 and "Workflow-Anschlüsse ok" in out if expect is None
              else (rc == 1 and all(e in out for e in expects)))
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
