#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "$PWD/build/observed-values.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/ObservedValues.app"
bin="$app/Contents/MacOS/ObservedValues"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string ObservedValues "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.ObservedValues "$app/Contents/Info.plist"
for arch in x86_64 arm64; do
    xcrun swiftc -target "$arch-apple-macos26.0" -O -warnings-as-errors \
        -module-cache-path "$scratch/Modules" Tests/ObservedValues.swift -o "$bin"
    codesign -fs - "$app"
    if [[ $arch == x86_64 ]]; then "$bin"; fi
done
ulimit -c 0
if (( $# == 0 )); then set -- build/bin/hao; fi
for engine; do
    printf '%s ' "$engine"
    "$engine" --arm-app -- "$bin"
done
