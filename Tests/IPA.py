"""Check local IPA staging, policy, installation and an actual UIKit launch."""
import hashlib
import json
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
        "-O2", "-fobjc-arc", "-framework", "UIKit", "-framework", "Foundation", "-framework", "CoreFoundation",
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
                  root + "embedded.mobileprovision", root + "ArmBridgeOriginal/bad", "Outside.app/file",
                  "Payload/nonempty", "META-INF/../outside"):
        pack(extra=extra)
        install(expect=65)
    for entry_name, mode in (("Payload/marker", 0o100755), ("Payload/marker", 0o120644),
                             ("Payload/Other.app", 0o100644), (root + "invalid/", 0o120755)):
        pack()
        entry = zipfile.ZipInfo(entry_name)
        entry.external_attr = mode << 16
        with zipfile.ZipFile(src, "a") as z:
            z.writestr(entry, b"")
        install(expect=65)
    for binary in (altered(data, 0x2c, 16, 1), altered(data, 0x32, 8, 7),
                   altered(data, 0x32, 8, 1), altered(data, 0x32, 8, 6), b"bad"):
        pack(binary)
        install(expect=65)
    pack(CFBundleExecutable="../Probe")
    install(expect=65)
    pack(CFBundleSupportedPlatforms=["iPhoneSimulator"])
    install(expect=65)
    pack(UIDeviceFamily=[3])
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

    # ZIP metadata, empty top-level markers and slash-terminated directories
    # tagged as regular files should not change the app or be installed.
    with zipfile.ZipFile(src, "a") as z:
        z.writestr("META-INF/com.apple.ZipMetadata.plist", b"export metadata")
        z.writestr("Payload/empty-marker", b"")
        directory = zipfile.ZipInfo(root)
        directory.external_attr = 0o100755 << 16
        z.writestr(directory, b"")
    before = hashlib.sha256(src.read_bytes()).digest()
    result = json.loads(run(CLI, "inspect", src))
    assert result["route"] == "hao-ios" and result["architecture"] == "arm64"
    assert result["sourceSigning"] == "unsigned" and result["deviceFamilies"] == [2]
    assert result["embeddedLibraries"] == []
    assert install() == "installed"
    assert install() == "current"
    assert hashlib.sha256(src.read_bytes()).digest() == before
    run("codesign", "--verify", "--strict", "--deep", app)
    contents = app / "Contents"
    outer = plistlib.loads((contents / "Info.plist").read_bytes())
    assert outer["LSEnvironment"] == {"OBJC_DISABLE_TAG_OBFUSCATION": "YES"}
    assert not any(k in outer for k in ("CFBundleURLTypes", "LSRequiresIPhoneOS"))
    assert not list(app.rglob("*.appex"))
    assert not list(app.rglob("META-INF")) and not list(app.rglob("empty-marker"))
    guest = contents / "Resources/ArmBridgeOriginal" / name
    assert "platform IOS" in run("xcrun", "vtool", "-show-build", guest / "Probe")
    assert "platform MACCATALYST" in run("xcrun", "vtool", "-show-build", contents / "MacOS/ArmBridgeHost")
    run(ROOT / "build/bin/hao", "--arm-app", "--", guest / "Probe", expect=126)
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


def archive(src, app):
    with zipfile.ZipFile(src, "w", compression=zipfile.ZIP_DEFLATED) as z:
        for p in sorted(app.rglob("*")):
            if p.is_file():
                z.write(p, "Payload/" + str(p.relative_to(app.parent)))
        z.writestr("SwiftSupport/iphoneos/libswiftCore.dylib", b"ignored export copy")
        z.writestr("Symbols/Example.symbols", b"ignored symbols")
        z.writestr("iTunesMetadata.plist", b"ignored metadata")
        z.writestr("Payload/.DS_Store", b"ignored metadata")


def launch(app, marker):
    log = app.parent / (app.stem + ".log")
    log.write_text("")
    run("/usr/bin/open", "-g", "-n", "-W", "--stderr", log, app)
    data = log.read_text(errors="replace")
    assert "PASS: " + marker in data, data[-2000:]
    print("PASS:", marker, flush=True)


