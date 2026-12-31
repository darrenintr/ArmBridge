#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/fpsframes
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.2 \
    -framework AppKit -framework CoreGraphics -framework CoreMedia \
    -framework CoreVideo -framework ScreenCaptureKit \
    Tests/WindowFrames.m -o build/fpsframes/window-frames
if [[ $# -gt 0 ]]; then
    exec build/fpsframes/window-frames "$@"
fi
