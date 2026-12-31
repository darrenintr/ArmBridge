#!/bin/sh
set -eu

project=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-inspect.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export ARM_BRIDGE_INSPECT_TEST=blocked

demo="$project/gui2/ARM64 Demo.app"
demo_binary="$demo/Contents/MacOS/Tahoe Demo"
xcrun clang -Wall -Wextra -Werror -fobjc-arc -I "$project/Sources" \
    -framework Foundation -framework Security "$project/Tests/Inspect.m" -o "$scratch/inspect"

probe="$scratch/inspect"
arm_preflight=skip
if [ "$(uname -m)" = x86_64 ] && [ "$(sw_vers -productVersion | cut -d . -f 1)" = 26 ] &&
    [ "$(sysctl -in sysctl.proc_translated)" != 1 ]; then
    arm_preflight=''
fi

"$probe" "$demo" hao arm64 '' "$arm_preflight"

native="$scratch/Native.app"
ditto "$demo" "$native"
printf '%s\n' 'int main(void) { return 0; }' > "$scratch/native.c"
xcrun clang -arch x86_64 "$scratch/native.c" -o "$native/Contents/MacOS/Tahoe Demo"
"$probe" "$native" native x86_64 '' ''

universal="$scratch/Universal.app"
ditto "$demo" "$universal"
xcrun lipo -create "$native/Contents/MacOS/Tahoe Demo" "$demo_binary" -output "$universal/Contents/MacOS/Tahoe Demo"
"$probe" "$universal" native Universal '' ''

wide="$scratch/Wide.app"
ditto "$demo" "$wide"
xcrun lipo -create -fat64 "$native/Contents/MacOS/Tahoe Demo" "$demo_binary" -output "$wide/Contents/MacOS/Tahoe Demo"
"$probe" "$wide" native Universal '' ''

invalid="$scratch/Invalid.app"
ditto "$demo" "$invalid"
printf '%s' 'this is not Mach-O' > "$invalid/Contents/MacOS/Tahoe Demo"
"$probe" "$invalid" unsupported '' 'Mach-O' 'Mach-O'

wrong_platform="$scratch/Wrong Platform.app"
ditto "$demo" "$wrong_platform"
xcrun vtool -set-build-version ios 15.0 26.0 -replace -output "$wrong_platform/Contents/MacOS/Tahoe Demo" "$demo_binary"
"$probe" "$wrong_platform" unsupported arm64 '只支援 macOS' '只支援 macOS'

high_minimum="$scratch/High Minimum.app"
ditto "$demo" "$high_minimum"
/usr/libexec/PlistBuddy -c 'Set :LSMinimumSystemVersion 99.0' "$high_minimum/Contents/Info.plist"
"$probe" "$high_minimum" unsupported arm64 'macOS 99.0' 'macOS 99.0'

symlink_binary="$scratch/Symlink Binary.app"
ditto "$demo" "$symlink_binary"
rm "$symlink_binary/Contents/MacOS/Tahoe Demo"
ln -s "$demo_binary" "$symlink_binary/Contents/MacOS/Tahoe Demo"
"$probe" "$symlink_binary" unsupported '' '符號連結' '符號連結'

symlink_contents="$scratch/Symlink Contents.app"
mkdir "$symlink_contents"
ln -s "$demo/Contents" "$symlink_contents/Contents"
"$probe" "$symlink_contents" unsupported '' 'Contents 目錄' 'Contents 目錄'

symlink_plist="$scratch/Symlink Plist.app"
ditto "$demo" "$symlink_plist"
rm "$symlink_plist/Contents/Info.plist"
ln -s "$demo/Contents/Info.plist" "$symlink_plist/Contents/Info.plist"
"$probe" "$symlink_plist" unsupported '' 'Info.plist' 'Info.plist'

invalid_path="$scratch/Invalid Path.app"
ditto "$demo" "$invalid_path"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable ../../Outside' "$invalid_path/Contents/Info.plist"
"$probe" "$invalid_path" unsupported '' 'CFBundleExecutable' 'CFBundleExecutable'

outer="$scratch/Wrapper.app/Contents"
mkdir -p "$outer/Resources/ArmBridgeOriginal" "$outer/Helpers"
ditto "$demo" "$outer/Helpers/Helper.app"
"$probe" "$outer/Helpers/Helper.app" unsupported '' '最外層' '最外層'
ditto "$demo" "$outer/Resources/ArmBridgeOriginal/Original.app"
"$probe" "$outer/Resources/ArmBridgeOriginal/Original.app" hao arm64 '' "$arm_preflight"

stale="$scratch/Stale.app"
ditto "$demo" "$stale"
"$probe" "$stale" hao arm64 '' changed

if [ -z "$arm_preflight" ]; then
    unsigned="$scratch/Unsigned.app"
    ditto "$demo" "$unsigned"
    codesign --remove-signature "$unsigned/Contents/MacOS/Tahoe Demo"
    "$probe" "$unsigned" hao arm64 '' '簽署驗證失敗'

    tampered="$scratch/Tampered.app"
    ditto "$demo" "$tampered"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleName Tampered' "$tampered/Contents/Info.plist"
    "$probe" "$tampered" hao arm64 '' '簽署驗證失敗'

    if spctl --status 2>&1 | grep -q '^assessments enabled$'; then
        quarantined="$scratch/Quarantined.app"
        ditto "$demo" "$quarantined"
        xattr -w com.apple.quarantine '0081;00000000;ArmBridgeTest;' "$quarantined"
        "$probe" "$quarantined" hao arm64 '' 'macOS 未核准'
    fi
fi

if [ "$#" -gt 0 ]; then
    "$probe" "$1" hao arm64 '' "$arm_preflight"
fi
