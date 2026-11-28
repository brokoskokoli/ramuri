#!/bin/sh
# Selbsttest für tool/check_release_apk.sh ohne Android SDK: ein temporäres ANDROID_HOME mit einer Attrappe für
# build-tools/<version>/aapt und ein kleines Test-APK (ZIP, erzeugt mit python3 -I und zipfile).
# Die Attrappe liefert für dump badging, dump permissions, dump xmltree (Manifest und res/*.xml) und
# dump --values resources Ausgaben, mit denen alle Prüfungen vor der Debug-Prüfung grün sind (Auszüge aus
# tool/check_release_manifest_test.py, ergänzt um Netzwerk-Sicherheitskonfiguration, CAMERA, VIBRATE und uses-feature).
# Fälle:
#   (a) sauberes Test-APK -> Exit 0, "Keine Debug-Quelle im Release-APK"
#   (b) dasselbe APK mit einem Eintrag, der den Marker aus app/lib/debug/debug_ppg_panel.dart enthält (zur Laufzeit
#       aus der Quelle gelesen) -> Exit != 0, Meldung von tool/check_debug_code.py mit dem Dateinamen
#   (c) ANDROID_HOME ohne aapt -> Exit != 0, "aapt nicht gefunden"
# Belegt damit, dass check_release_apk.sh die Marker-Prüfung am Artefakt wirklich ausführt (SEC-0009).
# Aufruf: sh tool/check_release_apk_test.sh
tooldir=$(cd "$(dirname "$0")" && pwd)
script=$tooldir/check_release_apk.sh
root=$(dirname "$tooldir")
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0

src=$root/app/lib/debug/debug_ppg_panel.dart
marker=$(sed -n "s/^const String [A-Za-z0-9_]*Marker = '\([^']*\)';\$/\1/p" "$src" 2>/dev/null)
[ -n "$marker" ] && [ "$(echo "$marker" | wc -l | tr -d ' ')" -eq 1 ] || {
  echo "FAIL Marker in $src nicht gefunden"; exit 1; }

sdk=$tmp/sdk
bt=$sdk/build-tools/34.0.0
fix=$bt/fixtures
mkdir -p "$fix/xml" "$tmp/leer/build-tools/34.0.0" || exit 1

# Ausgaben der Attrappe und Test-APKs. Inhalte rein synthetisch (keine Schlüssel, keine Gesundheitsdaten).
python3 -I -B - "$tooldir" "$fix" "$tmp" "$marker" <<'PY' || { echo "FAIL Attrappen nicht erzeugt"; exit 1; }
import os, sys, zipfile
tooldir, fix, tmp, marker = sys.argv[1:5]
sys.path.insert(0, tooldir)
import check_release_manifest_test as m

NSC_REF = "@0x7f0e0002"
NSC = ("E: network-security-config (line=2)\n"
       "  E: base-config (line=3)\n"
       "    A: cleartextTrafficPermitted=(type 0x12)0x0\n")


def feature(name):
    return ("    E: uses-feature (line=10)\n" + m.a(6, "name", m.s(name)) + m.a(6, "required", m.FALSE))


tree = m.tree(*m.BASE)
head, app = tree.split("    E: application (line=50)\n", 1)
tree = (head + feature("android.hardware.camera") + feature("android.hardware.camera.flash")
        + "    E: application (line=50)\n"
        + m.a(6, "networkSecurityConfig", NSC_REF) + m.a(6, "usesCleartextTraffic", m.FALSE) + app)
perms = (m.PERMS + "uses-permission: name='android.permission.CAMERA'\n"
         + "uses-permission: name='android.permission.VIBRATE'\n")
xml = dict(m.XML)
xml["res/nsc.xml"] = NSC
out = {
    "badging.txt": f"package: name='{m.PKG}' versionCode='1' versionName='0.0.0'\n",
    "perms.txt": perms,
    "tree.txt": tree,
    "resources.txt": m.resources(),
}
for name, text in out.items():
    with open(os.path.join(fix, name), "w", encoding="utf-8") as f:
        f.write(text)
for path, text in xml.items():
    with open(os.path.join(fix, "xml", path.replace("/", "%")), "w", encoding="utf-8") as f:
        f.write(text)


def apk(name, extra=None):
    with zipfile.ZipFile(os.path.join(tmp, name), "w") as z:
        z.writestr("AndroidManifest.xml", b"\x03\x00\x08\x00synthetisch")
        z.writestr("classes.dex", b"dex\n035\x00synthetisch")
        for path in xml:
            z.writestr(path, b"\x03\x00\x08\x00synthetisch")
        if extra:
            z.writestr(*extra)


apk("sauber.apk")
apk("debug.apk", ("lib/arm64-v8a/libapp.so", b"\x7fELF synthetisch " + marker.encode() + b" Ende"))
PY

# aapt-Attrappe: gibt die Auszüge aus fixtures/ aus, fail-closed bei allem anderen.
cat > "$bt/aapt" <<'X'
#!/bin/sh
fix=$(cd "$(dirname "$0")" && pwd)/fixtures
[ "$1" = dump ] || exit 2
case "$2" in
  badging) cat "$fix/badging.txt" ;;
  permissions) cat "$fix/perms.txt" ;;
  --values) [ "$3" = resources ] || exit 2; cat "$fix/resources.txt" ;;
  xmltree)
    if [ "$4" = AndroidManifest.xml ]; then cat "$fix/tree.txt"
    else f=$fix/xml/$(echo "$4" | tr / %); [ -f "$f" ] || { echo "ERROR: $4 nicht gefunden" >&2; exit 1; }; cat "$f"
    fi ;;
  *) exit 2 ;;
esac
X
chmod +x "$bt/aapt"

# fall <Name> <ANDROID_HOME> <apk> <erwarteter Exit: 0 | rot> <erwarteter Text (grep -F)>
fall() {
  ANDROID_HOME=$2 sh "$script" "$3" > "$tmp/out" 2>&1; rc=$?
  case "$4" in 0) ok_rc=$([ $rc -eq 0 ] && echo 1) ;; *) ok_rc=$([ $rc -ne 0 ] && echo 1) ;; esac
  if [ -n "$ok_rc" ] && grep -qF -- "$5" "$tmp/out"; then echo "OK   $1"
  else echo "FAIL $1 (Exit $rc, erwartet $4 mit \"$5\")"; cat "$tmp/out"; fails=$((fails + 1)); fi
}
fall "(a) sauberes APK grün" "$sdk" "$tmp/sauber.apk" 0 "Keine Debug-Quelle im Release-APK"
fall "(a) Marker-Prüfung am APK lief" "$sdk" "$tmp/sauber.apk" 0 "Keine Debug-Quelle aus app/lib/debug/ in sauber.apk"
fall "(b) Marker von debug_ppg_panel.dart rot" "$sdk" "$tmp/debug.apk" rot \
  "debug.apk enthält die Debug-Quelle app/lib/debug/debug_ppg_panel.dart"
grep -qF "Keine Debug-Quelle im Release-APK" "$tmp/out" && {
  echo "FAIL (b) meldet trotz Marker ein sauberes APK"; fails=$((fails + 1)); }
fall "(c) ohne aapt rot" "$tmp/leer" "$tmp/sauber.apk" rot "aapt nicht gefunden"

[ $fails -eq 0 ] && echo "check_release_apk-Test GRÜN" || { echo "check_release_apk-Test ROT"; exit 1; }
