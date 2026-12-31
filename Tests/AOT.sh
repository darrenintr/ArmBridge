#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
engine=${ENGINE:-"$PWD/build/bin/hao"}
fixture="$PWD/gui2/ARM64 Demo.app"
guest="$fixture/Contents/MacOS/Tahoe Demo"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-aot.XXXXXXXX")
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/Home"
export HOME="$scratch/Home" CFFIXED_USER_HOME="$scratch/Home"
cache="$scratch/Cache"

probe() {
    local log=$1
    shift
    if ! HAO_CACHE="$cache" HAO_AOT_USE=1 "$engine" -v --arm-app --warm-app-aot "$@" -- "$guest" --probe >"$log" 2>&1; then
        tail -50 "$log" >&2
        exit 1
    fi
}

wait_for_valid_cache() {
    local i
    for ((i = 0; i < 120; i++)); do
        if "$engine" --aot --check --cache "$cache" -- "$guest" >"$scratch/check.log" 2>&1; then
            return 0
        fi
        sleep .25
    done
    cat "$scratch/check.log" >&2
    exit 1
}

probe "$scratch/preflight.log" --check-only
[[ ! -e "$cache" ]]
probe "$scratch/cold.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ none ' "$scratch/cold.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/cold.log"
wait_for_valid_cache
files=("$cache"/*.aot)
[[ ${#files[@]} -eq 1 && -f "${files[0]}" ]]
identity=$(/usr/bin/stat -f '%i:%m' "${files[0]}")

probe "$scratch/warm.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ aot ' "$scratch/warm.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/warm.log"
[[ $(/usr/bin/stat -f '%i:%m' "${files[0]}") == "$identity" ]]
echo 'PASS: an ordinary ARM app runs cold and reuses the generated AOT cache on its next launch'

/usr/bin/truncate -s 32 "${files[0]}"
probe "$scratch/rejected.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ rejected ' "$scratch/rejected.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/rejected.log"
wait_for_valid_cache
probe "$scratch/repaired.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ aot ' "$scratch/repaired.log"
echo 'PASS: truncated AOT falls back and the worker repairs the cache'

# Change the signed identity while retaining the executable's Mach-O UUID.
updated="$scratch/Updated.app"
/usr/bin/ditto "$fixture" "$updated"
/usr/bin/codesign --force --sign - --timestamp=none --identifier dev.local.ArmBridge.AOTUpdated "$updated"
guest="$updated/Contents/MacOS/Tahoe Demo"
probe "$scratch/updated.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ rejected ' "$scratch/updated.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/updated.log"
wait_for_valid_cache
probe "$scratch/updated-warm.log"
grep -Eq 'hao-use 1 [[:xdigit:]]+ main [[:xdigit:]]+ aot ' "$scratch/updated-warm.log"
echo 'PASS: a changed signed image gets its own cache even when its Mach-O UUID is unchanged'

cache="$scratch/Untrusted"
mkdir -m 0777 "$cache"
probe "$scratch/untrusted.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/untrusted.log"
sleep 2
[[ -z $(/bin/ls -A "$cache") ]]
echo 'PASS: an untrusted cache directory does not block app startup'

cache="$scratch/At Capacity"
mkdir "$cache"
/usr/sbin/mkfile -n 512m "$cache/existing"
probe "$scratch/at-capacity.log"
grep -Fqx 'ARM64 AppKit ARM64 • 91 • dev.local.TahoeARMDemo • PASS' "$scratch/at-capacity.log"
sleep 2
[[ $(/bin/ls -A "$cache") == 'existing' ]]
echo 'PASS: an app runs when the automatic cache has reached its storage limit'

cache="$scratch/Oversized Input"
oversized="$scratch/Too Large"
/usr/sbin/mkfile -n 129m "$oversized"
if HAO_CACHE="$cache" "$engine" --warm-app-aot-worker "$oversized" >"$scratch/oversized.log" 2>&1; then
    echo 'FAIL: oversized guest accepted by the automatic AOT worker' >&2
    exit 1
fi
grep -Fq 'too large for automatic AOT' "$scratch/oversized.log"
[[ -z $(/bin/ls -A "$cache") ]]
echo 'PASS: oversized inputs are skipped before the worker copies the guest'