def libraries(d):
    app = d / "Phone Kit.app"
    lib = app / "Frameworks"
    fw = lib / "ProbeKit.framework"
    fw.mkdir(parents=True)
    leaf = lib / "libProbeLeaf.dylib"
    main = app / "PhoneKit"
    src = d / "Libraries.ipa"
    out = d / "Installed"
    installed = out / app.name
    inner = installed / "Contents/Resources/ArmBridgeOriginal" / app.name
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    clang = ["xcrun", "clang", "-target", "arm64-apple-ios18.0", "-isysroot", sdk, "-O2"]
    info = dict(CFBundleIdentifier="dev.local.ArmBridge.IPA." + d.name,
                CFBundleExecutable=main.name, CFBundlePackageType="APPL", CFBundleDisplayName="Phone Library",
                CFBundleVersion="1", UIDeviceFamily=[1], MinimumOSVersion="18.0")
    info["UISupportedInterfaceOrientations~iphone"] = ["UIInterfaceOrientationPortrait"]
    info["UISupportedInterfaceOrientations~ipad"] = ["UIInterfaceOrientationLandscapeLeft"]
    (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    (app / "Fixture.txt").write_text("IPA resource")
    fw_info = fw / "Info.plist"
    minimal = dict(CFBundleIdentifier="dev.local.ArmBridge.IPA.Kit",
                   CFBundleExecutable="ProbeKit", CFBundleVersion="1")
    fw_info.write_bytes(plistlib.dumps(dict(minimal, CFBundlePackageType="FMWK",
                                         CFBundleSupportedPlatforms=["iPhoneOS"])))
    (fw / "Message.txt").write_text("kit resource")
    (d / "Leaf.c").write_text("static int x; __attribute__((constructor)) static void init(void) {x=40;} int ipaLeaf(void) {return x;}")
    half = d / "Half.o"
    run("xcrun", "swiftc", "-target", "arm64-apple-ios18.0", "-sdk", sdk, "-O", "-parse-as-library",
        "-c", ROOT / "Tests/IPAFloat16.swift", "-o", half)
    run(*clang, "-dynamiclib", d / "Leaf.c", "-install_name", "@loader_path/../" + leaf.name, "-o", leaf)
    run(*clang, "-dynamiclib", "-fobjc-arc", ROOT / "Tests/IPALibrary.m", leaf,
        "-install_name", "@rpath/ProbeKit.framework/ProbeKit", "-framework", "Foundation", "-o", fw / "ProbeKit")
    run(*clang, "-fobjc-arc", "-DIPA_LIBRARIES", ROOT / "Tests/IPA.m", ROOT / "Tests/IPADeviceGL.m",
        ROOT / "Tests/IPADeviceGLFixed.m",
        ROOT / "Tests/IPADeviceABI.m", ROOT / "Tests/IPAFloat16.c", half, "-L" + sdk + "/usr/lib/swift", "-lswiftCore", "-lswiftsimd",
        "-framework", "SceneKit", "-framework", "CoreMedia",
        "-framework", "CoreText", "-framework", "Vision", "-framework", "AVFoundation",
        fw / "ProbeKit", "-framework", "OpenGLES", "-framework", "CoreVideo", "-framework", "Metal",
        "-framework", "GLKit", "-framework", "QuartzCore", "-framework", "CoreGraphics", "-framework", "CoreFoundation",
        "-framework", "UIKit", "-framework", "Foundation", "-Wl,-rpath,@executable_path/Frameworks", "-o", main)

    def install(expect=0):
        archive(src, app)
        before = src.read_bytes()
        result = run(CLI, "install", src, "--destination", out, expect=expect)
        assert before == src.read_bytes()
        if not expect:
            run("codesign", "--verify", "--deep", "--strict", installed)
            return json.loads(result)["status"]

    def reject_framework(reason):
        install(expect=65)
        result = json.loads(run(CLI, "inspect", src, expect=65))
        assert result["route"] == "unsupported" and fw.name in result["reason"], result
        assert reason in result["reason"], result

    archive(src, app)
    assert json.loads(run(CLI, "inspect", src))["route"] == "hao-ios"
    for key, value in (("CFBundlePackageType", "APPL"), ("CFBundlePackageType", ""),
                       ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]), ("CFBundleExecutable", "Other")):
        fw_info.write_bytes(plistlib.dumps({**minimal, key: value}))
        reject_framework(key)
    # Missing metadata must still take the full Mach-O and signature checks.
    fw_info.write_bytes(plistlib.dumps(minimal))
    for extra in ("embedded.mobileprovision", "SC_Info/data", "Frameworks/file"):
        p = fw / extra
        p.parent.mkdir(exist_ok=True)
        p.write_bytes(b"invalid")
        reject_framework(extra.split("/")[0])
        p.unlink()
        if p.parent != fw:
            p.parent.rmdir()
    for path in [leaf, fw / "ProbeKit"]:
        saved = path.read_bytes()
        for bad in [altered(saved, 0x2c, 16, 1), altered(saved, 0x32, 8, 7),
                    altered(saved, 0x32, 8, 6), main.read_bytes(), b"invalid"]:
            path.write_bytes(bad)
            install(expect=65)
            result = json.loads(run(CLI, "inspect", src, expect=65))
            assert result["route"] == "unsupported" and path.stem in result["reason"]
        path.write_bytes(saved)
    assert not out.exists()
    for extra in ("Watch/Demo.app/Test", "PlugIns/Widget.appex/Test", "AppClips/Clip.app/Test", "Extensions/Test"):
        p = app / extra
        p.parent.mkdir(parents=True)
        p.write_bytes(b"ignored")
    assert install() == "installed"
    assert install() == "current"
    result = json.loads(run(CLI, "inspect", src))
    assert result["embeddedLibraries"] == ["Frameworks/ProbeKit.framework", "Frameworks/libProbeLeaf.dylib"]
    assert result["deviceFamilies"] == [1] and result["hostInterface"] == "iPad"
    assert (inner / fw_info.relative_to(app)).read_bytes() == fw_info.read_bytes()
    outer = plistlib.loads((installed / "Contents/Info.plist").read_bytes())
    assert outer["CFBundleDisplayName"] == "Phone Library"
    assert outer["UISupportedInterfaceOrientations"] == info["UISupportedInterfaceOrientations~iphone"]
    assert "UISupportedInterfaceOrientations~ipad" not in outer
    assert not (installed / "Contents/Frameworks").exists()
    assert not (installed / "Contents/Resources/Frameworks").exists()
    for sidecar in ["Watch", "PlugIns", "AppClips", "Extensions", "SwiftSupport", "Symbols", "iTunesMetadata.plist"]:
        assert not list(installed.rglob(sidecar))
    for item in (fw, leaf):
        run("codesign", "--verify", "--strict", inner / item.relative_to(app))
    launch(installed, "iPhone-only IPA with ARM64 framework, resource and transitive dylib")
    print("PASS: minimal framework plist preserved, conflicting metadata and nested content rejected")
    # Sign a second, complete development bundle using the local ad-hoc
    # identity. Input signatures and code bytes must survive unchanged.
    for extra in ("Watch", "PlugIns", "AppClips", "Extensions"):
        (app / extra).rename(d / extra)
    extension = app / "PlugIns/Example.appex"
    extension.mkdir(parents=True)
    (d / "Extension.c").write_text("int main(void) {return 0;}")
    run(*clang, "-fapplication-extension", d / "Extension.c", "-o", extension / "Example")
    (extension / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=info["CFBundleIdentifier"] + ".Example", CFBundleExecutable="Example",
        CFBundlePackageType="XPC!", CFBundleVersion="1",
        NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})))
    (extension / "Fixture.txt").write_text("sealed extension")
    info["CFBundleVersion"] = "2"
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    for item in (extension, leaf, fw, app):
        run("codesign", "--sign", "-", "--timestamp=none", item)
    assert install() == "updated"
    assert json.loads(run(CLI, "inspect", src))["sourceSigning"] == "ad-hoc"
    for item in app.rglob("*"):
        if item.is_file():
            assert item.read_bytes() == (inner / item.relative_to(app)).read_bytes()
    launch(installed, "iPhone-only IPA with ARM64 framework, resource and transitive dylib")
    assert not (installed / "Contents/PlugIns").exists()
    assert not (installed / "Contents/Resources/PlugIns").exists()
    (extension / "Fixture.txt").write_text("changed")
    install(expect=65)
    assert (inner / "PlugIns/Example.appex/Fixture.txt").read_text() == "sealed extension"
    (extension / "Fixture.txt").write_text("sealed extension")
    run("codesign", "--verify", "--deep", "--strict", app)
    (fw / "Message.txt").write_text("corrupt")
    install(expect=65)
    run("codesign", "--verify", "--deep", "--strict", installed)
    assert (inner / "Frameworks/ProbeKit.framework/Message.txt").read_text() == "kit resource"
    (inner / "Frameworks/ProbeKit.framework/Message.txt").write_text("tampered")
    run(installed / "Contents/MacOS/ArmBridgeHost", expect=65)
    print("PASS: embedded code checks, preserved sealed bundle and rejection of modified framework resources")


