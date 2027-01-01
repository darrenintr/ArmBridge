#!/bin/bash
# Explicitly opt in to a desktop test with two non-activating fixture windows.
set -euo pipefail
cd "$(dirname "$0")/.."
Tests/WindowFrames.sh
scratch=$(mktemp -d "$PWD/build/fpsframes/check.XXXXXXXX")
pid=
cleanup() {
    if [[ -n $pid ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -framework AppKit -framework QuartzCore \
    -framework CoreGraphics Tests/WindowFramesFixture.m -o "$scratch/fixture"
"$scratch/fixture" >"$scratch/ids" &
pid=$!
for _ in {1..50}; do
    if [[ -s $scratch/ids ]]; then break; fi
    kill -0 "$pid"
    sleep 0.1
done
read -r target cover active <"$scratch/ids"
[[ $active == 0 ]]
capture=build/fpsframes/window-frames
"$capture" --window "$target" --seconds 2 --roi 10,10,100,40 --samples >"$scratch/moving"
"$capture" --window "$target" --seconds 2 --roi 10,110,100,40 >"$scratch/static"
"$capture" --window "$cover" --seconds 1 >"$scratch/cover"
python3 - "$scratch" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
for name in ("moving", "static", "cover"):
    *samples, summary = map(json.loads, (root / name).read_text().splitlines())
    assert summary["type"] == "summary" and summary["window_points"] == [220, 160]
    assert summary["skipped_frames"] == 0
    changes = summary["changed_frames"]
    if name == "moving":
        # The timer requests 25 changes in 2 seconds. Under load it may fire less often.
        assert 10 <= changes <= 26 and len(samples) == changes, summary
        previous = summary["start_uptime_ns"]
        for row in samples:
            assert row["type"] == "sample" and previous < row["uptime_ns"] < summary["end_uptime_ns"]
            previous = row["uptime_ns"]
    else:
        assert changes == 0 and not samples, summary
    gaps = sorted(b["uptime_ns"] - a["uptime_ns"] for a, b in zip(samples, samples[1:]))
    for pct in (95, 99):
        expected = gaps[(len(gaps)*pct-1)//100] / 1e6 if gaps else None
        assert summary[f"gap_p{pct}_ms"] == expected, summary
    assert summary["gaps_ge_100ms"] == sum(gap >= 100000000 for gap in gaps)
    print(f'PASS: {name} region, {changes} changes in {summary["seconds"]}s')
PY
