#!/bin/bash
# Read only. Never launch guests, inspect personal app data or send a URL.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
dir="$HOME/Applications/ArmBridge"
if launchctl print "gui/$(id -u)/dev.local.ArmBridge.watch" 2>/dev/null | grep -E '^[[:space:]]*state = running$' >/dev/null; then
    echo '自動安裝已啟用'
else
    echo '自動安裝目前沒有運行'
fi
printf '安裝來源資料夾  %s\n' "$dir/Install"
printf '相容版資料夾    %s\n' "$dir"
shopt -s nullglob
rc=0
for app in "$dir"/*.app; do
    [[ -d $app && ! -L $app ]] || continue
    pl="$app/Contents/Info.plist"
    if ! version=$(plutil -extract ArmBridge.Version raw -o - "$pl" 2>/dev/null) || [[ $version != 1 ]]; then continue; fi
    name=$(plutil -extract ArmBridge.Payload raw -o - "$pl" 2>/dev/null || true)
    expected=$(plutil -extract ArmBridge.Guest.CDHash raw -o - "$pl" 2>/dev/null || true)
    original="$app/Contents/Resources/ArmBridgeOriginal/$name"
    if [[ -n $name && $name == *.app && $name != */* && -n $expected && -d $original && ! -L $original ]] &&
        codesign --verify --strict --deep "$app" &&
        codesign --verify --strict --deep "$original" &&
        codesign -dvvv "$original" 2>&1 | grep -Fx "CDHash=$expected" >/dev/null; then
        printf '簽章檢查通過    %s\n' "$app"
        if [[ $(plutil -extract ArmBridge.NoKeychainUI raw -o - "$pl" 2>/dev/null || true) == true ]]; then
            printf '                此相容版已停用傳統鑰匙圈互動視窗\n'
        fi
    else
        printf '請檢查或重新安裝    %s\n' "$app" >&2
        rc=1
    fi
done
exit "$rc"
