#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ARMBRIDGE_RED_NAVI_SOURCE:?Set to a RedNavi source tree with built video dependencies}"
: "${1:?Pass a progressive video-range H.264 MP4 file}"
rn=$ARMBRIDGE_RED_NAVI_SOURCE
dir=$(mktemp -d)
trap 'rm -f "$dir/check" && rmdir "$dir"' EXIT
clang -O2 -fobjc-arc -DAB_NATIVE_VIDEO_TEST -I"$rn/RedNaviVideo" \
  -I"$rn/build/ffmpeg-video/include" -I"$rn/build/toolchain/vulkan-headers/include" \
  Tests/IPAVideo.m Sources/DeviceVideo.m Sources/DeviceVCN.c -framework Foundation \
  -framework Metal -framework AVFoundation -framework VideoToolbox -framework CoreMedia -framework CoreVideo -o "$dir/check"
for file in "$@"; do "$dir/check" "$file"; done
"$dir/check" "$1" --switch
