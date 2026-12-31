#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-thunk.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
clang -arch x86_64 -O2 -Wall -Wextra -Werror "$root/Tests/ThunkPerf.c" -o "$scratch/thunk-perf"
codesign -fs - "$scratch/thunk-perf"
if (( $# == 0 )); then set -- "$root/build/bin/libhao.dylib"; fi
for library; do
    printf '%s ' "$library"
    "$scratch/thunk-perf" "$library"
done