def swiftui(d):
    app = d / "SwiftPhone.app"
    app.mkdir()
    src = d / "SwiftPhone.ipa"
    out = d / "Installed"
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    swift = ["xcrun", "swiftc", "-target", "arm64-apple-ios18.0", "-sdk", sdk, "-O", "-parse-as-library"]
    module = d / "Support.swift"
    module.write_text('public func fixtureTitle() -> String { "Swift module loaded" }')
    lib = app / "SwiftPhone.debug.dylib"
    run(*swift, "-emit-library", "-emit-module", "-emit-module-path", d / "FixtureSupport.swiftmodule",
        "-module-name", "FixtureSupport", module, "-Xlinker", "-install_name", "-Xlinker",
        "@rpath/" + lib.name, "-o", lib)
    run(*swift, ROOT / "Tests/IPASwiftUI.swift", "-I", d, lib, "-Xlinker", "-rpath",
        "-Xlinker", "@executable_path", "-o", app / "SwiftPhone")
    info = dict(CFBundleIdentifier="dev.local.ArmBridge.Swift." + d.name, CFBundleExecutable="SwiftPhone",
                CFBundlePackageType="APPL", CFBundleVersion="1", UIDeviceFamily=[1],
                CFBundleSupportedPlatforms=["iPhoneOS"],
                UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False})
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    archive(src, app)
    run(CLI, "install", src, "--destination", out)
    assert not (out / app.name / "Contents/Resources" / lib.name).exists()
    launch(out / app.name, "SwiftUI window and adjacent Swift dylib")


