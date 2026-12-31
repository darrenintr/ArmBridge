#!/bin/bash
set -eu
cd "$(dirname "$0")/.."

scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-keychain-ui.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
scratch=$(cd "$scratch" && pwd -P)
app="$scratch/KeychainUI.app"
binary="$app/Contents/MacOS/KeychainUI"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string KeychainUI "$app/Contents/Info.plist"
plutil -replace CFBundleName -string KeychainUI "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.KeychainUI "$app/Contents/Info.plist"
plutil -insert LSBackgroundOnly -bool true "$app/Contents/Info.plist"

xcrun clang -arch arm64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror \
    -framework Security Tests/KeychainUI.m -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

ulimit -c 0
status=0
"${ENGINE:-build/bin/hao}" --no-keychain-ui --arm-app -- "$binary" > "$scratch/run.log" 2>&1 || status=$?
cat "$scratch/run.log"
[ "$status" -eq 0 ] || exit "$status"
grep -Fqx 'PASS: Keychain interaction disabled on main thread and dispatch worker' "$scratch/run.log"

# An explicit engine override checks only that installed runtime copy.
if [[ -z "${ENGINE:-}" ]]; then
    install=(build/bin/armbridge install "$app" --destination "$scratch/out")
    outer="$scratch/out/KeychainUI.app/Contents"
    "${install[@]}" --no-keychain-ui >/dev/null
    [[ "$(plutil -extract ArmBridge.NoKeychainUI raw -o - "$outer/Info.plist")" = true ]]
    "$outer/MacOS/ArmBridgeHost"
    "${install[@]}" --automatic | grep -q '"current"'
    [[ "$(plutil -extract ArmBridge.NoKeychainUI raw -o - "$outer/Info.plist")" = true ]]
    if "${install[@]}" --automatic --default-keychain-ui >/dev/null 2>&1; then exit 1; fi

    plutil -replace CFBundleVersion -string 2 "$app/Contents/Info.plist"
    codesign --force --sign - "$app"
    "${install[@]}" > "$scratch/update.json"
    [[ "$(plutil -extract status raw -o - "$scratch/update.json")" = updated ]]
    [[ "$(plutil -extract CFBundleVersion raw -o - "$outer/Info.plist")" = 2 ]]
    [[ "$(plutil -extract ArmBridge.NoKeychainUI raw -o - "$outer/Info.plist")" = true ]]
    "$outer/MacOS/ArmBridgeHost"

    "${install[@]}" --default-keychain-ui >/dev/null
    if plutil -extract ArmBridge.NoKeychainUI raw -o - "$outer/Info.plist" >/dev/null 2>&1; then exit 1; fi
    result=0
    "$outer/MacOS/ArmBridgeHost" > "$scratch/default.log" 2>&1 || result=$?
    [[ $result -eq 1 ]]
    grep -Fqx 'FAIL: Keychain interaction enabled on main thread' "$scratch/default.log"
    grep -Fqx 'FAIL: Keychain interaction enabled on dispatch worker' "$scratch/default.log"
    echo 'PASS: installed app policy, automatic no-op, retained policy after update, explicit reset and negative control'
fi
