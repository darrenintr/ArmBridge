#!/bin/bash
set -euo pipefail

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022

label=dev.local.ArmBridge.watch
ownership='ArmBridge user installation v1'
action=enable
if [[ ${1:-} == --disable ]]; then
    action=disable
    shift
fi

usage() {
    echo "Usage: $action.sh [--dry-run [--home DIR]]"
}

fail() {
    echo "ArmBridge: $*" >&2
    exit 1
}

dry_run=false
home_override=''
while [[ $# != 0 ]]; do
    case $1 in
        --dry-run) dry_run=true; shift ;;
        --home)
            [[ $# -ge 2 && -n $2 && $2 != --* ]] || fail '--home requires an existing directory'
            home_override=$2
            shift 2
            ;;
        --help) usage; exit 0 ;;
        *) usage >&2; exit 64 ;;
    esac
done
[[ -z $home_override || $dry_run == true ]] || fail '--home is available only with --dry-run'
[[ $(id -u) -ne 0 ]] || fail 'run this as the logged-in user'

home=$(cd "${home_override:-$HOME}" && pwd -P)
root=$(cd "$(dirname "$0")/.." && pwd -P)
library="$home/Library"
support_parent="$library/Application Support"
agents="$library/LaunchAgents"
support="$support_parent/ArmBridge"
marker="$support/.armbridge-managed"
bin="$support/bin"
watcher="$bin/armbridge-watch"
plist="$agents/$label.plist"
domain="gui/$(id -u)"
service="$domain/$label"
applications="$home/Applications"
wrapper_directory="$applications/ArmBridge"
inbox="$wrapper_directory/Install"
inbox_paths=("$applications" "$wrapper_directory" "$inbox")

executables=(armbridge armbridge-watch armbridge-run ArmBridgeHost ArmBridgeIPA ArmBridgeXPC hao)
libraries=(libhao.dylib libhao_identity.dylib libhao_swift_compat.dylib)
notices=(HAO-LICENSE.txt HAO-NOTICE.md)
payload=(unpack.py "${executables[@]}" "${libraries[@]}" "${notices[@]}")

exists() { [[ -e $1 || -L $1 ]]; }
owned_file() { [[ -f $1 && ! -L $1 && -O $1 ]]; }
owned_directory() { [[ -d $1 && ! -L $1 && -O $1 ]]; }

check_path() {
    if exists "$1"; then
        owned_directory "$1" || fail "expected a directory owned by this user at $1"
    fi
}

validate_support() {
    check_path "$support"
    exists "$support" || return 0
    owned_file "$marker" && [[ $(cat "$marker") == "$ownership" ]] || fail "unrecognized installation at $support"
    check_path "$bin"
    local entry known
    shopt -s nullglob dotglob
    for entry in "$bin"/*; do
        owned_file "$entry" || fail "unexpected file at $entry"
        known=false
        local name
        for name in "${payload[@]}"; do
            if [[ ${entry##*/} == "$name" ]]; then known=true; break; fi
        done
        $known || fail "unexpected file at $entry"
    done
    shopt -u nullglob dotglob
}

validate_plist() {
    exists "$plist" || return 0
    owned_file "$plist" || fail "expected a file owned by this user at $plist"
    local stored_label program count argv0 mode
    if ! stored_label=$(plutil -extract Label raw -expect string -o - "$plist" 2>/dev/null) ||
       ! program=$(plutil -extract Program raw -expect string -o - "$plist" 2>/dev/null) ||
       ! count=$(plutil -extract ProgramArguments raw -expect array -o - "$plist" 2>/dev/null) ||
       ! argv0=$(plutil -extract ProgramArguments.0 raw -expect string -o - "$plist" 2>/dev/null) ||
       ! mode=$(plutil -extract ProgramArguments.1 raw -expect string -o - "$plist" 2>/dev/null); then
        fail "unrecognized plist at $plist"
    fi
    [[ $stored_label == "$label" && $program == "$watcher" && $count == 2 && $argv0 == "$watcher" && $mode == --watch ]] ||
        fail "unrecognized plist at $plist"
}

write_plist() {
    local output=$1
    plutil -create xml1 "$output"
    plutil -insert Label -string "$label" "$output"
    plutil -insert Program -string "$watcher" "$output"
    plutil -insert ProgramArguments -array "$output"
    plutil -insert ProgramArguments.0 -string "$watcher" "$output"
    plutil -insert ProgramArguments.1 -string --watch "$output"
    plutil -insert RunAtLoad -bool true "$output"
    plutil -insert KeepAlive -bool true "$output"
    plutil -lint -s "$output"
}

stage_payload() {
    local destination=$1 source="$root/build/bin" name path
    mkdir "$destination"
    for name in "${payload[@]}"; do
        path="$source/$name"
        [[ -f $path && ! -L $path ]] || fail "missing regular build file $path"
        cp -p "$path" "$destination/$name"
        cmp -s "$path" "$destination/$name" || fail "build file changed while staging $name"
    done
    for name in "${executables[@]}"; do
        [[ -x $destination/$name ]] || fail "$name is not executable"
    done
    for name in "${executables[@]}" "${libraries[@]}"; do
        codesign --verify --strict --all-architectures "$destination/$name"
    done
}

