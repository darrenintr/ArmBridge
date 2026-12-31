#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 ]]; then
    echo 'Usage: bash Tests/Integration.sh [temporary-parent-directory]' >&2
    exit 64
fi

project=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tool="$project/build/bin/armbridge"
fixture="$project/gui2/ARM64 Demo.app"
if [[ ! -x "$tool" ]]; then
    echo "Missing built installer: $tool" >&2
    exit 69
fi

parent=${1:-${TMPDIR:-/tmp}}
mkdir -p "$parent"
scratch=$(mktemp -d "$parent/armbridge-integration.XXXXXXXX")
scratch=$(CDPATH= cd -- "$scratch" && pwd)
trap 'rm -rf -- "$scratch"' EXIT

mkdir "$scratch/Home" "$scratch/Tmp"
export HOME="$scratch/Home"
export TMPDIR="$scratch/Tmp/"
export CFFIXED_USER_HOME="$HOME"
cd "$scratch"

stdout="$scratch/command.stdout"
stderr="$scratch/command.stderr"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    [[ ! -s "$stdout" ]] || cat "$stdout" >&2
    [[ ! -s "$stderr" ]] || cat "$stderr" >&2
    exit 1
}

expect_exit() {
    local expected=$1 status=0
    shift
    "$@" >"$stdout" 2>"$stderr" || status=$?
    [[ $status -eq $expected ]] || fail "$* returned $status (expected $expected)"
}

expect_field() {
    local field=$1 expected=$2 actual
    actual=$(/usr/bin/plutil -extract "$field" raw -o - "$stdout") ||
        fail "missing JSON field $field"
    [[ $actual == "$expected" ]] || fail "$field is $actual (expected $expected)"
}

install() {
    local source=$1 destination=$2 expected=$3
    expect_exit 0 "$tool" install "$source" --destination "$destination"
    expect_field status "$expected"
    local reported
    reported=$(/usr/bin/plutil -extract app raw -o - "$stdout")
    [[ "$reported" -ef "$destination/ARM64 Demo.app" ]] || fail "unexpected installed path: $reported"
}