def fat_device(d):
    arm = fixture(d)
    main = d / "Probe"
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    run("xcrun", "clang", "-target", "arm64e-apple-ios18.0", "-isysroot", sdk,
        "-O2", "-fobjc-arc", "-framework", "UIKit", "-framework", "Foundation", "-framework", "CoreFoundation",
        ROOT / "Tests/IPA.m", "-o", d / "ProbeE")
    app = d / "Universal.app"
    app.mkdir()
    src = d / "Universal.ipa"
    out = d / "Installed"
    (app / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier="dev.local.ArmBridge.Universal." + d.name, CFBundleExecutable="Probe",
        CFBundlePackageType="APPL", CFBundleVersion="1", UIDeviceFamily=[1, 2])))
    (app / "Fixture.txt").write_text("IPA resource")
    # Reject invalid slices even when HAO would prefer the other CPU.
    for data in (altered(arm, 0x2c, 16, 1), altered(arm, 0x32, 8, 7), arm):
        main.write_bytes(data)
        run("xcrun", "lipo", "-create", main, d / "ProbeE", "-output", app / "Probe")
        archive(src, app)
        if data != arm:
            run(CLI, "install", src, "--destination", out, expect=65)
            assert not out.exists()
    result = json.loads(run(CLI, "inspect", src))
    assert result["architecture"] == "arm64e" and result["route"] == "hao-ios"
    run(CLI, "install", src, "--destination", out)
    launch(out / app.name, "iPhoneOS ARM64 UIKit scene")
    print("PASS: ARM64 + ARM64e device binary and validation of unselected slices")


