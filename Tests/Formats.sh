#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-formats.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Formats.app"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Formats "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.Formats "$app/Contents/Info.plist"
clang -arch arm64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -framework Foundation Tests/Formats.m -o "$app/Contents/MacOS/Formats"
codesign --force --sign - "$app"
"${ENGINE:-build/bin/hao}" --arm-app -- "$app/Contents/MacOS/Formats"
