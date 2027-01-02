#!/bin/bash
# Run the workloads with the local engine. WORKLOAD=motion exercises continuous scrolling and text input.
# KEEP_BUILD=1 retains the signed guest and logs for profiling with a longer COUNT.
# DRAIN_POOLS=1 drains temporary objects per step for scroll, typing, marked and mixed.
# TRACE_STALLS=1 splits input, update and layout after warmup. Mixed
# reports history changes and their stalls separately from other steps.
# Paired typing and mixed runs also compare intervals at or above each
# process's own P99 (history updates only for mixed). KEEP_BUILD=1 saves them.
# TRACE_WORK=1 builds a separate diagnostic guest for motion workloads.
# WORK rows include this process's CPU counters before and after each step.
# TRACE_WORK=phases splits process work (LAYOUT_WORK) and main-thread
# CPU time (THREAD_WORK) between the subtree and fitting phases.
# These extra probes affect scheduling. Keep them out of timing baselines.
# LOAD_WORKERS=1..4 adds CPU and cache pressure in a separate process.
# No extra load or probes by default.
# COMPARE_STALLS=1 also observes processor scheduling in a third process.
# APP_ROLE=1 models a default UI app in both offscreen motion runs.
# COMPARE_STALLS=roles compares two translated runs (original and default
# application roles) after collecting the native checksum separately.
# COMPARE_STALLS=sizing compares standard vs intrinsic-only sizing in mixed.
# COMPARE_STALLS=spaces compares on-demand and prefetched queries for the
# same SwiftUI guest. STATS=1 also prints the window sizing hit counts.
# COMPARE_STALLS=engine compares BASELINE_ENGINE and ENGINE concurrently
# on one signed guest, with independent caches and AOT disabled.
# SYNC_SAMPLES=1 also aligns the start of measured typing or mixed steps
# after both engines finish warmup. The default includes startup overlap.
# MEASURE_LAUNCH=1 measures from just before exec through the first edit,
# including device discovery and any input preparation (typing or mixed).
# CHECK_WINDOW=1 verifies frame and content limits after each mixed step.
# PREPARE_INPUT=coordinates, 1, layout, lines or font simulates preparation through
# coordinates, spelling, pending layout or line breaking with nil or system
# font attributes (WORKLOAD=typing). The Swift fixture includes bridging.
set -euo pipefail
cd "$(dirname "$0")/.."

engine=${ENGINE:-build/bin/hao}
workload=${WORKLOAD:-all}
count=${COUNT:-400}
workers=${LOAD_WORKERS:-0}
if [[ ! $workers =~ ^[0-4]$ ]]; then
    echo "LOAD_WORKERS must be 0 to 4" >&2
    exit 64
fi
if [[ ${MEASURE_LAUNCH:-0} == 1 && $workload != typing && $workload != mixed ]]; then
    echo "MEASURE_LAUNCH=1 requires WORKLOAD=typing or mixed" >&2
    exit 64
fi
if [[ ${COMPARE_STALLS:-0} == engine && ( ! -f ${BASELINE_ENGINE:-} || ! -x ${BASELINE_ENGINE:-} ) ]]; then
    echo "COMPARE_STALLS=engine requires an executable BASELINE_ENGINE" >&2
    exit 64
fi
if [[ ${SYNC_SAMPLES:-0} == 1 && ( ${COMPARE_STALLS:-0} != engine ||
      ( $workload != typing && $workload != mixed ) ) ]]; then
    echo "SYNC_SAMPLES=1 requires COMPARE_STALLS=engine and WORKLOAD=typing or mixed" >&2
    exit 64
fi
if [[ ${COMPARE_STALLS:-0} == sizing && $workload != mixed ]]; then
    echo "COMPARE_STALLS=sizing requires WORKLOAD=mixed" >&2
    exit 64
fi
if [[ ${COMPARE_STALLS:-0} == spaces && $workload != mixed ]]; then
    echo "COMPARE_STALLS=spaces requires WORKLOAD=mixed" >&2
    exit 64
fi
if [[ ${PREPARE_INPUT:-0} != 0 && ( $workload != typing ||
      ( $PREPARE_INPUT != 1 && $PREPARE_INPUT != coordinates && $PREPARE_INPUT != layout && $PREPARE_INPUT != lines && $PREPARE_INPUT != font ) ) ]]; then
    echo "Use PREPARE_INPUT=1, coordinates, layout, lines or font with WORKLOAD=typing" >&2
    exit 64
fi
if [[ ${CHECK_WINDOW:-0} == 1 && ( ${COMPARE_STALLS:-0} == sizing || ( $workload != all && $workload != mixed ) ) ]]; then
    echo "CHECK_WINDOW=1 requires the standard mixed or all workload" >&2
    exit 64
