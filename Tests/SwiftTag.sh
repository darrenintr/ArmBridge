#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-swift-tag.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/SwiftTag.app"
binary="$app/Contents/MacOS/SwiftTag"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string SwiftTag "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.SwiftTag "$app/Contents/Info.plist"
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun clang -target arm64-apple-macos26.0 -O2 -Wall -Wextra -Werror -isysroot "$sdk" \
    Tests/SwiftTag.c -L"$sdk/usr/lib/swift" -lswiftCore -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ulimit -c 0
if ! HAO_NO_AOT=1 /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' \
    "${ENGINE:-build/bin/hao}" --stats --arm-app -- "$binary" >"$scratch/out" 2>&1 ||
   ! grep -Fx 'hao: nx faults: 0 native->guest, 0 native->trap' "$scratch/out" ||
   ! grep -Fx 'PASS: Swift enum-tag helpers called guest x3 and x4 callbacks (4 reads, 3 writes)' "$scratch/out"; then
    tail -40 "$scratch/out" >&2
    exit 1
fi
