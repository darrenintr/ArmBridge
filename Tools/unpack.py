"""Unpack a single macOS app into an empty private staging area."""
import os
from pathlib import Path
import posixpath
import shutil
import stat
import sys
import unicodedata
import zipfile

MAX_BYTES = 4 * 1024 ** 3
MAX_ENTRIES = 100_000


def unpack(source, dest):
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
                if not parts[0].endswith(".app") or parts[0].startswith(".") or parts[0] != (app or parts[0]):
                    raise ValueError("expected a single top-level app")
                app = parts[0]
                key = unicodedata.normalize("NFD", name).casefold()
                if key in seen:
                    raise ValueError("duplicate ZIP member")
                seen.add(key)
                mode = f.external_attr >> 16
                path = dest.joinpath(*parts)
                if f.is_dir():
                    if stat.S_IFMT(mode) not in (0, stat.S_IFDIR) or f.file_size:
                        raise ValueError("invalid directory")
                    path.mkdir(parents=True, exist_ok=True)
                    continue
                path.parent.mkdir(parents=True, exist_ok=True)
                if stat.S_ISLNK(mode):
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
            if not app or not (dest / app / "Contents/Info.plist").is_file():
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
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, EOFError) as error:
        sys.exit(f"ArmBridge ZIP: {error}")
