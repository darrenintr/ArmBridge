#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
engine=${ENGINE:-"$PWD/build/bin/hao"}
scratch=$(mktemp -d "$PWD/build/objc-messages.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
ulimit -c 0
app="$scratch/ObjCMessages.app"
guest="$app/Contents/MacOS/ObjCMessages"
mkdir -p "$app/Contents/MacOS"
mkdir -m 700 "$scratch/cache"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string ObjCMessages "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.ObjCMessages "$app/Contents/Info.plist"
flags=(-O2 -fobjc-arc -Wall -Wextra -Werror -framework Foundation Tests/ObjCMessages.m)
xcrun clang -target x86_64-apple-macos26.0 "${flags[@]}" -o "$scratch/native"
"$scratch/native"

# The selector stub ends in an indirect jump. Also exercise calls via
# the ordinary import stub, including a guest IMP and a native throw.
for mode in -fobjc-msgsend-selector-stubs -fno-objc-msgsend-selector-stubs; do
    xcrun clang -target arm64-apple-macos26.0 "$mode" "${flags[@]}" -o "$guest"
    codesign --force --sign - "$app"
    if ! HAO_CACHE="$scratch/cache" HAO_NO_AOT=1 /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' \
         "$engine" --stats --arm-app -- "$guest" > "$scratch/log" 2>&1; then
        tail -40 "$scratch/log" >&2
        exit 1
    fi
    grep '^PASS: ObjC messages' "$scratch/log"
    # At least four hundred thousand sends, with no exit per message.
    # Leave room for unrelated first-use translations and callbacks.
    awk -F'[ =]' '/^hao: blocks=/ { ok = ($3 < 100000 && $11 >= 400000) }
                  END { exit !ok }' "$scratch/log" || { grep '^hao: blocks=' "$scratch/log"; exit 1; }
done
