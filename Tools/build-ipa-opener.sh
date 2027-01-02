#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/ArmBridge.app
mkdir -p "$app/Contents/MacOS"
cp Sources/IPAOpener.plist "$app/Contents/Info.plist"
clang -target x86_64-apple-macos26.0 -O2 -fobjc-arc -Wall -Wextra -Wno-unused-function \
    -framework AppKit -framework UniformTypeIdentifiers -framework Security -framework CoreGraphics \
    Sources/IPAOpener.m -o "$app/Contents/MacOS/ArmBridge"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep "$app"
