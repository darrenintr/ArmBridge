#!/bin/bash
# Expose only our own commands. Never replace another executable on PATH.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $(id -u) != 0 && $HOME == /* ]] || exit 77
[[ $# == 0 || ( $# == 1 && $1 == --disable ) ]] || exit 64
target="$HOME/.local/bin"
source="$HOME/Library/Application Support/ArmBridge/bin"
names=(armbridge armbridge-run)
for dir in "$HOME/.local" "$target"; do
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        [[ $# == 0 ]] || exit 0
        mkdir -m 755 "$dir"
    fi
    [[ -d "$dir" && -O "$dir" && ! -L "$dir" ]] || exit 73
done
for name in "${names[@]}"; do
    entry="$target/$name"
    if [[ -e "$entry" || -L "$entry" ]]; then
        [[ -L "$entry" && $(readlink "$entry") == "$source/$name" ]] || {
            echo "ArmBridge: preserved other command $entry" >&2
            exit 73
        }
    fi
    if [[ $# == 0 ]]; then
        [[ -x "$source/$name" && -O "$source/$name" && ! -L "$source/$name" ]] || exit 69
        codesign --verify --strict "$source/$name"
    fi
done
for name in "${names[@]}"; do
    entry="$target/$name"
    if [[ $# == 0 ]]; then
        if [[ ! -L "$entry" ]]; then ln -s "$source/$name" "$entry"; fi
    elif [[ -L "$entry" && $(readlink "$entry") == "$source/$name" ]]; then
        unlink "$entry"
    fi
done
