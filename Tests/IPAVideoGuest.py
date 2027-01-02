"""Package a video test as an ARM64 iPad IPA and compare with AVAssetReader."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def test(directory, source):
    app = directory / "Decoder.app"
    app.mkdir()
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    cmd = ["xcrun", "clang", "-target", "arm64-apple-ios18.0", "-isysroot", sdk, "-O2", "-fobjc-arc",
           ROOT / "Tests/IPAVideo.m", "-o", app / "Probe"]
    for name in ("Foundation", "Metal", "AVFoundation", "VideoToolbox", "CoreMedia", "CoreVideo"):
        cmd.extend(["-framework", name])
    subprocess.run(cmd, check=True)
    shutil.copyfile(source, app / "Test.mp4")
    info = dict(CFBundleIdentifier="dev.local.ArmBridge." + directory.name, CFBundleExecutable="Probe",
                CFBundlePackageType="APPL", CFBundleVersion="1", CFBundleSupportedPlatforms=["iPhoneOS"],
                UIDeviceFamily=[2], MinimumOSVersion="18.0")
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    archive = directory / "Decoder.ipa"
    with zipfile.ZipFile(archive, "w") as z:
        for f in app.iterdir():
            z.write(f, "Payload/Decoder.app/" + f.name)
    installed = directory / "Installed"
    subprocess.run([ROOT / "build/bin/armbridge", "install", archive, "--destination", installed], check=True)
    log = directory / "run.log"
    log.touch()
    subprocess.run(["/usr/bin/open", "-g", "-n", "-W", "--stderr", log, installed / app.name],
                   timeout=120, check=True)
    data = log.read_text(errors="replace")
    print(data[-1500:], flush=True)
    if "PASS: " not in data:
        raise RuntimeError("Video comparison failed")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Pass one or more short progressive video-range H.264 MP4 files")
    for video in sys.argv[1:]:
        with tempfile.TemporaryDirectory(prefix="ipa-video-", dir=ROOT / "build") as tmp:
            test(Path(tmp), video)
