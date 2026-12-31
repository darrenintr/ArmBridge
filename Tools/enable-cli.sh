#!/bin/bash
set -euo pipefail

search_path=${PATH-}
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

usage() {
    printf '%s\n' 'Usage: enable-cli.sh [--runner PATH] ARM_EXECUTABLE [COMMAND_NAME]' \
        '       enable-cli.sh [--runner PATH] --disable COMMAND_NAME'
}

fail() {
    local status=$1
    shift
    printf 'ArmBridge CLI: %s\n' "$*" >&2
    exit "$status"
}

uid=$(id -u)
[[ $uid != 0 && $(id -ru) == "$uid" ]] || fail 77 'run as an ordinary user'
[[ ${HOME:-} = /* ]] || fail 77 'HOME must be an absolute path'
home=$(cd -- "$HOME" && pwd -P)
bin="$home/.local/bin"
registry="$bin/.armbridge-cli"
runner="$home/Library/Application Support/ArmBridge/bin/armbridge-run"
disable=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --runner)
            [[ $# -ge 2 && -n $2 ]] || fail 64 '--runner requires a path'
            runner=$2
            shift 2
            ;;
        --disable) disable=true; shift ;;
        --help) usage; exit 0 ;;
        --) shift; break ;;
        -*) usage >&2; exit 64 ;;
        *) break ;;
    esac
done

source=''
if $disable; then
    [[ $# -eq 1 ]] || fail 64 'provide one command name to remove'
    name=$1
else
    [[ $# -ge 1 && $# -le 2 ]] || fail 64 'provide an ARM executable and an optional command name'
    source=$1
    name=${2:-${source##*/}}
    [[ $source = /* ]] || source="$PWD/$source"
    [[ $source != *$'\n'* && $source != *$'\r'* ]] || fail 64 'line breaks are unsupported in executable paths'
fi
[[ $name =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ && ${#name} -le 128 ]] || fail 64 "invalid command name $name"
case $name in armbridge-run|armbridge|armbridge-watch|hao) fail 73 "reserved command name $name" ;; esac

[[ $runner = /* ]] || runner="$PWD/$runner"
[[ ${runner##*/} == armbridge-run ]] || fail 64 'the launcher must be named armbridge-run'
runner_directory=${runner%/*}
if [[ -d $runner_directory ]]; then
    runner_directory=$(cd -- "$runner_directory" && pwd -P)
fi
runner="$runner_directory/armbridge-run"
shim="$bin/$name"
entry="$registry/$name"

exists() { [[ -e $1 || -L $1 ]]; }
own_link() { [[ -L $1 && $(stat -f '%u' "$1") == "$uid" ]]; }
owned_directory() {
    local mode
    [[ -d $1 && ! -L $1 && -O $1 ]] && mode=$(stat -f '%Lp' "$1") && (( (8#$mode & 022) == 0 ))
}
make_link() { env -i /usr/bin/perl -e 'symlink $ARGV[0], $ARGV[1] or die "$ARGV[1]: $!\n";' -- "$1" "$2"; }
managed_alias() {
    own_link "$shim" && [[ $(readlink "$shim") == "$runner" ]] && own_link "$entry"
}

if ! $disable; then
    [[ -f $runner && ! -L $runner && -x $runner ]] || fail 69 "missing ArmBridge launcher $runner"
    codesign --verify --strict "$runner"
    "$runner" --check-arm "$source"
fi

for directory in "$home/.local" "$bin" "$registry"; do
    if ! exists "$directory"; then
        if $disable; then exit 0; fi
        mkdir "$directory" 2>/dev/null || owned_directory "$directory" || fail 73 "cannot create $directory"
    fi
    owned_directory "$directory" || fail 73 "expected a directory owned by the current user at $directory"
done
[[ $(stat -f '%Lp' "$registry") == 700 ]] || fail 73 "expected private permissions on $registry"

lock="$registry/.lock"
mkdir "$lock" 2>/dev/null || fail 73 "another registration is using $registry"
added_entry=false
cleanup() {
    local status=$?
    trap - EXIT
    if $added_entry && ! managed_alias && own_link "$entry" && [[ $(readlink "$entry") == "$source" ]]; then
        rm "$entry" || status=1
    fi
    rmdir "$lock" || status=1
    rmdir "$registry" 2>/dev/null || true
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if $disable; then
    if ! exists "$shim"; then
        if ! exists "$entry"; then exit 0; fi
        own_link "$entry" || fail 73 "preserving an unrecognized registration at $entry"
        rm "$entry"
        exit 0
    fi
    managed_alias || fail 73 "preserving an unrecognized registration for $shim"
    rm "$shim" "$entry"
    printf 'Removed %s\n' "$shim"
    exit 0
fi

if exists "$shim" || exists "$entry"; then
    managed_alias && [[ $(readlink "$entry") == "$source" ]] || fail 73 "preserving the existing command $shim"
    printf 'Already registered %s\n' "$shim"
    exit 0
fi

case $(PATH="$search_path" type -t -- "$name" || true) in
    builtin|keyword|function|alias) fail 73 "preserving the existing shell command $name" ;;
esac
resolved_source=$(readlink -f "$source")
remaining="$search_path:/usr/bin:/bin:/usr/sbin:/sbin"
while [[ -n $remaining ]]; do
    directory=${remaining%%:*}
    if [[ $remaining = *:* ]]; then remaining=${remaining#*:}; else remaining=''; fi
    candidate="${directory:-.}/$name"
    if [[ -f $candidate && -x $candidate ]] || [[ -L $candidate ]]; then
        [[ $(readlink -f "$candidate" || true) == "$resolved_source" ]] || fail 73 "preserving the existing command $candidate"
    fi
done

make_link "$source" "$entry"
added_entry=true
make_link "$runner" "$shim"
added_entry=false
printf 'Registered %s → %s\n' "$shim" "$source"
