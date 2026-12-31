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
Tests/Route.sh
Tests/DockIcon.sh
Tests/CLI.sh
Tests/MemoryPerf.sh
Tests/ArcPerf.sh
Tests/SwiftArc.sh
Tests/SwiftTag.sh
Tests/SwiftRegisterArgs.sh
Tests/ObservedValues.sh
Tests/ReturnCache.sh
clang -IRuntime/include -arch x86_64 -O2 -Wall -Wextra -Werror -Lbuild/bin -lhao -lobjc \
    -Wl,-rpath,"$PWD/build/bin" Tests/CallbackMasks.c -o "$scratch/callback-masks"
"$scratch/callback-masks"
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
Tests/Watch.sh "$PWD/build/bin/armbridge-watch" "$scratch"
mkdir "$scratch/dry-run"
Tools/enable.sh --dry-run --home "$scratch/dry-run"
Tools/disable.sh --dry-run --home "$scratch/dry-run"
[[ ! -e "$scratch/dry-run/Applications" && ! -e "$scratch/dry-run/Library" ]]
echo 'PASS: all local tests'
