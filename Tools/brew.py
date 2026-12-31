#!/usr/bin/python3 -I
# ArmBridge Homebrew adapter v1
"""Route simple ARM-only cask installs on Intel macOS to ArmBridge."""
import hashlib
import json
import operator
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

HOME = Path.home()
BREW = HOME / ".local/homebrew/bin/brew"
INSTALLER = HOME / "Library/Application Support/ArmBridge/bin/armbridge"
TOKEN = re.compile(r"[a-z0-9][a-z0-9+._@-]*")
DIGEST = re.compile(r"[0-9a-f]{64}")


class Unsupported(Exception):
    pass


def run_brew(*args):
    return subprocess.check_output([str(BREW), *args], text=True)


def passthrough(args):
    os.execv(BREW, [str(BREW), *args])


def identify(args):
    # Never reinterpret flags, formula selection, third-party taps, local
    # files, multi-package transactions or a cask Homebrew already manages.
    if len(args) not in (2, 3) or args[0] not in ("install", "reinstall"):
        return None
    flags = args[1:-1]
    if flags and flags != ["--cask"]:
        return None
    token = args[-1]
    if not TOKEN.fullmatch(token):
        return None
    try:
        data = json.loads(run_brew("info", "--json=v2", *flags, token))
    except (subprocess.CalledProcessError, ValueError):
        return None
    if data.get("formulae") or len(data.get("casks", [])) != 1:
        return None
    cask = data["casks"][0]
    if (cask.get("tap") != "homebrew/cask" or cask.get("token") != token or
            cask.get("installed") or cask.get("disabled") or cask.get("deprecated")):
        return None
    arch = cask.get("depends_on", {}).get("arch")
    if arch != [{"type": "arm", "bits": 64}]:
        return None
    return cask


def version(text):
    if not isinstance(text, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", text):
        raise Unsupported("無法判讀套件指定的 macOS 版本。")
    return tuple(map(int, (text.split(".") + ["0", "0"])[:3]))


def check_cask(cask):
    deps = cask["depends_on"]
    if (set(deps) - {"macos", "arch"} or cask.get("conflicts_with") or
            cask.get("container") or cask.get("caveats")):
        raise Unsupported("此套件有額外相依項目或安裝條件。")
    ops = {">=": operator.ge, ">": operator.gt, "<=": operator.le,
           "<": operator.lt, "==": operator.eq}
    for op, choices in deps.get("macos", {}).items():
        current = version(platform.mac_ver()[0])
        if (op not in ops or not isinstance(choices, list) or
                not any(ops[op](current, version(choice)) for choice in choices)):
            raise Unsupported("此套件不適用於目前的 macOS 版本。")
    apps = []
    for item in cask["artifacts"]:
        if set(item) in ({"uninstall"}, {"zap"}):
            continue
        if set(item) - {"app", "target"} or not isinstance(item.get("app"), list):
            raise Unsupported("只支援單一 .app，不會執行額外安裝指令、PKG 或背景服務。")
        apps.extend(item["app"])
    if (len(apps) != 1 or not isinstance(apps[0], str) or Path(apps[0]).name != apps[0] or
            not apps[0].endswith(".app") or apps[0].startswith(".") or not apps[0].isprintable()):
        raise Unsupported("套件必須只含一個頂層 .app。")
    url = urlsplit(cask["url"])
    if url.scheme != "https" or not url.hostname or not url.path.lower().endswith((".dmg", ".zip")):
        raise Unsupported("目前只支援直接提供 HTTPS DMG 或 ZIP 的 ARM 套件。")
    if cask.get("sha256") != "no_check" and not DIGEST.fullmatch(cask.get("sha256") or ""):
        raise Unsupported("套件摘要格式無效。")
    return apps[0]


def fetch(cask, directory):
    cache = Path(run_brew("--cache").strip())
    if not cache.is_absolute():
        raise Unsupported("無法辨認 Homebrew 快取。")
    result = run_brew("fetch", "--cask", "--arch=arm", "--verbose", cask["token"])
    files = [Path(line) for line in result.splitlines() if line.startswith("/")]
    if len(files) != 1:
        raise Unsupported("Homebrew 沒有傳回唯一的套件檔案。")
    source = files[0]
    if (source.parent.resolve() != cache.resolve() / "downloads" or source.is_symlink() or
            not source.is_file() or source.suffix.lower() != Path(urlsplit(cask["url"]).path).suffix.lower()):
        raise Unsupported("Homebrew 傳回的下載路徑不符合預期。")
    # Verify the same private snapshot we pass to the archive installer.
    # Preserve macOS quarantine and force download assessment independently.
    image = directory / ("Package" + source.suffix.lower())
    subprocess.run(["/bin/cp", "-p", source, image], check=True)
    if cask["sha256"] != "no_check":
        digest = hashlib.sha256()
        with image.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        if digest.hexdigest() != cask["sha256"]:
            raise Unsupported("下載檔案的 SHA-256 與 Homebrew 不符。")
    else:
        print("ArmBridge  此套件沒有固定 SHA-256，將由 macOS 驗證簽章與公證。", file=sys.stderr)
    return image


def main(args):
    if not BREW.is_file() or BREW.samefile(__file__):
        raise Unsupported(f"找不到獨立的 Homebrew 執行檔 {BREW}")
    if platform.machine() != "x86_64" or not INSTALLER.is_file():
        passthrough(args)
    cask = identify(args)
    if not cask:
        passthrough(args)
    name = check_cask(cask)
    print(f'ArmBridge  {cask["token"]} 僅有 ARM64 版本，透過 Homebrew 下載。', flush=True)
    with tempfile.TemporaryDirectory(prefix="armbridge-brew-") as temporary:
        image = fetch(cask, Path(temporary))
        report = subprocess.check_output([str(INSTALLER), "install", image,
                                          "--downloaded", "--expect-app", name], text=True)
    installed = json.loads(report)
    if installed["status"] not in ("installed", "updated", "current"):
        raise Unsupported("未完成相容版安裝。")
    print("ArmBridge  " + installed["app"])
    print("可在 Finder 雙擊圖示。這份相容版由 ArmBridge 管理，不會列入 brew list。")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode or 1)
    except (OSError, KeyError, ValueError, TypeError, AttributeError, Unsupported) as error:
        print("ArmBridge  " + str(error), file=sys.stderr)
        sys.exit(1)
