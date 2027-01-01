#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo 'Usage: bash Tests/Watch.sh /path/to/armbridge-watch /path/to/scratch-directory' >&2
    exit 64
fi

test_directory=$(cd "$(dirname "$0")" && pwd)
fixture="$test_directory/../gui2/ARM64 Demo.app"
mkdir -p "$2"
scratch_root=$(cd "$2" && pwd)
scratch=$(mktemp -d "$scratch_root/run.XXXXXX")
inbox="$scratch/Destination/Install"
mkdir -p "$scratch/bin" "$scratch/Apps One" "$scratch/Apps Two" "$inbox"
cp "$1" "$scratch/bin/armbridge-watch"
export ARM_BRIDGE_WATCH_TEST_LOG="$scratch/installs"
export ARM_BRIDGE_WATCH_TEST_DESTINATION="$scratch/Destination"
export ARM_BRIDGE_WATCH_TEST_RETRY="$scratch/retry"
touch "$ARM_BRIDGE_WATCH_TEST_LOG"

watch_pid=''
stop_watcher() {
    if [[ -n "$watch_pid" ]]; then
        kill "$watch_pid" 2>/dev/null || true
        wait "$watch_pid" 2>/dev/null || true
    fi
}
trap stop_watcher EXIT

fail() {
    echo "FAIL: $* (logs in $scratch)" >&2
    cat "$ARM_BRIDGE_WATCH_TEST_LOG" >&2
    exit 1
}

