#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -f "$dir/check" && rmdir "$dir"' EXIT
clang -O2 -fobjc-arc Tests/IPAMetalPass.m Sources/DeviceGL.m Sources/DeviceGLMetal.m \
  -framework Foundation -framework CoreGraphics -framework OpenGL -framework Metal -framework CoreVideo -o "$dir/check"
"$dir/check"
