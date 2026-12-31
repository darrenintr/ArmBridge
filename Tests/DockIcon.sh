#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

tools=${TOOLS_DIR:-"$PWD/build/bin"}
if [[ ! -x "$tools/armbridge" ]]; then
    printf 'Missing installer in %s\n' "$tools" >&2
    exit 69
fi
mkdir -p build/icon-test
scratch=$(mktemp -d "$PWD/build/icon-test/run.XXXXXXXX")
if [[ ${KEEP_BUILD:-0} == 1 ]]; then
    printf 'Fixtures and logs %s\n' "$scratch"
else
    trap 'rm -rf "$scratch"' EXIT
fi
mkdir "$scratch/Installed" "$scratch/Preferences" "$scratch/Cache"
ulimit -c 0

icon=/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/Actions.icns
xcrun clang -target arm64-apple-macos26.0 -O2 -fobjc-arc -Wall -Wextra -Werror \
    -framework AppKit -framework CoreGraphics Tests/DockIcon.m -o "$scratch/DockIcon"

for mode in artwork fallback; do
    name="Dock Icon $mode ${scratch##*.}"
    app="$scratch/$name.app"
    wrapper="$scratch/Installed/$name.app"
    mkdir -p "$app/Contents/"{MacOS,Resources}
    cp "$scratch/DockIcon" "$app/Contents/MacOS/DockIcon"
    cp Tests/Demo.plist "$app/Contents/Info.plist"
    plutil -replace CFBundleExecutable -string DockIcon "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "dev.local.ArmBridge.DockIcon.$mode.${scratch##*.}" "$app/Contents/Info.plist"
    plutil -insert LSUIElement -bool YES "$app/Contents/Info.plist"
    if [[ $mode == artwork ]]; then
        cp "$icon" "$app/Contents/Resources/Actions.icns"
        plutil -insert CFBundleIconFile -string Actions.icns "$app/Contents/Info.plist"
    fi

    codesign --force --sign - --timestamp=none "$app"
    CFFIXED_USER_HOME="$scratch/Preferences" "$tools/armbridge" install "$app" --destination "$scratch/Installed" > "$scratch/$mode.install.log"
    codesign --verify --strict --deep "$wrapper"
    test "$(lipo -archs "$wrapper/Contents/MacOS/ArmBridgeHost")" = x86_64
    if [[ $mode == artwork ]]; then
        cmp "$icon" "$wrapper/Contents/Resources/Icon.icns"
    else
        test ! -e "$wrapper/Contents/Resources/Icon.icns"
    fi
    guest="$wrapper/Contents/Resources/ArmBridgeOriginal/$name.app/Contents/MacOS/DockIcon"
    log="$scratch/$mode.log"
    # Run the installed engine in place so it sees the wrapper, without warming an AOT cache.
    status=0
    CFFIXED_USER_HOME="$scratch/Preferences" HAO_CACHE="$scratch/Cache" \
        /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' 15 \
        "$wrapper/Contents/Helpers/hao" --arm-app -- "$guest" "$mode" "$wrapper" > "$log" 2>&1 || status=$?
    cat "$log"
    test "$status" -eq 0
    grep -Fqx "PASS: $mode wrapper artwork replaced the placeholder; app remained inactive" "$log"
done
