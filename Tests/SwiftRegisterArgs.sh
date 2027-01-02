#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-register-args.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/SwiftRegisterArgs.app"
binary="$app/Contents/MacOS/SwiftRegisterArgs"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SwiftRegisterArgs "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.SwiftRegisterArgs "$app/Contents/Info.plist"
xcrun clang -target arm64-apple-macos26.0 -c Tests/SwiftRegisterArgs.s -o "$scratch/RegisterArgs.o"
xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors -module-cache-path "$scratch/Modules" \
    Tests/SwiftRegisterArgs.swift "$scratch/RegisterArgs.o" -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ulimit -c 0
if ! HAO_NO_AOT=1 /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' \
    "${ENGINE:-build/bin/hao}" --stats --arm-app -- "$binary" >"$scratch/out" 2>&1; then
    tail -40 "$scratch/out" >&2
    exit 1
fi
# Each of the 14 objects per iteration gets an entry on initialization and
# again on mutation. The closures can also run in guest code, so require the
# preparations as well as the closure results.
if ! grep -E '^hao-swift-objects: observed=[0-9]+ prepared=2800 .* dropped=0$' "$scratch/out" ||
   ! grep -E '^hao-swift-fast: .* word_calls=[1-9][0-9]*$' "$scratch/out" ||
   ! grep -Fx 'PASS: Swift closure object arguments in x0-x7 and x20 across scalar words and mutation' "$scratch/out"; then
    tail -40 "$scratch/out" >&2
    exit 1
fi
