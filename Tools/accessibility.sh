#!/bin/bash
# Identify the actual installed host. A drag from a translated app can
# export the nested guest or an independent copy in SwiftUI's drag cache.
# Never launch it, change privacy decisions, or report trust for this shell.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

reveal=0
if [[ ${1-} == --reveal ]]; then reveal=1; shift; fi
if [[ $# != 1 ]]; then
    echo 'Usage: Tools/accessibility.sh [--reveal] "/path/to/ArmBridge/App.app"' >&2
    exit 64
fi
reject() {
    echo '請選取已安裝的 ArmBridge 外層相容版。無法驗證這份程式，未開啟設定。' >&2
    exit 65
}
input=${1%/}
[[ -d $input && ! -L $input && $input == *.app ]] || reject
app=$(cd -- "$input" && pwd -P) || reject
[[ $app != */Contents/Resources/ArmBridgeOriginal/* && $app != */Contents/Helpers/ArmBridgeApps/* ]] || reject
pl="$app/Contents/Info.plist"
field() { plutil -extract "$1" raw -o - "$pl" 2>/dev/null; }
[[ $(field ArmBridge.Version) == 1 && $(field CFBundleExecutable) == ArmBridgeHost &&
   $(field ArmBridge.Embedded) != true ]] || reject
host=$(field CFBundleIdentifier) || reject
guest=$(field ArmBridge.Guest.ID) || reject
team=$(field ArmBridge.Guest.Team) || reject
name=$(field ArmBridge.Payload) || reject
[[ $name == *.app && $name != */* && -n $guest ]] || reject
expected=$(printf '%s/%s' "$team" "$guest" | shasum -a 256 | cut -c1-24)
[[ $host == "dev.local.ArmBridge.app.$expected" ]] || reject
payload="$app/Contents/Resources/ArmBridgeOriginal/$name"
[[ -d $payload && ! -L $payload ]] || reject
codesign --verify --deep --strict "$app" || reject
codesign --verify --deep --strict "$payload" || reject
hash=$(field ArmBridge.Guest.CDHash) || reject
codesign -dvvv "$payload" 2>&1 | grep -Fx "CDHash=$hash" >/dev/null || reject
printf '相容版路徑  %s\n相容版識別碼  %s\n內層原版識別碼  %s\n' "$app" "$host" "$guest"
echo '如信任這份程式，請在「輔助使用」按 ＋，用 ⇧⌘G 選取上述路徑。請勿從程式內拖放圖示。'
echo '這只核對安裝檔，並未檢查或修改授權。'
if (( reveal )); then
    open -R "$app"
    open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
fi