probe() {
    local app=$1
    expect_exit 0 "$app/Contents/MacOS/ArmBridgeHost" --probe
    [[ $(cat "$stdout") == 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' ]] ||
        fail "installed demo returned an unexpected result"
}

expect_exit 0 "$tool" inspect "$fixture"
expect_field architecture arm64
expect_field route hao
expect_field bundleID dev.local.TahoeARMDemo

expect_exit 0 "$project/build/bin/hao" --arm-app --check-only -- "$fixture/Contents/MacOS/Tahoe Demo" --probe
[[ ! -s "$stdout" ]] || fail 'preflight executed guest code'

direct="$scratch/From App"
install "$fixture" "$direct" installed
app="$direct/ARM64 Demo.app"
payload="$app/Contents/Resources/ArmBridgeOriginal/ARM64 Demo.app"
identity=$(/usr/bin/stat -f '%d:%i' "$app")
install "$fixture" "$direct" current
[[ $(/usr/bin/stat -f '%d:%i' "$app") == "$identity" ]] || fail "current replaced the installed wrapper"
/usr/bin/codesign --verify --strict --deep "$app"
diff -r "$fixture" "$payload"
probe "$app"
expect_exit 0 "$project/Tools/accessibility.sh" "$app"
grep -F "$app" "$stdout" >/dev/null || fail 'missing verified outer path'
grep -F "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" "$stdout" >/dev/null || fail 'missing wrapper ID'
expect_exit 65 "$project/Tools/accessibility.sh" "$payload"
expect_exit 65 "$project/Tools/accessibility.sh" "$fixture"
echo 'PASS: accessibility helper identifies the outer app and rejects both originals'
echo 'PASS: direct installation, idempotent reinstall, intact payload, and headless probe'

image_contents="$scratch/Image Contents"
mkdir "$image_contents"
/usr/bin/ditto "$fixture" "$image_contents/ARM64 Demo.app"
ln -s /Applications "$image_contents/Applications"
ln -s "$fixture" "$image_contents/Ignored.app"
image="$scratch/ARM64 Demo.dmg"
/usr/bin/hdiutil create -quiet -fs HFS+ -format UDRO -volname 'ArmBridge Integration' \
    -srcfolder "$image_contents" "$image"
expect_exit 0 "$tool" inspect "$image"
expect_field route hao
expect_field bundleID dev.local.TahoeARMDemo

expect_exit 65 "$tool" install "$image" --expect-app Other.app --destination "$scratch/Unexpected"
expect_exit 64 "$tool" install "$image" --expect-app ../Other.app --destination "$scratch/Unexpected"
[[ ! -e "$scratch/Unexpected" ]] || fail 'unexpected app created a destination'
expect_exit 65 "$tool" install "$fixture" --downloaded --expect-app 'ARM64 Demo.app' --destination "$scratch/Download"
[[ ! -e "$scratch/Download" ]] || fail 'ad hoc local fixture accepted as a verified download'
echo 'PASS: expected bundle name and mandatory macOS assessment for downloads'

from_image="$scratch/From Image"
install "$image" "$from_image" installed
image_app="$from_image/ARM64 Demo.app"
image_identity=$(/usr/bin/stat -f '%d:%i' "$image_app")
install "$image" "$from_image" current
[[ $(/usr/bin/stat -f '%d:%i' "$image_app") == "$image_identity" ]] ||
    fail "current replaced the wrapper installed from DMG"
install "$fixture" "$from_image" current
probe "$image_app"

/usr/bin/ditto "$fixture" "$image_contents/Second.app"
ambiguous="$scratch/Ambiguous.dmg"
/usr/bin/hdiutil create -quiet -fs HFS+ -format UDRO -volname 'ArmBridge Ambiguous' \
    -srcfolder "$image_contents" "$ambiguous"
expect_exit 65 "$tool" install "$ambiguous" --destination "$scratch/Ambiguous Destination"
[[ ! -e "$scratch/Ambiguous Destination" ]] || fail 'ambiguous image created a destination'
echo 'PASS: DMG installation, idempotence across sources, symlink filtering, and ambiguity rejection'

foreign="$scratch/Foreign"
foreign_app="$foreign/ARM64 Demo.app"
mkdir "$foreign"
/usr/bin/ditto "$fixture" "$foreign_app"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.local.ArmBridge.OtherApp' \
    "$foreign_app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$foreign_app" 2>/dev/null
foreign_identity=$(/usr/bin/stat -f '%d:%i' "$foreign_app")
expect_exit 73 "$tool" install "$fixture" --destination "$foreign"
[[ $(/usr/bin/stat -f '%d:%i' "$foreign_app") == "$foreign_identity" ]] ||
    fail 'installer replaced a same-name app'
foreign_id=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$foreign_app/Contents/Info.plist")
[[ $foreign_id == dev.local.ArmBridge.OtherApp ]] || fail 'installer modified the other app'
/usr/bin/codesign --verify --strict --deep "$foreign_app"

linked="$scratch/Linked Destination Entry"
mkdir "$linked"
ln -s "$foreign_app" "$linked/ARM64 Demo.app"
expect_exit 73 "$tool" install "$fixture" --destination "$linked"
[[ $(readlink "$linked/ARM64 Demo.app") == "$foreign_app" ]] ||
    fail 'installer replaced the symlink'
/usr/bin/codesign --verify --strict --deep "$foreign_app"

mkdir "$scratch/Real Destination"
ln -s "$scratch/Real Destination" "$scratch/Destination Alias"
expect_exit 73 "$tool" install "$fixture" --destination "$scratch/Destination Alias"
[[ ! -e "$scratch/Real Destination/ARM64 Demo.app" ]] ||
    fail 'installer wrote through a destination-directory symlink'
echo 'PASS: same-name app and destination symlinks preserved'

changed="$scratch/Changed.app"
ditto "$app" "$changed"
library="$changed/Contents/Helpers/libhao_swift_compat.dylib"
cp "$project/build/bin/libhao_identity.dylib" "$library"
codesign --verify --strict "$library"
expect_exit 69 "$changed/Contents/MacOS/ArmBridgeHost" --probe
[[ ! -s "$stdout" && -s "$stderr" ]] || fail 'changed runtime was not refused before launch'
echo 'PASS: preflight without execution and rejection of substituted runtime library'

/usr/libexec/PlistBuddy -c 'Set :CFBundleName Modified' "$payload/Contents/Info.plist"
expect_exit 65 "$project/Tools/accessibility.sh" "$app"
expect_exit 69 "$app/Contents/MacOS/ArmBridgeHost" --probe
[[ ! -s "$stdout" && -s "$stderr" ]] || fail 'modified payload was not refused before the demo ran'

image_payload="$image_app/Contents/Resources/ArmBridgeOriginal/ARM64 Demo.app"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Re-signed' "$image_payload/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$image_payload" 2>/dev/null
/usr/bin/codesign --verify --strict --deep "$image_payload"
expect_exit 69 "$image_app/Contents/MacOS/ArmBridgeHost" --probe
[[ ! -s "$stdout" && -s "$stderr" ]] || fail 're-signed payload was not refused before the demo ran'
/usr/bin/codesign --verify --strict --deep "$fixture"
echo 'PASS: modified and re-signed payloads refused'
