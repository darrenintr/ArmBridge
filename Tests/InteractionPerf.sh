#!/bin/bash
# Run the workloads with the local engine. WORKLOAD=motion exercises continuous scrolling and text input.
# KEEP_BUILD=1 retains the signed guest and logs for profiling with a longer COUNT.
# DRAIN_POOLS=1 drains temporary objects per step for scroll, typing, marked and mixed.
# TRACE_STALLS=1 splits slow input, update and layout steps after warmup.
# COMPARE_STALLS=1 also observes processor scheduling in a third process.
# APP_ROLE=1 models a default UI app in both offscreen motion runs.
# COMPARE_STALLS=roles compares two translated runs (original and default
# application roles) after collecting the native checksum separately.
# COMPARE_STALLS=sizing compares standard vs intrinsic-only sizing in mixed.
# COMPARE_STALLS=spaces compares on-demand and prefetched queries for the
# same SwiftUI guest. STATS=1 also prints the window sizing hit counts.
# CHECK_WINDOW=1 verifies frame and content limits after each mixed step.
# PREPARE_INPUT=1 simulates idle input preparation. Use coordinates for
# the previous coordinate-only path. Both require WORKLOAD=typing.
set -euo pipefail
cd "$(dirname "$0")/.."

engine=${ENGINE:-build/bin/hao}
workload=${WORKLOAD:-all}
count=${COUNT:-400}
if [[ ${COMPARE_STALLS:-0} == sizing && $workload != mixed ]]; then
    echo "COMPARE_STALLS=sizing requires WORKLOAD=mixed" >&2
    exit 64
fi
if [[ ${COMPARE_STALLS:-0} == spaces && $workload != mixed ]]; then
    echo "COMPARE_STALLS=spaces requires WORKLOAD=mixed" >&2
    exit 64
fi
if [[ ${PREPARE_INPUT:-0} != 0 && ( $workload != typing || ( $PREPARE_INPUT != 1 && $PREPARE_INPUT != coordinates ) ) ]]; then
    echo "Use PREPARE_INPUT=1 or coordinates with WORKLOAD=typing" >&2
    exit 64
fi
if [[ ${CHECK_WINDOW:-0} == 1 && ( ${COMPARE_STALLS:-0} == sizing || ( $workload != all && $workload != mixed ) ) ]]; then
    echo "CHECK_WINDOW=1 requires the standard mixed or all workload" >&2
    exit 64
fi
mkdir -p build/interaction-perf
scratch=$(mktemp -d "$PWD/build/interaction-perf/run.XXXXXXXX")
observer=
cleanup() {
    if [[ -n $observer ]]; then
        kill "$observer" 2>/dev/null || :
        wait "$observer" || :
    fi
    if [[ ${KEEP_BUILD:-0} != 1 ]]; then rm -rf "$scratch"; fi
}
trap cleanup EXIT
if [[ ${KEEP_BUILD:-0} == 1 ]]; then printf 'Build and logs %s\n' "$scratch"; fi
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
        -module-cache-path "$scratch/Modules" -import-objc-header Runtime/src/app_role.h Tests/InteractionPerf.swift -o "$output"
done
codesign --force --sign - "$app"

bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' "${TIMEOUT:-60}" "$@"; }
run() {
    local label=$1
    shift
    set -- "$@" "$workload" "$count"
    if [[ ${TRACE_STALLS:-0} == 1 ]]; then set -- "$@" --trace-stalls; fi
    if [[ ${DRAIN_POOLS:-0} == 1 ]]; then set -- "$@" --drain-pools; fi
    if [[ ${APP_ROLE:-0} == 1 ]]; then set -- "$@" --app-role; fi
    if [[ ${CHECK_WINDOW:-0} == 1 ]]; then set -- "$@" --check-window; fi
    if [[ ${PREPARE_INPUT:-0} == 1 ]]; then set -- "$@" --prepare-input; fi
    if [[ ${PREPARE_INPUT:-0} == coordinates ]]; then set -- "$@" --prepare-coordinates; fi
    if [[ ${COMPARE_STALLS:-0} == sizing && $label == translated ]]; then set -- "$@" --intrinsic; fi
    # A long stall trace can still have buffered stdout when the engine's
    # exit handlers print stats. Do not splice stderr into a partial step.
    if ! bounded "$@" > "$scratch/$label.log" 2> "$scratch/$label.err"; then
        tail -n 40 "$scratch/$label.log" >&2
        tail -n 40 "$scratch/$label.err" >&2
        return 1
    fi
    cat "$scratch/$label.err" >> "$scratch/$label.log"
    sed -n "s/^PASS: /$label /p" "$scratch/$label.log"
    sed -n "s/^STALL: /$label stall /p" "$scratch/$label.log"
}

mkdir -m 700 "$scratch/cache"
translated=(env HAO_CACHE="$scratch/cache" "$engine")
if [[ ${STATS:-0} == 1 ]]; then
    translated=(env HAO_CACHE="$scratch/cache" HAO_NO_AOT=1 "$engine" --stats)
