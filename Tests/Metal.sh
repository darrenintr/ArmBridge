#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
engine=${ENGINE:-build/bin/hao}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-metal.XXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
ulimit -c 0

app="$scratch/Metal Probe.app"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Metal "$app/Contents/Info.plist"
plutil -replace CFBundleName -string 'Metal Probe' "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.Metal "$app/Contents/Info.plist"
plutil -insert LSBackgroundOnly -bool YES "$app/Contents/Info.plist"

xcrun metal -mmacosx-version-min=26.0 -c Tests/Metal.metal -o "$scratch/Shaders.air"
xcrun metallib "$scratch/Shaders.air" -o "$scratch/Shaders.metallib"
for architecture in x86_64 arm64; do
    xcrun clang -arch "$architecture" -mmacosx-version-min=26.0 -O2 -fobjc-arc \
        -Wall -Wextra -Werror -framework Foundation -framework Metal -framework IOKit Tests/Metal.m \
        -o "$scratch/Metal-$architecture"
done
mv "$scratch/Metal-arm64" "$app/Contents/MacOS/Metal"
codesign --force --sign - "$app"
bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' 60 "$@"; }

shaders="$scratch/Shaders.metallib"
status=0
if [ -n "${REDNAVI_OFFSCREEN_BUNDLE:-}" ]; then
    codesign --verify --strict "$REDNAVI_OFFSCREEN_BUNDLE"
    lib_dir=$(cd "$(dirname "$engine")" && pwd -P)
    xcrun clang -arch x86_64 -mmacosx-version-min=26.0 -O2 -fobjc-arc -DMETAL_HOST \
        -Wall -Wextra -Werror -framework Foundation -framework Metal -framework IOKit \
        -L"$lib_dir" -Wl,-rpath,"$lib_dir" -lhao -lhao_identity \
        Tests/MetalHost.m Tests/Metal.m -o "$scratch/MetalHost"
    codesign --force --sign - "$scratch/MetalHost"
    bounded "$scratch/MetalHost" --native "$shaders" "$REDNAVI_OFFSCREEN_BUNDLE" > "$scratch/native.log"
    bounded "$scratch/MetalHost" --arm-app -- "$app/Contents/MacOS/Metal" "$shaders" \
        --rednavi-offscreen "$REDNAVI_OFFSCREEN_BUNDLE" > "$scratch/translated.log" 2>&1 || status=$?
else
    bounded "$scratch/Metal-x86_64" "$shaders" > "$scratch/native.log"
    bounded "$engine" --arm-app -- "$app/Contents/MacOS/Metal" "$shaders" \
        > "$scratch/translated.log" 2>&1 || status=$?
fi
if [ "$status" -ne 0 ]; then
    tail -n 40 "$scratch/translated.log" >&2
    exit "$status"
fi
grep '^PASS: Metal ' "$scratch/translated.log" > "$scratch/translated-result.log"
diff -u "$scratch/native.log" "$scratch/translated-result.log"
cat "$scratch/native.log"

# A SwiftUI editor may overlap discovery with startup. Exercise both
# scheduling choices against the same native device and reference pixels.
if [ -z "${REDNAVI_OFFSCREEN_BUNDLE:-}" ]; then
    printf '%s\n' '#include <objc/objc.h>' 'int metalProbe(const char *, BOOL, BOOL);' > "$scratch/Probe.h"
    xcrun clang -arch arm64 -mmacosx-version-min=26.0 -O2 -fobjc-arc -DMETAL_HOST \
        -Wall -Wextra -Werror -c Tests/Metal.m -o "$scratch/Metal.o"
    xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors -parse-as-library \
        -module-cache-path "$scratch/Modules" -import-objc-header "$scratch/Probe.h" \
        -framework Metal -framework IOKit Tests/MetalEditor.swift "$scratch/Metal.o" \
        -o "$app/Contents/MacOS/Metal"
    codesign --force --sign - "$app"
    for disabled in 1 0; do
        if ! bounded env HAO_NO_UI_PREFETCH="$disabled" HAO_NO_AOT=1 "$engine" --arm-app -- \
            "$app/Contents/MacOS/Metal" "$shaders" > "$scratch/editor.log" 2>&1; then
            tail -n 20 "$scratch/editor.log" >&2
            exit 1
        fi
        grep '^PASS: Metal ' "$scratch/editor.log" > "$scratch/editor-result.log"
        diff -u "$scratch/native.log" "$scratch/editor-result.log"
    done
    echo 'PASS: SwiftUI editor with and without device prefetch matches native Metal'
fi

# Use the real Catalyst launcher and an iPhoneOS shader library. A successful
# open alone says nothing about device discovery or guest command submission.
[ -z "${REDNAVI_OFFSCREEN_BUNDLE:-}" ] || exit 0
cli=$(dirname "$engine")/armbridge
if ! sdk=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null) || [ ! -x "$cli" ]; then
    echo 'SKIP: Metal IPA requires the iPhoneOS SDK and an adjacent armbridge installer'
    exit 0
fi
ios="$scratch/Payload/MetalIPA.app"
mkdir -p "$ios"
xcrun --sdk iphoneos metal -mios-version-min=18.0 -c Tests/Metal.metal -o "$scratch/iOS.air"
xcrun --sdk iphoneos metallib "$scratch/iOS.air" -o "$ios/Shaders.metallib"
xcrun clang -target arm64-apple-ios18.0 -isysroot "$sdk" -O2 -fobjc-arc \
    -Wall -Wextra -Werror -framework Foundation -framework Metal Tests/Metal.m -o "$ios/MetalIPA"
/usr/bin/python3 -I - "$ios/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump(dict(CFBundleExecutable="MetalIPA", CFBundleIdentifier="dev.local.ArmBridge.MetalIPA",
                       CFBundlePackageType="APPL", CFBundleVersion="1", MinimumOSVersion="18.0",
                       CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[1, 2]), f)
PY
(cd "$scratch" && /usr/bin/zip -qr Metal.ipa Payload)
"$cli" install "$scratch/Metal.ipa" --destination "$scratch/installed"
bounded /usr/bin/open -W -n -g --stdout "$scratch/ios.log" --stderr "$scratch/ios.err" \
    "$scratch/installed/MetalIPA.app" || status=$?
if [ "$status" -ne 0 ] || ! grep '^PASS: Metal ' "$scratch/ios.log" > "$scratch/ios-result.log"; then
    tail -n 40 "$scratch/ios.err" >&2
    exit 1
fi
diff -u "$scratch/native.log" "$scratch/ios-result.log"
echo 'PASS: ARM64 IPA Metal output matches native'
