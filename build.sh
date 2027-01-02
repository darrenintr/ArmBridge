#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -sm)" == 'Darwin x86_64' && "$(sw_vers -productVersion)" == 26.* ]] || {
  echo 'Requires Intel macOS 26 and Xcode command line tools.' >&2
  exit 1
}
b=build/macos-26.0
mkdir -p build/bin
export CLANG_MODULE_CACHE_PATH="$PWD/build/modules" SWIFT_MODULECACHE_PATH="$PWD/build/modules"
make -j4 -C Runtime "B=$b" "$b/hao" "$b/libhao_swift_compat.dylib"
for bin in hao libhao.dylib libhao_identity.dylib libhao_swift_compat.dylib; do
  cp "Runtime/$b/$bin" "build/bin/$bin.new"
  codesign --force --sign - --timestamp=none "build/bin/$bin.new"
  mv -f "build/bin/$bin.new" "build/bin/$bin"
done
cp Runtime/LICENSE build/bin/HAO-LICENSE.txt
cp Runtime/NOTICE.md build/bin/HAO-NOTICE.md
flags=(-target x86_64-apple-macos26.0 -O2 -fobjc-arc -Wall -Wextra -Wno-unused-function -framework Foundation -framework Security)
clang "${flags[@]}" Sources/Install.m -o build/bin/armbridge
clang "${flags[@]}" -framework CoreServices Sources/Watch.m -o build/bin/armbridge-watch
clang "${flags[@]}" -framework AppKit Sources/Host.m -o build/bin/ArmBridgeHost
clang "${flags[@]}" Sources/CLI.m -o build/bin/armbridge-run
clang "${flags[@]}" Sources/XPCMain.m -o build/bin/ArmBridgeXPC
# LaunchServices must launch a Catalyst executable directly to create the
# UIKit scene. Link the same Intel HAO runtime used by Mac guests.
sdk=$(xcrun --sdk macosx --show-sdk-path)
catalyst=x86_64-apple-ios18.0-macabi
xcrun swiftc -target "$catalyst" -sdk "$sdk" -parse-as-library -O -enable-library-evolution \
  -module-name MarketplaceKit -emit-object Sources/AppDistributor.swift -o build/AppDistributor.o
xcrun swiftc -target "$catalyst" -sdk "$sdk" -parse-as-library -O -enable-library-evolution \
  -module-name ActivityKit -emit-object Sources/LocalActivities.swift -o build/LocalActivities.o
video=()
if [[ -n "${ARMBRIDGE_RED_NAVI_SOURCE:-}" ]]; then
  rn="$ARMBRIDGE_RED_NAVI_SOURCE"
  clang -target "$catalyst" -isysroot "$sdk" -O2 -fvisibility=hidden \
    -I"$rn/RedNaviVideo" -I"$rn/build/ffmpeg-video/include" -I"$rn/build/toolchain/vulkan-headers/include" \
    -c Sources/DeviceVCN.c -o build/DeviceVCN.o
  video=(build/DeviceVCN.o Sources/DeviceVideo.m -framework VideoToolbox -framework CoreMedia)
fi
clang -target "$catalyst" -isysroot "$sdk" -O2 -fobjc-arc -Wall -Wextra -Wno-unused-function \
  -F"$sdk/System/iOSSupport/System/Library/Frameworks" -L"$sdk/System/iOSSupport/usr/lib" \
  -L"$sdk/usr/lib/swift" -framework Foundation -framework Security -framework UIKit \
  -framework Metal -framework OpenGL -framework CoreVideo -framework CoreFoundation -framework CoreGraphics -framework QuartzCore \
  Sources/IPAHost.m Sources/DeviceGL.m Sources/DeviceGLMetal.m Sources/DeviceGLExtensions.S Sources/DeviceGLFixed.c Sources/DeviceGLView.m \
  ${video[@]+"${video[@]}"} build/AppDistributor.o build/LocalActivities.o -Lbuild/bin -lhao -lhao_identity \
  -Wl,-rpath,@executable_path/../Helpers -Wl,-export_dynamic -o build/bin/ArmBridgeIPA
cp Tools/unpack.py build/bin/unpack.py
for name in armbridge armbridge-watch armbridge-run ArmBridgeHost ArmBridgeIPA ArmBridgeXPC; do
  codesign --force --sign - --timestamp=none "build/bin/$name"
done
for binary in build/bin/{armbridge,armbridge-watch,armbridge-run,ArmBridgeHost,ArmBridgeIPA,ArmBridgeXPC,hao,*.dylib}; do
  codesign --verify --strict "$binary"
done
service=build/ArmBridge.service
mkdir -p "$service/Contents/MacOS"
cp Sources/FinderService.plist "$service/Contents/Info.plist"
clang "${flags[@]}" -framework AppKit Sources/FinderService.m -o "$service/Contents/MacOS/ArmBridgeService"
codesign --force --sign - --timestamp=none "$service"
codesign --verify --strict --deep "$service"
./Tools/build-ipa-opener.sh
echo "Ready: $PWD/build/bin/armbridge"
