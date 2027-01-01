#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
engine=${ENGINE:-"$PWD/build/bin/hao"}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-return-cache.XXXXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
app="$scratch/ReturnCache.app"
binary="$app/Contents/MacOS/ReturnCache"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string ReturnCache "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.ReturnCache "$app/Contents/Info.plist"
xcrun clang -target arm64-apple-macos26.0 -O2 -Wall -Wextra -Werror -IRuntime/include \
    Tests/ReturnCache.c Tests/ReturnCache.S -o "$binary"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mkdir -m 700 "$scratch/Cache"
export HAO_CACHE="$scratch/Cache"
ulimit -c 0

run() {
    local log=$1
    shift
    if ! /usr/bin/perl -e 'alarm 30; exec @ARGV or die $!' "$@" >"$log" 2>&1; then
        tail -40 "$log" >&2
        exit 1
    fi
}
pass='PASS: 8016 nested native-to-guest callbacks across 4 threads with primary and victim collisions'
run "$scratch/jit.log" env HAO_NO_AOT=1 "$engine" --stats --arm-app -- "$binary"
grep -Eq '^hao-jit: aot_blocks=0 .* jit_blocks=[1-9][0-9]* ' "$scratch/jit.log"
# Counts are approximate across threads. Require both the direct return
# and a refill after a double collision, independently of the final value.
grep -E '^hao-dispatch: .* return_hit=[1-9][0-9]* return_refill=[1-9][0-9]*$' "$scratch/jit.log"
# Even when concurrent increments are lost, a reported total must still
# match the three outcomes. A wrapped unsigned subtraction breaks this.
awk '/^hao-dispatch:/ {
    for (i=2; i<=NF; ++i) { split($i,a,"="); n[a[1]]=a[2] }
    ok = n["probe"] == n["probe_table_hit"] + n["probe_table_miss"] + n["probe_known"]
} END { exit !ok }' "$scratch/jit.log"
result=$(grep -Fx "$pass" "$scratch/jit.log")
printf 'JIT %s\n' "$result"

run "$scratch/build-aot.log" "$engine" --aot --cache "$HAO_CACHE" -- "$binary"
run "$scratch/check-aot.log" "$engine" --aot --check --cache "$HAO_CACHE" -- "$binary"
run "$scratch/aot.log" env HAO_NO_AOT=0 HAO_AOT_USE=1 "$engine" -v --stats --arm-app -- "$binary"
grep -Eq '^hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ aot ' "$scratch/aot.log"
grep -Eq '^hao-jit: aot_blocks=[1-9][0-9]* aot_rejected=0 ' "$scratch/aot.log"
result=$(grep -Fx "$pass" "$scratch/aot.log")
printf 'AOT %s\n' "$result"
