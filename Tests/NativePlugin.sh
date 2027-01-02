#!/bin/bash
set -eu
cd "$(dirname "$0")/.."

scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-native-plugin.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun clang -arch x86_64 -O2 -Wall -Wextra -Werror -IRuntime/src Tests/NativeGPU.c -o "$scratch/gpu-policy"
"$scratch/gpu-policy" "$scratch/gpu-policy"
app="$scratch/NativePlugin.app"
binary="$app/Contents/MacOS/NativePlugin"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string NativePlugin "$app/Contents/Info.plist"
plutil -replace CFBundleName -string NativePlugin "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.NativePlugin "$app/Contents/Info.plist"

xcrun clang -arch arm64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror \
    -framework Foundation -framework Security Tests/NativePlugin.m -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

ulimit -c 0
status=0
"${ENGINE:-build/bin/hao}" --arm-app -- "$binary" > "$scratch/run.log" 2>&1 || status=$?
cat "$scratch/run.log"
[ "$status" -eq 0 ] || exit "$status"
grep -Fqx 'PASS: Security requirement parser accepted, copied and rejected expected inputs' "$scratch/run.log"
grep -Fqx 'PASS: CFBundle returned native CoreAudio and HID factories on both opens' "$scratch/run.log"
