#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d "$PWD/build/route-tests.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
tool="$PWD/build/bin/armbridge"
fixture="$PWD/gui2/ARM64 Demo.app"
apps="$root/Managed"
app="$apps/Local ARM.app"
mkdir -p "$apps/Install" "$root/External"
ditto "$fixture" "$app"
before=$(stat -f "%i" "$app")
once() {
    build/bin/armbridge-watch --once --inbox "$apps/Install" --source "$root/External" --destination "$apps"
}
once
[[ -x "$app/Contents/MacOS/ArmBridgeHost" ]]
codesign --verify --deep --strict "$app"
clang -O2 -fobjc-arc -ISources -framework Foundation -framework Security Tests/Dock.m -o "$root/TestDock"
"$root/TestDock" "$app"
"$app/Contents/MacOS/ArmBridgeHost" --probe | grep -F '• PASS'
diff -r "$fixture" "$app/Contents/Resources/ArmBridgeOriginal/Local ARM.app"
"$tool" restore "$app"
[[ $(stat -f "%i" "$app") == "$before" ]]
diff -r "$app" "$fixture"
once
[[ $(stat -f "%i" "$app") == "$before" ]]
"$tool" integrate "$app"
[[ -x "$app/Contents/MacOS/ArmBridgeHost" ]]
"$tool" restore "$app"
[[ $(stat -f "%i" "$app") == "$before" ]]
ln -s "$app" "$root/Link.app"
if "$tool" integrate "$root/Link.app"; then exit 1; fi
if "$tool" open "$app" --automatic; then exit 1; fi
if "$tool" restore "$fixture"; then exit 1; fi
[[ $(stat -f "%i" "$app") == "$before" ]]
echo 'PASS: watched same-path ARM install, original inode restored, opt-out survives rescan, symlink and auto-execution refused'
