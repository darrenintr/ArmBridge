#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "$PWD/build/bench-arc.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Arc.app"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
bin="$app/Contents/MacOS/Tahoe Demo"
for arch in x86_64 arm64; do
    clang -target "$arch-apple-macos26" -O2 -fno-builtin -Wall -Werror Tests/ArcPerf.m -framework Foundation -fno-objc-arc -o "$bin"
    codesign -fs - "$app"
    if [[ $arch == x86_64 ]]; then "$bin"; fi
done
if (( $# == 0 )); then set -- build/bin/hao; fi
for engine; do
    printf '%s ' "$engine"
    "$engine" --arm-app -- "$bin"
done
