#!/bin/bash
# Run both workloads with the local engine. Set WORKLOAD=list or editor to isolate a workload.
# KEEP_BUILD=1 retains the signed guest and logs for profiling with a longer COUNT.
set -euo pipefail
cd "$(dirname "$0")/.."

engine=${ENGINE:-build/bin/hao}
workload=${WORKLOAD:-all}
count=${COUNT:-400}
mkdir -p build/interaction-perf
scratch=$(mktemp -d "$PWD/build/interaction-perf/run.XXXXXXXX")
if [[ ${KEEP_BUILD:-0} == 1 ]]; then
    printf 'Build and logs %s\n' "$scratch"
else
    trap 'rm -rf "$scratch"' EXIT
fi
ulimit -c 0

app="$scratch/InteractionPerf.app"
guest="$app/Contents/MacOS/InteractionPerf"
native="$scratch/InteractionPerf-x86_64"
mkdir -p "$app/Contents/MacOS"
cp Tests/Demo.plist "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string InteractionPerf "$app/Contents/Info.plist"
plutil -replace CFBundleName -string InteractionPerf "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.ArmBridge.InteractionPerf "$app/Contents/Info.plist"
plutil -insert LSBackgroundOnly -bool YES "$app/Contents/Info.plist"

for arch in x86_64 arm64; do
    output=$native
    if [[ $arch == arm64 ]]; then output=$guest; fi
    xcrun swiftc -O -warnings-as-errors -parse-as-library -target "$arch-apple-macos26.0" \
        -module-cache-path "$scratch/Modules" Tests/InteractionPerf.swift -o "$output"
done
codesign --force --sign - "$app"

bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' "${TIMEOUT:-60}" "$@"; }
run() {
    local label=$1
    shift
    if ! bounded "$@" "$workload" "$count" > "$scratch/$label.log" 2>&1; then
        tail -n 40 "$scratch/$label.log" >&2
        return 1
    fi
    sed -n "s/^PASS: /$label /p" "$scratch/$label.log"
}

mkdir -m 700 "$scratch/cache"
run native "$native"
run translated env HAO_CACHE="$scratch/cache" "$engine" --arm-app -- "$guest"

for label in native translated; do
    awk '/^PASS: / {print $2, $3, $4}' "$scratch/$label.log" > "$scratch/$label.check"
    if [[ $workload == all ]]; then
        test "$(wc -l < "$scratch/$label.check")" -eq 2
    else
        test "$(wc -l < "$scratch/$label.check")" -eq 1
    fi
done
diff -u "$scratch/native.check" "$scratch/translated.check"
