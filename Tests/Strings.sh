#!/bin/sh
set -eu

mode=${3-all}
case "$#:$mode" in
    2:all|3:all|3:string-only|3:stream-only) ;;
    *)
        echo 'Usage: Tests/Strings.sh /path/to/hao /path/to/scratch-directory [all|string-only|stream-only]' >&2
        exit 64
        ;;
esac

test_directory=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
mkdir -p "$2"
scratch_root=$(CDPATH= cd -- "$2" && pwd)
scratch=$(mktemp -d "$scratch_root/strings.XXXXXX")
app="$scratch/Strings.app"
binary="$app/Contents/MacOS/Strings"
mkdir -p "$app/Contents/MacOS"

cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Strings</string>
    <key>CFBundleIdentifier</key><string>dev.local.ArmBridge.Strings</string>
    <key>CFBundleName</key><string>Strings</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
EOF

xcrun clang++ -arch arm64 -mmacosx-version-min=26.0 -std=c++17 -stdlib=libc++ -O2 \
    -Wall -Wextra -Werror "$test_directory/Strings.cpp" -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Running %s with signed ARM64 fixture %s\n' "$mode" "$app"
status=0
"$1" --arm-app -- "$binary" "$mode" > "$scratch/run.log" 2>&1 || status=$?
cat "$scratch/run.log"
[ "$status" -eq 0 ] || exit "$status"

if [ "$mode" != stream-only ]; then
    grep -Fqx 'PASS: std::string' "$scratch/run.log"
fi
if [ "$mode" != string-only ]; then
    grep -Fqx 'PASS: std::ostringstream' "$scratch/run.log"
    grep -Fqx 'PASS: std::stringstream output and readback' "$scratch/run.log"
fi
