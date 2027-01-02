#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-swift-arc.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
ulimit -c 0
xcrun clang -arch x86_64 -O2 -IRuntime/include -Wall -Wextra -Werror -Wno-unused-parameter \
    -Wl,-dead_strip Tests/SwiftArcDecode.c -o "$scratch/decode"
"$scratch/decode"
app="$scratch/SwiftArc.app"
binary="$app/Contents/MacOS/SwiftArc"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SwiftArc "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.SwiftArc "$app/Contents/Info.plist"
xcrun clang -target arm64-apple-macos26.0 -c Tests/SwiftArc.s -o "$scratch/SwiftArc.o"
xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors -module-cache-path "$scratch/Modules" \
    Tests/SwiftArc.swift "$scratch/SwiftArc.o" -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
for disabled in 0 1; do
    # 32 batches of five BridgeObject aggregates. The sixth has the same
    # shape as One, but calls swift_retain and must stay on the guest path.
    expected=160
    if [[ $disabled == 1 ]]; then expected=0; fi
    if ! HAO_NO_LEAF=$disabled HAO_NO_AOT=1 /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' \
        "${ENGINE:-build/bin/hao}" --stats --arm-app -- "$binary" >"$scratch/out" 2>&1 ||
       ! grep -Fx "hao-swift-arc: copy=$expected destroy=$expected" "$scratch/out" ||
       ! grep -E '^hao-swift-objects: observed=[1-9][0-9]* prepared=[1-9][0-9]* .* dropped=0$' "$scratch/out" ||
       ! grep -Fx 'PASS: Swift value witnesses copy live fields and release owned elements once' "$scratch/out" ||
       ! grep -Fx 'PASS: Swift retain/release preserve closure deinit and BridgeObject spare bits' "$scratch/out"; then
        tail -40 "$scratch/out" >&2
        exit 1
    fi
done
