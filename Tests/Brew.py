import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SHIM = Path(__file__).resolve().parents[1] / "Tools/brew.py"
ARCHIVE = b"ArmBridge Homebrew test archive\n"
ARCHIVE_NAME = "0" * 64 + "--Sample.dmg"
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"

FAKE_TOOL = r'''#!/usr/bin/python3 -I
import json
from pathlib import Path
import sys

home = Path.home()
config = json.loads((home / "fixture.json").read_text())
tool = Path(sys.argv[0]).name
args = sys.argv[1:]
with (home / "calls.jsonl").open("a") as log:
    print(json.dumps([tool, *args]), file=log)

if tool == "armbridge":
    if len(args) < 2 or not Path(args[1]).is_file():
        sys.exit(98)
    (home / "installer-input").write_bytes(Path(args[1]).read_bytes())
    print(json.dumps({"status": "installed", "architecture": "arm64",
                      "app": str(home / "Applications/ArmBridge/Sample.app")}))
elif args[:2] == ["info", "--json=v2"]:
    print(json.dumps(config["info"]))
elif args == ["--cache"]:
    print(str(home / "Cache"))
elif args[:1] == ["fetch"]:
    if config["fetch_status"]:
        sys.exit(config["fetch_status"])
    print(config["download"])
else:
    print("fake brew passthrough")
    sys.exit(config["passthrough_status"])
'''


class BrewTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="armbridge-brew-")
        self.addCleanup(workspace.cleanup)
        self.home = Path(workspace.name).resolve() / "Test Home"
        self.temporary = Path(workspace.name).resolve() / "Temporary"
        self.temporary.mkdir()
        self.download_dir = self.home / "Cache/downloads"
        self.download_dir.mkdir(parents=True)
        self.download = self.download_dir / ARCHIVE_NAME
        self.download.write_bytes(ARCHIVE)
        for tool in (".local/homebrew/bin/brew", "Library/Application Support/ArmBridge/bin/armbridge"):
            executable = self.home / tool
            executable.parent.mkdir(parents=True)
            executable.write_text(FAKE_TOOL)
            executable.chmod(0o755)

        self.cask = {
            "token": "sample",
            "full_token": "sample",
            "tap": "homebrew/cask",
            "version": "1.0",
            "disabled": False,
            "deprecated": False,
            "installed": None,
            "url": "https://example.org/Sample.dmg",
            "sha256": hashlib.sha256(ARCHIVE).hexdigest(),
            "artifacts": [{"app": ["Sample.app"], "target": "/Applications/Sample.app"}],
            "depends_on": {"arch": [{"type": "arm", "bits": 64}], "macos": {">=": ["14"]}},
        }
        self.config = {
            "info": {"formulae": [], "casks": [self.cask]},
            "download": str(self.download),
            "fetch_status": 0,
            "passthrough_status": 0,
        }

    def invoke(self, *args):
        (self.home / "fixture.json").write_text(json.dumps(self.config))
        result = subprocess.run(
            ["/usr/bin/python3", "-I", str(SHIM), *args],
            cwd=self.home,
            env={"HOME": str(self.home), "PATH": SYSTEM_PATH, "TMPDIR": str(self.temporary), "LC_ALL": "C"},
            capture_output=True,
            text=True,
            timeout=20,
        )
        log = self.home / "calls.jsonl"
        calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        return result, calls

    def assert_rejected(self, expect_fetch):
        result, calls = self.invoke("install", "--cask", "sample")
        self.assertNotEqual(result.returncode, 0, result)
        self.assertEqual(calls[0], ["brew", "info", "--json=v2", "--cask", "sample"])
        self.assertFalse(any(call[0] == "armbridge" or call[1:2] == ["install"] for call in calls), calls)
        self.assertEqual(any(call[1:2] == ["fetch"] for call in calls), expect_fetch, calls)

    def assert_arm_installed(self, explicit_cask):
        cask_flag = ["--cask"] if explicit_cask else []
        result, calls = self.invoke("install", *cask_flag, "sample")
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(calls[:3], [
            ["brew", "info", "--json=v2", *cask_flag, "sample"],
            ["brew", "--cache"],
            ["brew", "fetch", "--cask", "--arch=arm", "--verbose", "sample"],
        ])
        self.assertEqual(len(calls), 4, calls)
        install = calls[3]
        self.assertEqual(install[:2], ["armbridge", "install"])
        self.assertEqual(install[3:], ["--downloaded", "--expect-app", "Sample.app"])
        self.assertEqual((self.home / "installer-input").read_bytes(), ARCHIVE)
        self.assertEqual(self.download.read_bytes(), ARCHIVE)
        self.assertIn(str(self.home / "Applications/ArmBridge/Sample.app"), result.stdout)

    def test_official_arm_cask(self):
        self.assert_arm_installed(explicit_cask=True)

    def test_official_arm_zip(self):
        self.cask["url"] = "https://example.org/Sample.zip?build=123"
        archive = self.download.with_suffix(".zip")
        self.download.rename(archive)
        self.download = archive
        self.config["download"] = str(archive)
        self.assert_arm_installed(explicit_cask=True)

    def test_archive_type_mismatch(self):
        self.cask["url"] = "https://example.org/Sample.zip"
        self.assert_rejected(expect_fetch=True)

    def test_unqualified_arm_cask(self):
        self.assert_arm_installed(explicit_cask=False)

    def test_unpinned_official_download_still_requires_assessment(self):
        self.cask["sha256"] = "no_check"
        self.assert_arm_installed(explicit_cask=True)

    def test_requires_later_os(self):
        self.cask["depends_on"]["macos"] = {">=": ["99"]}
        self.assert_rejected(expect_fetch=False)

    def test_no_implicit_dependencies(self):
        self.cask["depends_on"]["formula"] = ["extra"]
        self.assert_rejected(expect_fetch=False)

    def test_no_ambiguous_bundle(self):
        self.cask["artifacts"].append({"app": ["Another.app"]})
        self.assert_rejected(expect_fetch=False)

    def test_unrelated_brew_entry_is_preserved(self):
        entry = self.home / ".local/bin/brew"
        entry.parent.mkdir()
        entry.write_text("unrelated")
        result = subprocess.run([str(SHIM.parent / "enable-brew.sh")], cwd=self.home,
                                env={"HOME": str(self.home), "PATH": SYSTEM_PATH},
                                capture_output=True, timeout=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(entry.read_text(), "unrelated")

    def test_enable_disable_enable(self):
        (self.home / "fixture.json").write_text(json.dumps(self.config))
        entry = self.home / ".local/bin/brew"
        for args in ([], ["--disable"], []):
            result = subprocess.run([str(SHIM.parent / "enable-brew.sh"), *args],
                                    cwd=self.home, env={"HOME": str(self.home), "PATH": SYSTEM_PATH},
                                    capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 0, result)
            self.assertEqual(entry.read_bytes() == SHIM.read_bytes(), not args)

    def test_formula_goes_to_brew(self):
        self.config["info"] = {"formulae": [{"name": "sample"}], "casks": []}
        result, calls = self.invoke("install", "sample")
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(calls, [["brew", "info", "--json=v2", "sample"], ["brew", "install", "sample"]])

    def test_intel_cask_goes_to_brew(self):
        self.cask["depends_on"]["arch"] = [{"type": "intel", "bits": 64}]
        result, calls = self.invoke("install", "--cask", "sample")
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(calls, [["brew", "info", "--json=v2", "--cask", "sample"],
                                 ["brew", "install", "--cask", "sample"]])

    def test_universal_cask_goes_to_brew(self):
        del self.cask["depends_on"]["arch"]
        result, calls = self.invoke("install", "--cask", "sample")
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(calls, [["brew", "info", "--json=v2", "--cask", "sample"],
                                 ["brew", "install", "--cask", "sample"]])

    def test_passthrough_preserves_argv_output_and_status(self):
        self.config["passthrough_status"] = 42
        args = ["list", "--versions", "two words; $HOME", 'literal "quotes"']
        result, calls = self.invoke(*args)
        self.assertEqual(result.returncode, 42, result)
        self.assertEqual(result.stdout.strip(), "fake brew passthrough")
        self.assertEqual(calls, [["brew", *args]])

    def test_dry_run_goes_to_brew_without_classifying(self):
        args = ["install", "--dry-run", "--cask", "sample"]
        result, calls = self.invoke(*args)
        self.assertEqual(result.returncode, 0, result)
        self.assertEqual(calls, [["brew", *args]])

    def test_sha256_mismatch(self):
        self.download.write_bytes(b"tampered archive\n")
        self.assert_rejected(expect_fetch=True)

    def test_download_outside_cache(self):
        outside = self.home / "Cache/downloads-other" / ARCHIVE_NAME
        outside.parent.mkdir()
        self.download.rename(outside)
        self.config["download"] = str(outside)
        self.assert_rejected(expect_fetch=True)

    def test_download_symlink_outside_cache(self):
        outside = self.home / ARCHIVE_NAME
        self.download.rename(outside)
        self.download.symlink_to(outside)
        self.assert_rejected(expect_fetch=True)

    def test_unsupported_artifacts(self):
        self.cask["artifacts"].append({"pkg": ["SystemComponent.pkg"]})
        self.assert_rejected(expect_fetch=False)

    def test_install_script_is_not_run(self):
        self.cask["artifacts"].append({"postflight": [{"type": "script"}]})
        self.assert_rejected(expect_fetch=False)

    def test_failed_fetch(self):
        self.config["fetch_status"] = 29
        self.assert_rejected(expect_fetch=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
