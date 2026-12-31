#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-arrays.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Arrays.app"
binary="$app/Contents/MacOS/Arrays"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Arrays "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.Arrays "$app/Contents/Info.plist"
xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors -module-cache-path "$scratch/Modules" Tests/ArrayStorage.swift -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ulimit -c 0
"${ENGINE:-build/bin/hao}" --arm-app -- "$binary" >"$scratch/out" 2>&1 || { head -n 18 "$scratch/out"; exit 1; }
for serial in 1 2 3 4; do
    [[ $(grep -Fxc "verified $serial" "$scratch/out") == 1 ]]
    [[ $(grep -Fxc "release $serial" "$scratch/out") == 1 ]]
done
grep -F 'PASS: Swift array allocation' "$scratch/out"
