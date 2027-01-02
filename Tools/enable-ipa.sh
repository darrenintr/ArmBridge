#!/bin/bash
# Enable the logged-in user's IPA document handler separately from the watcher.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")/.."
[[ $(id -u) != 0 && $HOME == /* ]] || exit 77
apps="$HOME/Applications"
app="$apps/ArmBridge.app"
exe="$app/Contents/MacOS/ArmBridge"
bin="$HOME/Library/Application Support/ArmBridge/bin"
check_app() {
    [[ -d "$1" && -O "$1" && ! -L "$1" &&
       $(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist") == dev.local.ArmBridge.IPAOpener ]] || {
        echo "Unknown app at $1. Keeping it intact." >&2
        exit 73
    }
    codesign --verify --deep --strict "$1"
}
[[ -d "$apps" && -O "$apps" && ! -L "$apps" ]] || exit 73
case "${1:-}" in
    --status|--restore-default) check_app "$app"; exec "$exe" "$1" ;;
    '') [[ $# == 0 ]] || exit 64 ;;
    *) echo 'Usage: Tools/enable-ipa.sh [--status|--restore-default]' >&2; exit 64 ;;
esac
for name in armbridge ArmBridgeIPA; do
    [[ -x "$bin/$name" ]] || { echo 'Run ./build.sh and ./Tools/enable.sh first.' >&2; exit 69; }
    codesign --verify --strict "$bin/$name"
done
check_app build/ArmBridge.app
scratch=$(mktemp -d "$apps/.armbridge-ipa.XXXXXXXX")
trap 'if [[ -d "$scratch/previous" && ! -e "$app" ]]; then mv "$scratch/previous" "$app" || exit 1; fi; rm -rf "$scratch"' EXIT
ditto build/ArmBridge.app "$scratch/new"
check_app "$scratch/new"
if [[ -e "$app" || -L "$app" ]]; then
    check_app "$app"
    mv "$app" "$scratch/previous"
fi
mv -n "$scratch/new" "$app"
[[ ! -e "$scratch/new" ]] || exit 73
check_app "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
"$exe" --make-default
"$exe" --status
