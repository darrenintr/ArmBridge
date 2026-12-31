#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")/.."
[[ $(id -u) != 0 && $HOME == /* ]] || exit 77
[[ $# == 0 || ( $# == 1 && $1 == --disable ) ]] || exit 64
directory="$HOME/Library/Services"
service="$directory/ArmBridge.service"
[[ -d "$HOME/Library" && ! -L "$HOME/Library" && -O "$HOME/Library" ]] || exit 73
mkdir -p "$directory"
[[ -O "$directory" && ! -L "$directory" ]] || exit 73
if [[ -e "$service" || -L "$service" ]]; then
    [[ -d "$service" && ! -L "$service" && -O "$service" &&
       $(plutil -extract CFBundleIdentifier raw -o - "$service/Contents/Info.plist") == dev.local.ArmBridge.FinderService ]] || exit 73
    codesign --verify --deep --strict "$service"
    if [[ $# == 1 ]]; then rm -rf "$service"; exit 0; fi
    if cmp -s build/ArmBridge.service/Contents/Info.plist "$service/Contents/Info.plist" &&
       cmp -s build/ArmBridge.service/Contents/MacOS/ArmBridgeService "$service/Contents/MacOS/ArmBridgeService"; then exit 0; fi
    echo 'ArmBridge Finder service already exists. Disable before changing versions.' >&2
    exit 73
fi
[[ $# == 0 ]] || exit 0
[[ -x "$HOME/Library/Application Support/ArmBridge/bin/armbridge" ]] || exit 69
codesign --verify --deep --strict build/ArmBridge.service
scratch=$(mktemp -d "$directory/.armbridge.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
ditto build/ArmBridge.service "$scratch/ArmBridge.service"
codesign --verify --deep --strict "$scratch/ArmBridge.service"
mv -n "$scratch/ArmBridge.service" "$service"
[[ ! -d "$scratch/ArmBridge.service" ]]
