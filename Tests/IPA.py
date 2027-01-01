"""Check local IPA staging, policy, installation and an actual UIKit launch."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "build/bin/armbridge"


def run(*args, expect=0):
    p = subprocess.run(args, capture_output=True, text=True, timeout=45)
    if p.returncode != expect:
        raise AssertionError((args, p.returncode, p.stdout, p.stderr))
    return p.stdout


def fixture(d):
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    binary = d / "Probe"
    run("xcrun", "clang", "-target", "arm64-apple-ios18.0", "-isysroot", sdk,
        "-O2", "-fobjc-arc", "-framework", "UIKit", "-framework", "Foundation",
        ROOT / "Tests/IPA.m", "-o", binary)
    return binary.read_bytes()


def altered(data, command, field, value):
    modified = bytearray(data)
    offset = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        cmd, size = struct.unpack_from("<II", data, offset)
        if cmd == command:
            struct.pack_into("<I", modified, offset + field, value)
            return modified
        offset += size
    raise AssertionError(f"absent load command {command}")


def test(d):
    data = fixture(d)
    src = d / "iPad development.IPA"
    out = d / "Installed"
    name = "IPA Fixture.app"
    root = "Payload/" + name + "/"
    app = out / name
    info = dict(CFBundleIdentifier="dev.local.ArmBridge.IPA." + d.name,
                CFBundleExecutable="Probe", CFBundlePackageType="APPL",
                CFBundleVersion="1", CFBundleSupportedPlatforms=["iPhoneOS"],
                UIDeviceFamily=[2], MinimumOSVersion="18.0",
                LSEnvironment={"UNTRUSTED_INPUT": "NO"},
                CFBundleURLTypes=[{"CFBundleURLSchemes": ["test-ipa"]}])

    def pack(binary=data, extra=None, **overrides):
        with zipfile.ZipFile(src, "w") as z:
            z.writestr("Payload/", b"")
            z.writestr(root + "Info.plist", plistlib.dumps(dict(info, **overrides)))
            z.writestr(root + "Probe", binary)
            z.writestr(root + "Fixture.txt", b"IPA resource")
            z.writestr(root + "PlugIns/Widget.appex/Widget", b"ignored")
            if extra is not None:
                z.writestr(extra, b"unused")

    def install(*flags, expect=0):
        result = run(CLI, "install", src, "--destination", out, *flags, expect=expect)
        if not expect:
            return json.loads(result)["status"]

    link = zipfile.ZipInfo(root + "link")
    link.external_attr = 0o120777 << 16
    for extra in (link, root + "../other", "Payload/Second.app/Info.plist", root + "PROBE",
                  root + "Frameworks/Example.dylib", root + "_CodeSignature/CodeResources",
                  root + "embedded.mobileprovision", root + "ArmBridgeOriginal/bad", "Outside.app/file"):
        pack(extra=extra)
        install(expect=65)
    for binary in (altered(data, 0x2c, 16, 1), altered(data, 0x32, 8, 7),
                   altered(data, 0x32, 8, 1), altered(data, 0x32, 8, 6), b"bad"):
        pack(binary)
        install(expect=65)
    pack(CFBundleExecutable="../Probe")
    install(expect=65)
    pack(CFBundleSupportedPlatforms=["iPhoneSimulator"])
    install(expect=65)
    pack(MinimumOSVersion="99.0")
    install(expect=65)
    run("codesign", "-s", "-", d / "Probe")
    pack((d / "Probe").read_bytes())
    install(expect=65)
    pack()
    install("--downloaded", expect=65)
    assert not out.exists()
    assert not (d / "other").exists()
    print("PASS: IPA structural, signature, download, encryption and device checks")

    before = hashlib.sha256(src.read_bytes()).digest()
    result = json.loads(run(CLI, "inspect", src))
    assert result["route"] == "hao-ios" and result["architecture"] == "arm64"
    assert install() == "installed"
    assert install() == "current"
    assert hashlib.sha256(src.read_bytes()).digest() == before
    run("codesign", "--verify", "--strict", "--deep", app)
    contents = app / "Contents"
    outer = plistlib.loads((contents / "Info.plist").read_bytes())
    assert outer["LSEnvironment"] == {"OBJC_DISABLE_TAG_OBFUSCATION": "YES"}
    assert not any(k in outer for k in ("CFBundleURLTypes", "LSRequiresIPhoneOS"))
    assert not list(app.rglob("*.appex"))
    guest = contents / "Resources/ArmBridgeOriginal" / name
    assert "platform IOS" in run("xcrun", "vtool", "-show-build", guest / "Contents/MacOS/Probe")
    assert "platform MACCATALYST" in run("xcrun", "vtool", "-show-build", contents / "MacOS/ArmBridgeHost")
    assert json.loads(run(CLI, "inspect", guest, expect=65))["route"] == "unsupported"
    print("PASS: original archive unchanged, signed iOS guest, distinct Catalyst host, idempotent install")

    pack(CFBundleVersion="2")
    install("--automatic", expect=77)
    assert install() == "updated"
    log = d / "scene.log"
    run("/usr/bin/open", "-n", "-g", "-W", "--stderr", log, app)
    assert "PASS: iPhoneOS ARM64 UIKit scene" in log.read_text(), log.read_text()[-1200:]
    print(log.read_text().split("PASS:")[-1].strip(), "PASS")
    (contents / "Resources/Fixture.txt").write_text("changed")
    run(contents / "MacOS/ArmBridgeHost", expect=65)
    install(expect=73)
    print("PASS: updated app, rejected unattended replacement and detected modified resources")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="ipa-test-", dir=ROOT / "build") as tmp:
        test(Path(tmp))
