#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
root=$(cd "$(dirname "$0")" && pwd -P)
target="$HOME/.local/bin/brew"
real="$HOME/.local/homebrew/bin/brew"
[[ $(id -u) != 0 && -x "$real" && ! -L "$real" ]] || { echo "需要使用者目錄中的 Homebrew $real" >&2; exit 69; }
[[ $# == 0 || ( $# == 1 && $1 == --disable ) ]] || exit 64
mkdir -p "$HOME/.local/bin"
if [[ -e "$target" || -L "$target" ]]; then
    if [[ -L "$target" || ! -f "$target" || ! -O "$target" ]] ||
       [[ "$(sed -n '2p' "$target")" != '# ArmBridge Homebrew adapter v1' ]]; then
        echo "保留原有檔案 $target" >&2
        exit 73
    fi
fi
stage=$(mktemp "$HOME/.local/bin/.armbridge-brew.XXXXXX")
trap 'rm -f "$stage"' EXIT
if [[ ${1:-} == --disable ]]; then
    printf '%s\n' '#!/bin/sh' '# ArmBridge Homebrew adapter v1' 'exec "$HOME/.local/homebrew/bin/brew" "$@"' >"$stage"
else
    [[ -x "$HOME/Library/Application Support/ArmBridge/bin/armbridge" ]] || { echo '請先執行 Tools/enable.sh' >&2; exit 69; }
    cp "$root/brew.py" "$stage"
fi
chmod 755 "$stage"
mv -f "$stage" "$target"
"$target" --version
echo "brew 入口  $target"