fi
mkdir -p build/interaction-perf
scratch=$(mktemp -d "$PWD/build/interaction-perf/run.XXXXXXXX")
observer=
load_pid=
cleanup() {
    if [[ -n $load_pid ]]; then
        kill "$load_pid" 2>/dev/null || :
        wait "$load_pid" || :
    fi
    if [[ -n $observer ]]; then
        kill "$observer" 2>/dev/null || :
        wait "$observer" || :
    fi
    if [[ ${KEEP_BUILD:-0} != 1 ]]; then rm -rf "$scratch"; fi
}
trap cleanup EXIT
if [[ ${TRACE_WORK:-0} == 1 || ${TRACE_WORK:-0} == phases ]]; then KEEP_BUILD=1; fi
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

imports=(-import-objc-header Runtime/src/app_role.h)
if [[ ${TRACE_WORK:-0} == 1 || ${TRACE_WORK:-0} == phases ]]; then
    TRACE_STALLS=1
    imports=(-DINTERACTION_COUNTERS -import-objc-header Tests/InteractionCounters.h)
    if [[ $TRACE_WORK == phases ]]; then imports+=(-DINTERACTION_PHASE_COUNTERS); fi
fi
for arch in x86_64 arm64; do
    output=$native
    if [[ $arch == arm64 ]]; then output=$guest; fi
    xcrun swiftc -O -warnings-as-errors -parse-as-library -target "$arch-apple-macos26.0" \
        -module-cache-path "$scratch/Modules" "${imports[@]}" Tests/InteractionPerf.swift -o "$output"
done
codesign --force --sign - "$app"

