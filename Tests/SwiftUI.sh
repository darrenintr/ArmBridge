#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
engine=${ENGINE:-build/bin/hao}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-swiftui.XXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
ulimit -c 0

app="$scratch/SwiftUI Probe.app"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SwiftUI "$app/Contents/Info.plist"
plutil -replace CFBundleName -string 'SwiftUI Probe' "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.SwiftUI "$app/Contents/Info.plist"
plutil -insert LSBackgroundOnly -bool YES "$app/Contents/Info.plist"

for architecture in x86_64 arm64; do
    xcrun swiftc -target "$architecture-apple-macos26.0" -O -warnings-as-errors -parse-as-library \
        -module-cache-path "$scratch/Modules" Tests/SwiftUI.swift -o "$scratch/SwiftUI-$architecture"
done
mv "$scratch/SwiftUI-arm64" "$app/Contents/MacOS/SwiftUI"
codesign --force --sign - "$app"
bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' 60 "$@"; }

for mode in --host --render; do
    bounded "$scratch/SwiftUI-x86_64" "$mode" > "$scratch/native.log"
    status=0
    bounded "$engine" --arm-app -- "$app/Contents/MacOS/SwiftUI" "$mode" > "$scratch/translated.log" 2>&1 || status=$?
    if [ "$status" -ne 0 ]; then
        tail -n 40 "$scratch/translated.log" >&2
        exit "$status"
    fi
    grep '^PASS: SwiftUI ' "$scratch/translated.log" > "$scratch/translated-result.log"
    diff -u "$scratch/native.log" "$scratch/translated-result.log"
    cat "$scratch/native.log"
done