fi
translated+=(--arm-app -- "$guest")
labels=(native translated)
if [[ ${COMPARE_STALLS:-0} == roles || ${COMPARE_STALLS:-0} == sizing || ${COMPARE_STALLS:-0} == spaces ]]; then
    run native "$native"
    labels+=(control)
    control_role=${APP_ROLE:-0}
    if [[ $COMPARE_STALLS == roles ]]; then control_role=0; APP_ROLE=1; fi
    control=("${translated[@]}")
    if [[ $COMPARE_STALLS == spaces ]]; then
        control=(env HAO_NO_UI_PREFETCH=1 "${translated[@]}")
        translated=(env HAO_NO_UI_PREFETCH=0 "${translated[@]}")
    fi
    compare=control
elif [[ ${COMPARE_STALLS:-0} == 1 ]]; then
    compare=native
else
    compare=
fi
if [[ -n $compare ]]; then
    TRACE_STALLS=1
    clang -arch x86_64 -O2 -Wall -Wextra -Werror Tests/InteractionProbe.c -o "$scratch/observer"
    "$scratch/observer" "$$" > "$scratch/observer.log" &
    observer=$!
    if [[ $compare == control ]]; then
        APP_ROLE=$control_role run control "${control[@]}" > "$scratch/control.out" &
    else
        run native "$native" > "$scratch/native.out" &
    fi
    compare_pid=$!
    status=0
    run translated "${translated[@]}" || status=1
    wait "$compare_pid" || status=1
    kill "$observer" 2>/dev/null || status=1
    wait "$observer" || status=1
    observer=
    cat "$scratch/$compare.out"
    if ((status)); then exit 1; fi
else
    run native "$native"
    run translated "${translated[@]}"
fi
if [[ ${STATS:-0} == 1 ]]; then
    grep -E '^hao-(dispatch|native|jit|window-space):' "$scratch/translated.log"
    if [[ ${COMPARE_STALLS:-0} == spaces ]]; then
        if ! grep -Eq '^hao-window-space: hits=0 sync=[1-9][0-9]* refresh=0 aperture_hits=0 aperture_sync=[1-9]' "$scratch/control.log"; then
            echo "On-demand Space queries were not exercised on this system" >&2
            exit 1
        fi
        sed -n 's/^hao-window-space:/control-window-space:/p' "$scratch/control.log"
        if ! grep -Eq '^hao-window-space: hits=[1-9][0-9]* .*aperture_hits=[1-9]' "$scratch/translated.log"; then
            echo "Space prefetch was not exercised on this system" >&2
            exit 1
        fi
    fi
fi

for label in "${labels[@]}"; do
    awk '/^PASS: / {print $2, $3, $4}' "$scratch/$label.log" > "$scratch/$label.check"
    if [[ $workload == all ]]; then
        test "$(wc -l < "$scratch/$label.check")" -eq 8
    elif [[ $workload == motion ]]; then
        test "$(wc -l < "$scratch/$label.check")" -eq 2
    else
        test "$(wc -l < "$scratch/$label.check")" -eq 1
    fi
    if [[ $label != native ]]; then diff -u "$scratch/native.check" "$scratch/$label.check"; fi
done

if [[ -n $compare ]]; then
    # Each log is chronological. Count a translated step only once even if
    # several native steps overlap it. A shared interval does not prove cause.
    summary() {
        awk -v ref="$1" -v trial="$2" '
        BEGIN { first = beat = 1 }
        FILENAME == ARGV[1] {
            # Only count gaps for which the probe was mostly runnable,
            # used little CPU, and overlapped at least 5 ms of a step.
            duration = $2 - $1
            if ($4 * 2 >= duration && $3 * 4 < duration) {
                begin[++p] = $1
                end[p] = $2
                if ($4 > ready) ready = $4
            }
            next
        }
        /^STALL: / {
            split($4, s, "="); split($5, w, "=")
            start = s[2] + 0
            stop = start + w[2] * 1000
            if (FILENAME == ARGV[2]) {
                lo[++n] = start
                hi[n] = stop
                next
            }
            total++
            while (beat <= p && end[beat] <= start) beat++
            for (i = beat; i <= p && begin[i] < stop; i++) {
                span = (stop < end[i] ? stop : end[i]) - (start > begin[i] ? start : begin[i])
                if (span >= 5000000) { delayed++; break }
            }
            while (first <= n && hi[first] <= start) first++
            if (first <= n && lo[first] < stop) shared++
            for (i = first; i <= n && lo[i] < stop; i++) {
                span = (stop < hi[i] ? stop : hi[i]) - (start > lo[i] ? start : lo[i])
                if (span > longest) longest = span
            }
        }
        END {
            printf "stalls %s=%d %s=%d overlapping=%d max_overlap_ms=%.3f", ref, n, trial, total, shared, longest / 1000000
            printf " observer_gaps=%d observer_overlap=%d observer_max_runnable_ms=%.3f\n", p, delayed, ready / 1000000
        }
        ' "$scratch/observer.log" "$scratch/$1.log" "$scratch/$2.log"
    }
    summary "$compare" translated
    if [[ $compare == control ]]; then summary translated control; fi
fi