def activities(d):
    app = d / "Activities.app"
    app.mkdir()
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    run("xcrun", "swiftc", "-target", "arm64-apple-ios18.0", "-sdk", sdk, "-O", "-parse-as-library",
        ROOT / "Tests/IPAActivities.swift", "-o", app / "Activities")
    for enabled, marker in [(False, "undeclared local activity rejected"),
                            (True, "local activity lifecycle and remote push rejection")]:
        info = dict(CFBundleIdentifier="dev.local.ArmBridge.Activities." + d.name, CFBundleExecutable="Activities",
                    CFBundlePackageType="APPL", CFBundleVersion="1", UIDeviceFamily=[1, 2],
                    CFBundleSupportedPlatforms=["iPhoneOS"])
        if enabled:
            info["NSSupportsLiveActivities"] = True
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        src = d / "Activities.ipa"
        archive(src, app)
        run(CLI, "install", src, "--destination", d / "Installed")
        launch(d / "Installed" / app.name, marker)


def accelerate(d):
    app = d / "AccelerateTest.app"
    app.mkdir()
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    binary = app / "AccelerateTest"
    run("xcrun", "swiftc", "-target", "arm64-apple-ios18.0", "-sdk", sdk, "-Onone", "-parse-as-library",
        ROOT / "Tests/IPAAccelerate.swift", "-o", binary)
    imports = [s for s in run("xcrun", "nm", "-u", binary).splitlines()
               if "_$s10Accelerate4vDSP" in s and "Float16" in s]
    assert len(imports) == 4, imports
    info = dict(CFBundleIdentifier="dev.local.ArmBridge.AccelerateTest." + d.name, CFBundleExecutable=binary.name,
                CFBundlePackageType="APPL", CFBundleVersion="1", UIDeviceFamily=[1, 2],
                CFBundleSupportedPlatforms=["iPhoneOS"])
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    src = d / "AccelerateTest.ipa"
    archive(src, app)
    run(CLI, "install", src, "--destination", d / "Installed")
    launch(d / "Installed" / app.name, "Accelerate binary16 array and mutable buffer conversions")


def swift_adapters(d):
    # A symbol implemented by another image or sharing a mangled prefix
    # must not count as coverage for the requested dependency.
    probe = d / "probe"
    sdk = run("xcrun", "--sdk", "macosx", "--show-sdk-path").strip()
    run("xcrun", "clang", "-target", "x86_64-apple-ios18.0-macabi", "-O2", "-isysroot", sdk,
        ROOT / "Tools/IPAProbe.c", "-o", probe)
    scalar = "_$ss7Float16V10bitPatterns6UInt16Vvg"
    vector = "_$s4simd4sqrtys5SIMD8Vys7Float16VGAGF"
    convert = "_$s10Accelerate4vDSPO14floatToFloat16ySays0E0VGxAA0A6BufferRzSf7ElementRtzlFZ"
    names = [scalar, vector, convert, scalar + "X", vector + "X", convert + "X", "_$ss7Float16V6_valueBf16_vM_extra"]
    for library, expected in (("libswiftCore", scalar), ("libswiftsimd", vector), ("libswiftAccelerate", convert)):
        result = subprocess.run([probe, CLI.parent / "libhao.dylib", f"/usr/lib/swift/{library}.dylib"],
                                input="\n".join(names) + "\n", capture_output=True, text=True,
                                timeout=30, check=True)
        assert result.stdout.splitlines() == [expected], (library, result.stdout, result.stderr)
    print("PASS: Swift adapter lookup respects image and exact symbol")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="ipa-probe-", dir=ROOT / "build") as tmp:
        swift_adapters(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-accelerate-", dir=ROOT / "build") as tmp:
        accelerate(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-test-", dir=ROOT / "build") as tmp:
        test(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-libs-", dir=ROOT / "build") as tmp:
        libraries(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-fat-", dir=ROOT / "build") as tmp:
        fat_device(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-swift-", dir=ROOT / "build") as tmp:
        swiftui(Path(tmp))
    with tempfile.TemporaryDirectory(prefix="ipa-activities-", dir=ROOT / "build") as tmp:
        activities(Path(tmp))
