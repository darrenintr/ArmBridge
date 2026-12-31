#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-enum.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
# Call the native classifier exactly as the translated Swift value walker does.
# No guest, UI, or app data is needed to exercise the dependent-member lookup.
xcrun swiftc -target x86_64-apple-macos26.0 Tests/GenericEnum.swift -o "$scratch/GenericEnum"
ulimit -c 0
"$scratch/GenericEnum" "$PWD/build/bin/libhao.dylib"
