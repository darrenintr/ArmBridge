"""Stage one Mac ZIP or a local development IPA in a private directory."""
import os
from pathlib import Path
import plistlib
import posixpath
import shutil
import stat
import sys
import unicodedata
import zipfile

MAX_BYTES = 4 * 1024 ** 3
MAX_ENTRIES = 100_000
IPA_EXPORT_DIRS = {"SwiftSupport", "Symbols", "BCSymbolMaps", "WatchKitSupport2", "OnDemandResources", "META-INF"}
IPA_EXPORT_FILES = {"iTunesMetadata.plist", "iTunesArtwork"}


def stage_ios(app):
    # Keep the flat device layout. @executable_path, @loader_path and
    # framework resources must refer to the same files they did on iOS.
    info = app / "Info.plist"
    if not info.is_file() or not 0 < info.stat().st_size <= 4 * 1024**2:
        raise ValueError("missing or oversized IPA Info.plist")
    pl = plistlib.loads(info.read_bytes())
    exe = pl.get("CFBundleExecutable") if isinstance(pl, dict) else None
    if (not isinstance(exe, str) or not exe or exe in (".", "..", "Info.plist") or
            "/" in exe or "\\" in exe or not exe.isprintable() or not (app / exe).is_file()):
        raise ValueError("invalid iOS executable name")
    if pl.get("CFBundlePackageType") != "APPL" or pl.get("CFBundleSupportedPlatforms", ["iPhoneOS"]) != ["iPhoneOS"]:
        raise ValueError("expected an iPhoneOS device application")
    entries = list(app.iterdir())
    if not any(p.name == exe for p in entries):
        raise ValueError("iOS executable name does not match the archive")
    for item in entries:
        if item.name.casefold() in {"contents", "armbridgeoriginal", "embedded.mobileprovision",
                                   "sc_info", "_masreceipt", "hao-license.txt", "hao-notice.md"}:
            raise ValueError("IPA 主程式含有不支援的項目：" + item.name)
    if not any(p.name == "Info.plist" for p in entries):
        raise ValueError("invalid IPA Info.plist name")
    (app / exe).chmod(0o755)
    for item in entries:
        if item.name.casefold() in {"plugins", "watch", "appclips", "extensions"}:
            # Companion executables have independent lifecycles. Never
            # change an existing signed bundle to omit a sealed resource.
            if not item.is_dir():
                raise ValueError(item.name + " 必須是目錄。")
            if (app / "_CodeSignature").exists():
                # Leave sealed resources in the verified inner bundle. The
                # installer excludes companions from the Catalyst host.
                continue
            shutil.rmtree(item)
            print("ArmBridge: skipped iOS " + item.name, file=sys.stderr)


