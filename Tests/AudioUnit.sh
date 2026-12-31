#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-audio-unit.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
engine="${ENGINE:-build/bin/hao}"
runner="$(dirname "$engine")/armbridge-run"

for arch in x86_64 arm64; do
    app="$scratch/$arch/AudioUnit.app"
    mkdir -p "$app/Contents/MacOS"
    cp Tests/Demo.plist "$app/Contents/Info.plist"
    plutil -replace CFBundleExecutable -string AudioUnit "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string AudioUnit "$app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.AudioUnit "$app/Contents/Info.plist"
    plutil -insert LSBackgroundOnly -bool true "$app/Contents/Info.plist"
    xcrun clang -target "$arch-apple-macos26.0" -O2 -Wall -Wextra -Werror \
        Tests/AudioUnit.c -framework AudioToolbox -o "$app/Contents/MacOS/AudioUnit"
    codesign --force --sign - --timestamp=none "$app"
    codesign --verify --strict "$app"
done

guest="$scratch/arm64/AudioUnit.app/Contents/MacOS/AudioUnit"
standalone="$scratch/AudioUnit"
cp "$guest" "$standalone"
codesign --force --sign - --timestamp=none "$standalone"
codesign --verify --strict "$standalone"

ulimit -c 0
result=0
probe() {
    local mode=$1 status=0
    shift
    /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' "$@" >"$scratch/$mode.log" 2>&1 || status=$?
    printf '%s exit %d\n' "$mode" "$status"
    cat "$scratch/$mode.log"
    if [[ $status -ne 0 ]] || ! grep -Fxq 'PASS: created and disposed Apple HAL Output' "$scratch/$mode.log"; then
        result=1
    fi
}

probe native-x86_64 "$scratch/x86_64/AudioUnit.app/Contents/MacOS/AudioUnit"
probe arm-app "$engine" --arm-app -- "$guest"
# The ad hoc fixture is eligible for the CLI route. Hosted apps require a Developer ID signature.
probe arm-cli "$runner" -- "$standalone"
exit "$result"