cat > "$scratch/bin/armbridge" <<'EOF'
#!/bin/bash
set -euo pipefail
[[ $# == 5 && $1 == install && $3 == --destination && $4 == "$ARM_BRIDGE_WATCH_TEST_DESTINATION" && $5 == --automatic ]]
if [[ ${2##*/} == 'Retry.app' && ! -f "$ARM_BRIDGE_WATCH_TEST_RETRY" ]]; then
    touch "$ARM_BRIDGE_WATCH_TEST_RETRY"
    exit 75
fi
case $2 in
    *.dmg)
        grep -qx ready "$2"
        touch -a -t 200001010000 "$2"
        ;;
    *) [[ -f "$2/Contents/_CodeSignature/CodeResources" ]] ;;
esac
printf '%s\n' "$2" >> "$ARM_BRIDGE_WATCH_TEST_LOG"
EOF
chmod +x "$scratch/bin/armbridge"

existing="$scratch/Apps One/Existing.app"
native="$scratch/Apps One/Universal.app"
cp -R "$fixture" "$existing"
cp -R "$fixture" "$native"
printf 'int main(void) { return 0; }\n' | xcrun clang -arch x86_64 -x c - -o "$scratch/native"
xcrun lipo -create "$scratch/native" "$fixture/Contents/MacOS/Tahoe Demo" -output "$native/Contents/MacOS/Tahoe Demo"
chmod +x "$native/Contents/MacOS/Tahoe Demo"
mkdir -p "$scratch/Apps One/Subdirectory"
cp -R "$fixture" "$scratch/Apps One/Subdirectory/Nested.app"
ln -s "$existing" "$scratch/Apps One/Alias.app"

existing_dmg="$inbox/Existing.dmg"
printf 'ready\n' > "$existing_dmg"
printf 'ready\n' > "$scratch/Apps One/Outside.dmg"
common=(--source "$scratch/Apps One" --source "$scratch/Apps Two" --inbox "$inbox" --destination "$scratch/Destination")
"$scratch/bin/armbridge-watch" --once "${common[@]}"
# Each item has its own settle deadline. Either may become ready first.
# Require exactly one call per input without relying on timer coalescing.
[[ $(LC_ALL=C sort "$ARM_BRIDGE_WATCH_TEST_LOG") == "$existing"$'\n'"$existing_dmg" ]] ||
    fail '--once should process the ARM app and the inbox image'
: > "$ARM_BRIDGE_WATCH_TEST_LOG"

"$scratch/bin/armbridge-watch" --watch "${common[@]}" > "$scratch/watch.out" 2> "$scratch/watch.err" &
watch_pid=$!
deadline=$((SECONDS + 10))
until /usr/bin/grep -q 'watching for application installs' "$scratch/watch.err"; do
    [[ $SECONDS -lt $deadline ]] || fail 'watcher did not start'
    sleep 0.1
done
sleep 4
[[ ! -s "$ARM_BRIDGE_WATCH_TEST_LOG" ]] || fail 'startup should establish the baseline'

wait_for_calls() {
    local expected=$1 deadline=$((SECONDS + 14))
    local calls=0
    while [[ $SECONDS -lt $deadline ]]; do
        calls=$(wc -l < "$ARM_BRIDGE_WATCH_TEST_LOG")
        [[ $calls -le $expected ]] || fail "received more than $expected calls"
        [[ $calls -ne $expected ]] || return 0
        sleep 0.1
    done
    fail "expected $expected calls, got $calls"
}

copy="$scratch/Apps One/Staged Copy.app"
mkdir -p "$copy/Contents/MacOS"
cp "$fixture/Contents/Info.plist" "$copy/Contents/Info.plist"
sleep 4
[[ ! -s "$ARM_BRIDGE_WATCH_TEST_LOG" ]] || fail 'a partial app should not be passed to the installer'
cp "$fixture/Contents/MacOS/Tahoe Demo" "$copy/Contents/MacOS/Tahoe Demo"
sleep 1
cp -R "$fixture/Contents/_CodeSignature" "$copy/Contents/_CodeSignature"
wait_for_calls 1
[[ $(cat "$ARM_BRIDGE_WATCH_TEST_LOG") == "$copy" ]] || fail 'completed copy was not detected'

retry="$scratch/Apps Two/Retry.app"
cp -R "$fixture" "$scratch/Incoming.app"
mv "$scratch/Incoming.app" "$retry"
wait_for_calls 2
[[ -f "$ARM_BRIDGE_WATCH_TEST_RETRY" ]] || fail 'transient installer failure should be retried'
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$retry" ]] || fail 'rename into the second root was not detected'

touch "$existing/Contents/_CodeSignature/CodeResources"
wait_for_calls 3
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$existing" ]] || fail 'an in-place update should be detected'

dmg="$inbox/Staged Image.dmg"
printf 'copying\n' > "$dmg"
sleep 1
[[ $(wc -l < "$ARM_BRIDGE_WATCH_TEST_LOG") -eq 3 ]] || fail 'an image should settle before calling the installer'
printf 'ready\n' >> "$dmg"
wait_for_calls 4
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$dmg" ]] || fail 'completed inbox image was not detected'

inbox_app="$inbox/Inbox App.app"
cp -R "$fixture" "$inbox_app"
wait_for_calls 5
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$inbox_app" ]] || fail 'inbox ARM app was not detected'

mkdir -p "$inbox/Nested" "$inbox/Folder.dmg"
cp -R "$fixture" "$inbox/Nested/Nested.app"
ln -s "$dmg" "$inbox/Symlink.dmg"
printf 'ready\n' > "$inbox/Nested/Nested.dmg"
printf 'ready\n' > "$scratch/Apps Two/Outside.dmg"
printf 'ready\n' > "$scratch/Destination/Outside.dmg"
touch -a -t 200101010000 "$dmg"
sleep 4
[[ $(wc -l < "$ARM_BRIDGE_WATCH_TEST_LOG") -eq 5 ]] || fail 'image metadata, nonfiles, and changes outside the inbox should not invoke the installer'

printf 'updated\n' >> "$dmg"
wait_for_calls 6
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$dmg" ]] || fail 'a changed inbox image should be detected'
printf 'outside\n' > "$scratch/Apps Two/Outside.ipa"
printf 'ready\n' > "$inbox/Local iPad.IPA"
wait_for_calls 7
[[ $(tail -n 1 "$ARM_BRIDGE_WATCH_TEST_LOG") == "$inbox/Local iPad.IPA" ]] || fail 'inbox IPA was not detected'
diff -r "$fixture" "$copy"
echo 'PASS: baseline, settled copies, rename, retry, updates, and inbox-only image and IPA detection'