def unpack(source, dest):
    ios = source.suffix.lower() == ".ipa"
    with os.fdopen(
            os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= MAX_BYTES:
            raise ValueError("invalid ZIP size or type")
        with zipfile.ZipFile(stream) as archive:
            files = archive.infolist()
            if len(files) > MAX_ENTRIES or sum(f.file_size for f in files) > MAX_BYTES:
                raise ValueError("ZIP exceeds size limit")
            if sum(f.file_size for f in files) + 128 * 1024**2 > shutil.disk_usage(dest).free:
                raise ValueError("insufficient space to stage ZIP")
            app, seen, links = None, set(), []
            for f in files:
                name = f.filename.rstrip("/") if f.is_dir() else f.filename
                parts = name.split("/")
                if (f.flag_bits & 1 or f.orig_filename != f.filename or "\\" in name or
                        any(not p or p in (".", "..") or not p.isprintable() for p in parts)):
                    raise ValueError("unsupported ZIP member")
                if parts[0] in ("__MACOSX", ".DS_Store"):
                    continue
                mode = f.external_attr >> 16
                if ios:
                    # Export sidecars and empty markers beside the app are
                    # never extracted, nor are they candidates for the app.
                    # They still count towards the archive limits above.
                    if ((parts[0] in IPA_EXPORT_DIRS and (len(parts) > 1 or f.is_dir())) or
                            (len(parts) == 1 and parts[0] in IPA_EXPORT_FILES and not f.is_dir()) or
                            (parts == ["Payload", ".DS_Store"] and not f.is_dir())):
                        continue
                    if parts == ["Payload"] and f.is_dir() and not f.file_size:
                        continue
                    if parts[0] != "Payload" or len(parts) < 2:
                        raise ValueError("IPA 的 Payload 以外有不支援的項目：" + parts[0])
                    parts = parts[1:]
                    if (len(parts) == 1 and not parts[0].casefold().endswith(".app") and
                            not f.is_dir() and not f.file_size and not (mode & 0o6111) and
                            stat.S_IFMT(mode) in (0, stat.S_IFREG)):
                        continue
                if not parts[0].endswith(".app") or parts[0].startswith("."):
                    if ios:
                        raise ValueError("Payload 內有不支援的項目：" + parts[0])
                    raise ValueError("expected a single top-level app")
                if app and parts[0] != app:
                    if ios:
                        raise ValueError("Payload 內含多個 .app，無法確定主程式。")
                    raise ValueError("expected a single top-level app")
                app = parts[0]
                key = unicodedata.normalize("NFD", name).casefold()
                if key in seen:
                    raise ValueError("duplicate ZIP member")
                seen.add(key)
                path = dest.joinpath(*parts)
                if f.is_dir():
                    # Some IPA exporters set regular-file mode on empty ZIP
                    # directory entries. Only a trailing slash creates a dir.
                    if f.file_size or not (stat.S_IFMT(mode) in (0, stat.S_IFDIR) or
                                          (ios and stat.S_ISREG(mode))):
                        raise ValueError("invalid directory")
                    path.mkdir(parents=True, exist_ok=True)
                    continue
                path.parent.mkdir(parents=True, exist_ok=True)
                if stat.S_ISLNK(mode):
                    if ios:
                        raise ValueError("links are not supported in IPAs")
                    if f.file_size > 4096:
                        raise ValueError("invalid link")
                    link = archive.read(f).decode("utf-8")
                    if not link or link.startswith("/") or not link.isprintable() or "\\" in link:
                        raise ValueError("invalid link target")
                    # Relative framework symlinks are common. No '..' components:
                    # lexical checks alone cannot constrain chains of links.
                    if ".." in link.split("/") or not posixpath.normpath(posixpath.join(
                            posixpath.dirname(name), link)).startswith(app + "/"):
                        raise ValueError("link leaves its bundle")
                    links.append((path, link))
                    continue
                if stat.S_IFMT(mode) not in (0, stat.S_IFREG) or (mode & 0o6000):
                    raise ValueError("invalid file mode")
                with archive.open(f) as inp, path.open("xb") as out:
                    shutil.copyfileobj(inp, out, length=256 * 1024)
                    if out.tell() != f.file_size:
                        raise ValueError("inconsistent ZIP entry size")
                path.chmod(0o755 if mode & 0o111 else 0o644)
            if ios and app:
                stage_ios(dest / app)
            if not app or not (dest / app / ("Info.plist" if ios else "Contents/Info.plist")).is_file():
                raise ValueError("no app bundle in ZIP")
            # Never extract through a link. Install links only after file writes.
            for path, link in links:
                path.symlink_to(link)
            for path, _ in links:
                path.resolve(strict=True).relative_to(dest / app)
            after = os.fstat(stream.fileno())
            if (info.st_ctime_ns, info.st_size) != (after.st_ctime_ns, after.st_size):
                raise ValueError("ZIP changed during extraction")


if __name__ == "__main__":
    try:
        target = Path(sys.argv[2]).resolve(strict=True)
        if (target.stat().st_uid != os.getuid() or target.stat().st_mode & 0o077 or
                any(target.iterdir())):
            raise ValueError("destination must be private and empty")
        unpack(Path(sys.argv[1]), target)
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, plistlib.InvalidFileException, EOFError) as error:
        sys.exit(f"ArmBridge ZIP: {error}")
