#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-tags.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/EnumTags.app"
binary="$app/Contents/MacOS/EnumTags"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string EnumTags "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.EnumTags "$app/Contents/Info.plist"
xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors -module-cache-path "$scratch/Modules" Tests/EnumTags/Model.swift Tests/EnumTags/main.swift -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ulimit -c 0
"${ENGINE:-build/bin/hao}" --arm-app -- "$binary" >"$scratch/out" 2>&1 || { head -n 18 "$scratch/out"; exit 1; }
grep -F 'PASS: generic String enum tags' "$scratch/out"