bounded() {
    if [[ ${MEASURE_LAUNCH:-0} == 1 ]]; then
        /usr/bin/perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC_RAW -e '
            alarm shift;
            $ENV{INTERACTION_EXEC_NS} = sprintf("%.0f", 1e9 * clock_gettime(CLOCK_MONOTONIC_RAW));
            exec @ARGV or die $!' "${TIMEOUT:-60}" "$@"
    else
        /usr/bin/perl -e 'alarm shift; exec @ARGV or die $!' "${TIMEOUT:-60}" "$@"
    fi
}
run() {
    local label=$1
    shift
    set -- "$@" "$workload" "$count"
    if [[ ${TRACE_STALLS:-0} == 1 ]]; then set -- "$@" --trace-stalls; fi
    if [[ ${SYNC_SAMPLES:-0} == 1 && $label != native ]]; then set -- "$@" --sync-samples; fi
    if [[ ${DRAIN_POOLS:-0} == 1 ]]; then set -- "$@" --drain-pools; fi
    if [[ ${APP_ROLE:-0} == 1 ]]; then set -- "$@" --app-role; fi
    if [[ ${CHECK_WINDOW:-0} == 1 ]]; then set -- "$@" --check-window; fi
    if [[ ${PREPARE_INPUT:-0} == 1 ]]; then set -- "$@" --prepare-input; fi
    if [[ ${PREPARE_INPUT:-0} == layout ]]; then set -- "$@" --prepare-layout; fi
    if [[ ${PREPARE_INPUT:-0} == lines ]]; then set -- "$@" --prepare-lines; fi
    if [[ ${PREPARE_INPUT:-0} == font ]]; then set -- "$@" --prepare-font; fi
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

if [[ $workers != 0 || ${COMPARE_STALLS:-0} != 0 ]]; then
    clang -arch x86_64 -O2 -Wall -Wextra -Werror Tests/InteractionProbe.c -o "$scratch/observer"
fi
if [[ $workers != 0 ]]; then
    "$scratch/observer" "$$" "$workers" > "$scratch/load.log" &
    load_pid=$!
    while [[ ! -s "$scratch/load.log" ]]; do
        kill -0 "$load_pid" 2>/dev/null || { echo "load workers failed to start" >&2; exit 1; }
        sleep 0.01
    done
    cat "$scratch/load.log"
fi
mkdir -m 700 "$scratch/cache"
translated=(env HAO_CACHE="$scratch/cache" "$engine")
if [[ ${STATS:-0} == 1 ]]; then
    translated=(env HAO_CACHE="$scratch/cache" HAO_NO_AOT=1 "$engine" --stats)
fi
translated+=(--arm-app -- "$guest")
labels=(native translated)
if [[ ${COMPARE_STALLS:-0} == roles || ${COMPARE_STALLS:-0} == sizing || ${COMPARE_STALLS:-0} == spaces ||
      ${COMPARE_STALLS:-0} == engine ]]; then
    run native "$native"
    labels+=(control)
    control_role=${APP_ROLE:-0}
    if [[ $COMPARE_STALLS == roles ]]; then control_role=0; APP_ROLE=1; fi
    control=("${translated[@]}")
    if [[ $COMPARE_STALLS == spaces ]]; then
        control=(env HAO_NO_UI_PREFETCH=1 "${translated[@]}")
        translated=(env HAO_NO_UI_PREFETCH=0 "${translated[@]}")
    elif [[ $COMPARE_STALLS == engine ]]; then
        mkdir -m 700 "$scratch/control-cache"
        control=(env HAO_CACHE="$scratch/control-cache" HAO_NO_AOT=1 "$BASELINE_ENGINE")
        if [[ ${STATS:-0} == 1 ]]; then control+=(--stats); fi
        control+=(--arm-app -- "$guest")
        translated=(env HAO_NO_AOT=1 "${translated[@]}")
    fi
    compare=control
elif [[ ${COMPARE_STALLS:-0} == 1 ]]; then
    compare=native
else
    compare=
fi
if [[ -n $compare ]]; then
    TRACE_STALLS=1
    "$scratch/observer" "$$" > "$scratch/observer.log" &
    observer=$!
    if [[ ${SYNC_SAMPLES:-0} == 1 ]]; then
        # Each side writes one byte to its own FIFO and reads the other's.
        # Open both read/write so a failed launch cannot hang a redirection.
        mkfifo "$scratch/a" "$scratch/b"
        APP_ROLE=$control_role run control "${control[@]}" 3<>"$scratch/a" 4<>"$scratch/b" > "$scratch/control.out" &
    elif [[ $compare == control ]]; then
        APP_ROLE=$control_role run control "${control[@]}" > "$scratch/control.out" &
    else
        run native "$native" > "$scratch/native.out" &
    fi
    compare_pid=$!
    status=0
    if [[ ${SYNC_SAMPLES:-0} == 1 ]]; then
        run translated "${translated[@]}" 3<>"$scratch/b" 4<>"$scratch/a" || status=1
    else
        run translated "${translated[@]}" || status=1
    fi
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
if [[ -n $load_pid ]]; then
    kill "$load_pid"
    wait "$load_pid"
    load_pid=
fi
if [[ ${STATS:-0} == 1 ]]; then
    stats='^hao-(dispatch|native|jit|window-space|swift-fast|swift-arc):|^hao: blocks='
    grep -E "$stats" "$scratch/translated.log"
    if [[ ${COMPARE_STALLS:-0} == engine ]]; then
        grep -E "$stats" "$scratch/control.log" | sed 's/^hao/control/'
    fi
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
    # Diagnostics are buffered separately until exit. Join monotonic
    # intervals after the run, including more than one RPC per stall.
    for label in "${labels[@]}"; do
        [[ $label != native ]] || continue
        awk -v label="$label" '
        /^STALL: / {
            split($3, step, "="); split($4, s, "="); split($5, w, "=")
            first[++n] = s[2] + 0; last[n] = first[n] + w[2] * 1000
            id[n] = step[2]; name[n] = $2
        }
        /^hao-window-sync: / {
            split($2, s, "="); split($3, w, "=")
            lo = s[2] + 0; hi = lo + w[2]
            for (i = 1; i <= n; ++i) {
                if (lo >= last[i] || hi <= first[i]) continue
                ns[i] += (hi < last[i] ? hi : last[i]) - (lo > first[i] ? lo : first[i])
                reads[i]++
            }
        }
        END {
            for (i = 1; i <= n; ++i) if (reads[i])
                printf "%s window_sync %s step=%d reads=%d overlap_ms=%.3f\n", label, name[i], id[i], reads[i], ns[i]/1000000
        }' "$scratch/$label.log"
    done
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
        awk -v ref="$1" -v trial="$2" -v record="$3" -v label="$4" '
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
        $1 == record {
            split($3, step, "="); split($4, s, "="); split($5, w, "=")
            start = s[2] + 0
            stop = start + w[2] * 1000
            if (FILENAME == ARGV[2]) {
                lo[++n] = start
                hi[n] = stop
                indexAt[n] = step[2]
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
                # Two synchronized runs can be doing exactly the same
                # expensive edit. Separate those from unrelated slow steps.
                if (indexAt[i] == step[2]) same++
            }
        }
        END {
            printf "%s %s=%d %s=%d overlapping=%d max_overlap_ms=%.3f", label, ref, n, trial, total, shared, longest / 1000000
            if (record == "STALL:") printf " observer_gaps=%d observer_overlap=%d observer_max_runnable_ms=%.3f", p, delayed, ready / 1000000
            else printf " same_step=%d", same
            printf "\n"
        }
        ' "$scratch/observer.log" "$scratch/$1.log" "$scratch/$2.log"
    }
    compare_intervals() {
        summary "$1" "$2" STALL: stalls
        case "$workload" in
            typing) summary "$1" "$2" TAIL: typing_p99 ;;
            mixed) summary "$1" "$2" TAIL: history_p99 ;;
        esac
    }
    compare_intervals "$compare" translated
    if [[ $compare == control ]]; then compare_intervals translated control; fi
fi
