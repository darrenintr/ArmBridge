#!/bin/bash
# Exercise the x86-64 emitter without a guest app, SDK or Mach loader.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/jit-core.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
ulimit -c 0
flags=(-std=gnu11 -O2 -ffp-contract=off -march=x86-64-v2 -mcx16 -IRuntime/include -IRuntime/src
       -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-variable -Wno-unused-parameter -Wno-missing-field-initializers)
if [[ $(uname) == Darwin ]]; then flags+=(-arch x86_64); fi
if [[ ${SANITIZE:-0} == 1 ]]; then
    flags+=(-O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize=function -fno-sanitize-recover=all)
fi
clang "${flags[@]}" Tests/JITCore.c Runtime/src/{a64_interp,a64_cond,a64_imm,a64_fp,a64_simd,x86_emit,cpufeat}.c -lm -o "$work/test"
if [[ $(uname) == Darwin ]]; then codesign -fs - "$work/test"; fi
if [[ ${1:-} == --scan || (${1:-} == --bench && $# == 1 && $(uname) == Darwin) ]]; then
    # Keep file offsets relative to a single Mach-O slice. Only read the
    # section: scanning neither launches the app nor executes its code.
    input='gui2/ARM64 Demo.app/Contents/MacOS/Tahoe Demo'
    if [[ $1 == --scan ]]; then input=${2:?expected a thin ARM64 Mach-O file}; fi
    if [[ $(uname) != Darwin || ! $(lipo -archs "$input") =~ ^arm64e?$ ]]; then
        echo 'Expected a single arm64 or arm64e slice on macOS.' >&2
        exit 1
    fi
    read -r offset size addr < <(otool -l "$input" | awk '
        $1 == "sectname" { text = ($2 == "__text") }
        text && $1 == "segname" { text = ($2 == "__TEXT") }
        text && $1 == "addr" { addr = $2 }
        text && $1 == "size" { size = $2 }
        text && $1 == "offset" { print $2, size, addr; text = 0 }')
    "$work/test" "$1" "$input" "$offset" "$size" "$addr"
elif [[ ${1:-} == --bench ]]; then
    demo='gui2/ARM64 Demo.app/Contents/MacOS/Tahoe Demo'
    if [[ $# -eq 1 ]] && command -v llvm-objcopy >/dev/null; then
        llvm-objcopy --dump-section "__TEXT,__text=$work/demo.bin" "$demo" "$work/demo.macho"
        set -- --bench "$work/demo.bin"
    fi
    "$work/test" "$@"
else
    "$work/test"
    "$work/test" --stats
fi