service_loaded() {
    local definition
    definition=$(launchctl print "$service" 2>/dev/null) || return 1
    if ! awk -v path="$plist" -v program="$watcher" '
        { sub(/^[[:space:]]*/, "") }
        $0 == "path = " path { pathMatches = 1 }
        $0 == "program = " program { programMatches = 1 }
        END { exit !(pathMatches && programMatches) }
    ' <<< "$definition"; then
        fail "a different job is loaded under $service"
    fi
}

check_path "$library"
check_path "$support_parent"
check_path "$agents"
validate_plist
if [[ $action == enable ]]; then
    check_path "$home"
    for directory in "${inbox_paths[@]}"; do check_path "$directory"; done
fi

if [[ $action == disable && $dry_run == true ]]; then
    printf 'Would unload %s and remove its managed plist at %s\n' "$service" "$plist"
    exit 0
fi

stage=''
lock=''
stopped=false
moved_bin=false
installed_bin=false
created_support=false
installed_plist=false
committed=false
created_inbox_paths=()
cleanup() {
    local status=$?
    trap - EXIT
    if ! $committed && [[ $action == enable && $dry_run == false ]]; then
        if $installed_plist; then rm -f "$plist"; fi
        if $installed_bin; then mv "$bin" "$stage/failed-bin" || status=1; fi
        if $moved_bin; then
            if ! mv "$stage/previous-bin" "$bin"; then
                echo "ArmBridge: previous binaries remain at $stage/previous-bin" >&2
                stage=''
                status=1
            fi
        fi
        if $created_support; then
            rm -f "$marker"
            rmdir "$support" 2>/dev/null || true
        fi
        local index
        for ((index=${#created_inbox_paths[@]}-1; index >= 0; index--)); do
            rmdir "${created_inbox_paths[index]}" 2>/dev/null || true
        done
        if $stopped && [[ -f $plist ]]; then launchctl bootstrap "$domain" "$plist" || status=1; fi
    fi
    if [[ -n $stage ]]; then rm -rf "$stage"; fi
    if [[ -n $lock ]]; then rmdir "$lock"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ $dry_run == true ]]; then
    validate_support
    stage=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-deploy.XXXXXX")
    stage_payload "$stage/bin"
    write_plist "$stage/agent.plist"
    printf 'Validated signed binaries and LaunchAgent plist. Would install under %s and load %s.\n' "$support" "$service"
    printf 'Would ensure the install inbox exists at %s.\n' "$inbox"
    exit 0
fi

launchctl print "$domain" >/dev/null 2>&1 || fail 'the logged-in GUI session is unavailable'
if [[ $action == disable && ! -d $support_parent ]]; then
    if service_loaded; then launchctl bootout "$service"; fi
    if exists "$plist"; then rm "$plist"; fi
    echo 'ArmBridge application discovery is disabled.'
    exit 0
fi

mkdir -p "$support_parent"
lock_path="$support_parent/.armbridge-agent-lock"
mkdir "$lock_path" 2>/dev/null || fail "another setup operation is holding $lock_path"
lock=$lock_path
validate_plist
if [[ $action == disable ]]; then
    if service_loaded; then launchctl bootout "$service"; fi
    if exists "$plist"; then rm "$plist"; fi
    echo 'ArmBridge application discovery is disabled.'
    exit 0
fi

validate_support
mkdir -p "$agents"
stage=$(mktemp -d "$support_parent/.armbridge-deploy.XXXXXX")
stage_payload "$stage/bin"
write_plist "$stage/agent.plist"
if exists "$plist"; then
    cmp -s "$stage/agent.plist" "$plist" || fail "the existing plist has been modified at $plist"
fi
for directory in "${inbox_paths[@]}"; do
    if exists "$directory"; then
        check_path "$directory"
    else
        mkdir "$directory"
        created_inbox_paths+=("$directory")
    fi
done
if service_loaded; then
    exists "$plist" || fail "the loaded job is missing its managed plist at $plist"
    launchctl bootout "$service"
    stopped=true
fi
if ! exists "$support"; then
    mkdir "$support"
    created_support=true
    printf '%s\n' "$ownership" > "$marker"
fi
if exists "$bin"; then
    mv "$bin" "$stage/previous-bin"
    moved_bin=true
fi
mv "$stage/bin" "$bin"
installed_bin=true
if ! exists "$plist"; then
    ln "$stage/agent.plist" "$plist"
    installed_plist=true
fi
launchctl enable "$service"
launchctl bootstrap "$domain" "$plist"
committed=true
printf 'ArmBridge application discovery is enabled in %s.\n' "$domain"
printf 'Install inbox: %s\n' "$inbox"
