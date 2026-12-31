#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d "$PWD/build/xpc.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
client="$root/Client.app"
service="$client/Contents/XPCServices/TestCalculator.xpc"
mkdir -p "$client/Contents/MacOS" "$service/Contents/MacOS"
cat > "$service/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.local.ArmBridge.TestCalculator</string>
<key>CFBundleExecutable</key><string>Calculator</string>
<key>CFBundleName</key><string>Calculator</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>
</dict></plist>
PLIST
cat > "$root/sandbox.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
sed 's/Tahoe Demo/Client/g; s/dev.local.TahoeARMDemo/dev.local.ArmBridge.Client/g' Tests/Demo.plist > "$client/Contents/Info.plist"
clang -arch x86_64 -fobjc-arc -O2 -framework Foundation -DSERVICE Tests/XPC.m -o "$service/Contents/MacOS/Calculator"
codesign -fs - --entitlements "$root/sandbox.plist" "$service"
for arch in x86_64 arm64; do
    clang -target "$arch-apple-macos26" -fobjc-arc -O2 -framework Foundation Tests/XPC.m -o "$client/Contents/MacOS/Client"
    codesign -fs - "$client"
    if [[ $arch == x86_64 ]]; then
        "$client/Contents/MacOS/Client"
    else
        build/bin/armbridge install "$client" --destination "$root/Installed"
        target="$root/Installed/Client.app"
        "$target/Contents/MacOS/ArmBridgeHost"
    fi
done
clang -target arm64-apple-macos26 -fobjc-arc -O2 -framework Foundation -DSERVICE Tests/XPC.m -o "$service/Contents/MacOS/Calculator"
codesign -fs - "$service"
codesign -fs - "$client"
build/bin/armbridge install "$client" --destination "$root/ARM"
arm="$root/ARM/Client.app"
test -x "$arm/Contents/Resources/ArmBridgeOriginal/Development-Client.app/Contents/XPCServices/TestCalculator.xpc/Contents/MacOS/ArmBridgeXPC"
"$arm/Contents/MacOS/ArmBridgeHost" --translated-service
diff -r "$client" "$arm/Contents/Resources/ArmBridgeOriginal/Client.app"
# A sandbox requirement must never silently disappear from translated code.
codesign -fs - --entitlements "$root/sandbox.plist" "$service"
codesign -fs - "$client"
build/bin/armbridge install "$client" --destination "$root/RequiresSandbox"
test ! -e "$root/RequiresSandbox/Client.app/Contents/Resources/ArmBridgeOriginal/Development-Client.app"
codesign -fs - --entitlements "$root/sandbox.plist" "$client"
if build/bin/armbridge install "$client" --destination "$root/Invalid" 2>/dev/null; then exit 1; fi
test ! -e "$root/Invalid"
echo 'PASS: XPC native sandbox, translated local service, original integrity, and refusal to drop App Sandbox'
