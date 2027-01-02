#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ -x build/bin/armbridge ]] || ./build.sh
# FSEvents can coalesce or suppress changes under the OS temporary directory.
# Use a fresh directory below this checkout for filesystem event tests.
scratch=$(mktemp -d "$PWD/build/armbridge-suite.XXXXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="$scratch/modules"
Tests/Inspect.sh
Tests/Integration.sh
Tests/Brew.sh
Tests/ZIP.sh
mkdir "$scratch/ipa-open"
clang -arch x86_64 -O2 -fobjc-arc -Wall -Wextra -Werror -Wno-unused-function -ISources \
    -framework Foundation -framework Security Tests/IPAOpener.m -o "$scratch/ipa-opener-test"
"$scratch/ipa-opener-test" "$scratch/ipa-open" "$PWD/build/bin/armbridge"
/usr/bin/python3 -I Tests/IPA.py
Tests/Route.sh
Tests/DockIcon.sh
clang -IRuntime/src -arch x86_64 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -framework AppKit \
    Tests/AppRole.m -o "$scratch/app-role"
"$scratch/app-role"
clang -arch x86_64 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -framework AppKit \
    Tests/WindowSpace.m -o "$scratch/window-space"
"$scratch/window-space"
Tests/CLI.sh
Tests/MemoryPerf.sh
Tests/ArcPerf.sh
Tests/SwiftArc.sh
Tests/SwiftTag.sh
Tests/SwiftRegisterArgs.sh
Tests/ObservedValues.sh
Tests/ReturnCache.sh
Tests/ObjCMessages.sh
Tests/JITCore.sh
clang -arch x86_64 -O2 -Wall -Wextra -Werror Tests/FunctionStarts.c -o "$scratch/function-starts"
"$scratch/function-starts"
clang -IRuntime/include -IRuntime/src -arch x86_64 -O2 -Wall -Wextra -Werror -Lbuild/bin -lhao \
    -Wl,-rpath,"$PWD/build/bin" Tests/SwiftMPEnum.c -o "$scratch/enum-records"
"$scratch/enum-records"
clang -IRuntime/include -arch x86_64 -O2 -Wall -Wextra -Werror -Lbuild/bin -lhao -lobjc \
    -Wl,-rpath,"$PWD/build/bin" Tests/CallbackMasks.c -o "$scratch/callback-masks"
echo 'void testLabelLeaf(void) {}' | clang -arch x86_64 -dynamiclib -x c - -o "$scratch/leaf.dylib"
echo 'extern void testLabelLeaf(void); void (*use)(void) = testLabelLeaf;' | \
    clang -arch x86_64 -dynamiclib -x c - -x none "$scratch/leaf.dylib" \
        -Wl,-alias,_testLabelLeaf,_NSGetSizeAndAlignment -o "$scratch/alias.dylib"
"$scratch/callback-masks" "$scratch/leaf.dylib" "$scratch/alias.dylib"
xcrun swiftc -target x86_64-apple-macos26.0 -O -warnings-as-errors -Xcc -IRuntime/include \
    -Xcc -DHAO_SWIFT_VALUE_RUNTIME -import-objc-header Runtime/src/swiftvalue/Recipe.h \
    -Lbuild/bin -lhao -Xlinker -rpath -Xlinker "$PWD/build/bin" Tests/SwiftValueTags.swift -o "$scratch/value-tags"
"$scratch/value-tags"
Tests/AOT.sh
Tests/XPC.sh
Tests/Formats.sh
Tests/NativePlugin.sh
Tests/AudioUnit.sh
Tests/KeychainUI.sh
Tests/WebView.sh
Tests/ArrayStorage.sh
Tests/GenericEnum.sh
Tests/EnumTags.sh
Tests/Strings.sh "$PWD/build/bin/hao" "$scratch"
Tests/SwiftProbe.sh
Tests/SwiftUI.sh
HAO_NO_AOT=1 COMPARE_STALLS=1 DRAIN_POOLS=1 CHECK_WINDOW=1 WORKLOAD=all COUNT=252 Tests/InteractionPerf.sh
Tests/Watch.sh "$PWD/build/bin/armbridge-watch" "$scratch"
mkdir "$scratch/dry-run"
Tools/enable.sh --dry-run --home "$scratch/dry-run"
Tools/disable.sh --dry-run --home "$scratch/dry-run"
[[ ! -e "$scratch/dry-run/Applications" && ! -e "$scratch/dry-run/Library" ]]
echo 'PASS: all local tests'
