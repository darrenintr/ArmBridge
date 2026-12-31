#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "$PWD/build/perf.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Benchmark.app"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string UIBenchmark "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.UIBenchmark "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
    xcrun swiftc -O -parse-as-library -target "$arch-apple-macos26.0" Tests/UIBenchmark.swift -o "$scratch/$arch"
done
binary="$app/Contents/MacOS/UIBenchmark"
mv "$scratch/arm64" "$binary"
codesign -fs - "$app"
ulimit -c 0
count=${COUNT:-500}
"$scratch/x86_64" "$count"
if (( $# == 0 )); then set -- build/bin/hao; fi
for engine; do
    printf '%s ' "$engine"
    "$engine" --arm-app -- "$binary" "$count"
done
