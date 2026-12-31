#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-webview.XXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
app="$scratch/WebView.app"
binary="$app/Contents/MacOS/WebView"
mkdir -p "$app/Contents/MacOS" "$scratch/home"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string WebView "$app/Contents/Info.plist"
plutil -replace CFBundleName -string WebView "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.WebView "$app/Contents/Info.plist"
xcrun clang -arch arm64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror \
    -framework AppKit -framework WebKit Tests/WebView.m -o "$binary"
codesign --force --sign - "$app"
ulimit -c 0
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" "${ENGINE:-build/bin/hao}" --arm-app -- "$binary" > "$scratch/run.log" 2>&1 || { tail -n 20 "$scratch/run.log"; exit 1; }
grep -Fqx 'PASS: ephemeral WebKit DOM and completion callback' "$scratch/run.log"
echo 'PASS: ephemeral WebKit DOM and completion callback'
