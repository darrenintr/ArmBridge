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
for name in armbridge armbridge-watch ArmBridgeHost; do
  codesign --force --sign - --timestamp=none "build/bin/$name"
done
for binary in build/bin/{armbridge,armbridge-watch,ArmBridgeHost,hao,*.dylib}; do
  codesign --verify --strict "$binary"
done
echo "Ready: $PWD/build/bin/armbridge"
