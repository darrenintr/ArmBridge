#!/bin/sh
set -eu

project=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-swift.XXXXXX")
scratch=$(CDPATH= cd -- "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Swift Probe.app"
binary="$app/Contents/MacOS/SwiftProbe"
mkdir -p "$app/Contents/MacOS"

cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>SwiftProbe</string>
    <key>CFBundleIdentifier</key><string>dev.local.ArmBridge.SwiftProbe</string>
    <key>CFBundleName</key><string>Swift Probe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
EOF

xcrun swiftc -target arm64-apple-macos26.0 -O -warnings-as-errors \
    -module-cache-path "$scratch/Modules" "$project/Tests/SwiftProbe.swift" -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$project/build/bin/armbridge" install "$app" --destination "$scratch/Installed"

ulimit -c 0
status=0
"$scratch/Installed/Swift Probe.app/Contents/MacOS/ArmBridgeHost" --probe > "$scratch/run.log" 2>&1 || status=$?
cat "$scratch/run.log"
[ "$status" -eq 0 ] || exit "$status"
grep -Fqx 'PASS: Foundation bundle, URL query and UTC date' "$scratch/run.log"
grep -Fqx 'PASS: SwiftUI layout, binding and color' "$scratch/run.log"
