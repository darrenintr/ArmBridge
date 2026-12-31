#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d "$PWD/build/testzip.XXXXXX")
trap 'rm -rf "$d"' EXIT
src="$PWD/gui2/ARM64 Demo.app"
ditto -c -k --keepParent "$src" "$d/Demo.zip"
build/bin/armbridge inspect "$d/Demo.zip" | grep -q '"route":"hao"'
build/bin/armbridge install "$d/Demo.zip" --destination "$d/out"
diff -r "$src" "$d/out/ARM64 Demo.app/Contents/Resources/ArmBridgeOriginal/ARM64 Demo.app"
"$d/out/ARM64 Demo.app/Contents/MacOS/ArmBridgeHost" --probe | grep -F '• PASS'
/usr/bin/python3 -I - "$d" <<'PY'
import os, pathlib, sys, zipfile
d=pathlib.Path(sys.argv[1])
with zipfile.ZipFile(d/"Demo.zip") as z:
    items = [(f, z.read(f)) for f in z.infolist()]
for i, name in enumerate(["../outside", "bad.app/Contents/file", "ARM64 Demo.app/../../outside",
                           "ARM64 Demo.app/link", "ARM64 Demo.app/contents/Info.plist"]):
    with zipfile.ZipFile(d/f"bad{i}.zip", "w") as z:
        for item, contents in items:
            z.writestr(item, contents)
        f=zipfile.ZipInfo(name)
        if i==3: f.external_attr=0o120777<<16
        z.writestr(f, b"../../outside")
PY
for f in "$d"/bad*.zip; do
    if build/bin/armbridge install "$f" --destination "$d/invalid" >/dev/null 2>&1; then exit 1; fi
done
[[ ! -e "$d/invalid" && ! -e "$d/outside" ]]
if build/bin/armbridge install "$d/Demo.zip" --downloaded --destination "$d/untrusted" >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$d/untrusted" ]]
echo 'PASS: single-app ZIP, signed guest, traversal, links, collision, multi-app and download policy'
