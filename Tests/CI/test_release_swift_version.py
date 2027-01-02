"""Regression for tool-generated Swift files and strict release provenance."""
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = (REPO / ".github/workflows/release-artifacts.yml").read_text()
VERSION = "6.4.4"


def step(name):
    block = WORKFLOW.split(f"      - name: {name}\n", 1)[1].split("        run: |\n", 1)[1]
    commands = []
    for line in block.splitlines():
        if line and not line.startswith("          "):
            break
        commands.append(line[10:])
    return "\n".join(commands)


BEFORE = step("Verify clean checkout before Swift setup")
BUILD = step("Build and stage host binary")
CLEANUP_START = BUILD.index("# Swiftly install --use")
RELOCATE_START = BUILD.index("# Remove the build directory")
CLEANUP = BUILD[CLEANUP_START:RELOCATE_START]
RELOCATE = next(line for line in BUILD.splitlines() if line.startswith("mv .build "))


class ReleaseSwiftVersionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="rive-release-clean-test-")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.repo = self.root / "source"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Regression Test")
        self.git("config", "user.email", "test@example.invalid")
        (self.repo / "tracked.txt").write_text("source\n")
        (self.repo / ".gitignore").write_text(".build/\n")
        self.git("add", "tracked.txt", ".gitignore")
        self.git("commit", "-qm", "Fixture source")
        self.selector = self.repo / ".swift-version"
        self.lockfile = self.repo / "Package.resolved"
        self.preserved = self.root / "host-Package.resolved"
        self.host = "macos-aarch64"
        shutil.copyfile(REPO / "Package.swift", self.repo / "Package.swift")
        self.git("add", "Package.swift")
        self.git("commit", "-qm", "Reviewed manifest")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], stderr=subprocess.STDOUT).decode()

    def run_shell(self, script):
        return subprocess.run(["/bin/bash", "-c", "set -euo pipefail\n" + script], cwd=self.repo,
                              env={**os.environ, "SWIFT_VERSION": VERSION, "HOST": self.host,
                                   "RUNNER_TEMP": str(self.root)}, text=True, capture_output=True, timeout=15)

    def make_lockfile(self):
        # Model SwiftPM's actual layout: a working checkout borrowing objects
        # from a local cached bare repository through an absolute alternate.
        sdk_source = self.root / "sdk-source"
        sdk_source.mkdir()
        subprocess.run(["git", "-C", str(sdk_source), "init", "-q"], check=True)
        (sdk_source / "sdk.txt").write_text("SDK fixture\n")
        subprocess.run(["git", "-C", str(sdk_source), "add", "sdk.txt"], check=True)
        subprocess.run(["git", "-C", str(sdk_source), "-c", "user.name=Regression Test",
                        "-c", "user.email=test@example.invalid", "commit", "-qm", "SDK fixture"], check=True)
        mirror = self.repo / ".build/repositories/rive-ios-fixture"
        mirror.parent.mkdir(parents=True)
        subprocess.run(["git", "clone", "--mirror", "-q", str(sdk_source), str(mirror)], check=True)
        checkout = self.repo / ".build/checkouts/rive-ios"
        checkout.parent.mkdir(parents=True)
        subprocess.run(["git", "clone", "--shared", "-q", str(mirror), str(checkout)], check=True)
        alternate = (checkout / ".git/objects/info/alternates").read_text().strip()
        self.assertTrue(Path(alternate).is_absolute())
        self.assertEqual(Path(alternate).resolve(), (mirror / "objects").resolve())
        revision = subprocess.check_output(["git", "-C", str(checkout), "rev-parse", "HEAD"], text=True).strip()
        lock = {"version": 3, "originHash": "fixture", "pins": [{
            "identity": "rive-ios", "kind": "remoteSourceControl",
            "location": "https://github.com/rive-app/rive-ios.git",
            "state": {"revision": revision, "version": "6.32.1"}}]}
        self.lockfile.write_text(json.dumps(lock))
        return lock

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_generated_exact_selector_then_real_packaging(self):
        # A tiny local Runtime gitlink and synthetic ELF header exercise the
        # actual packaging CLI, not a second implementation of its clean check.
        runtime = self.root / "runtime"
        runtime.mkdir()
        subprocess.run(["git", "-C", str(runtime), "init", "-q"], check=True)
        (runtime / "fixture.txt").write_text("runtime fixture\n")
        subprocess.run(["git", "-C", str(runtime), "add", "fixture.txt"], check=True)
        subprocess.run(["git", "-C", str(runtime), "-c", "user.name=Regression Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "Runtime fixture"], check=True)
        self.git("-c", "protocol.file.allow=always", "submodule", "add", str(runtime), "Sources/RiveRuntimeC/Runtime")
        (self.repo / "tools").mkdir()
        shutil.copyfile(REPO / "tools/swiftpm_distribution.py", self.repo / "tools/swiftpm_distribution.py")
        for notice in ("LICENSE", "LICENSE.Rive", "LICENSE.StaticSDK"):
            (self.repo / notice).write_text("fixture notice\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "Packaging fixture")
        binary = self.root / "rive-catalog"
        elf = bytearray(40)
        elf[:6] = b"\x7fELF\x02\x01"
        struct.pack_into("<H", elf, 18, 62)
        binary.write_bytes(elf)
        package = [sys.executable, str(self.repo / "tools/swiftpm_distribution.py"), "host", "--host", "linux-x86_64", "--binary", str(binary), "--output", str(self.root / "artifacts")]
        self.assert_success(self.run_shell(BEFORE))
        self.selector.write_bytes(VERSION.encode())
        self.make_lockfile()
        lock_bytes = self.lockfile.read_bytes()
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "?? .swift-version\n?? Package.resolved\n")
        failed = subprocess.run(package, text=True, capture_output=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("Source checkout has changes", failed.stderr)
        self.assert_success(self.run_shell(CLEANUP + "\n" + RELOCATE))
        self.assertFalse(self.selector.exists())
        self.assertFalse(self.lockfile.exists())
        self.assertFalse((self.repo / ".build").exists())
        self.assertEqual(self.preserved.read_bytes(), lock_bytes)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
        self.assert_success(subprocess.run(package, text=True, capture_output=True))
        provenance = json.loads((self.root / "artifacts/rive-catalog-linux-x86_64.zip.provenance.json").read_text())
        self.assertEqual(provenance["sourceCommit"], self.git("rev-parse", "HEAD").strip())
        # Exercise the actual macOS host packager on the relocated dependency
        # fixture, with the ARM64 Mach-O header expected by the packager.
        mac_binary = self.root / "mac-rive-catalog"
        mac_binary.write_bytes(b"\xcf\xfa\xed\xfe" + struct.pack("<I", 0x0100000C))
        mac_package = [sys.executable, str(self.repo / "tools/swiftpm_distribution.py"),
                       "host", "--host", "macos-aarch64", "--binary", str(mac_binary),
                       "--output", str(self.root / "artifacts")]
        self.assert_success(subprocess.run(mac_package, text=True, capture_output=True))
        mac_provenance = json.loads((self.root / "artifacts/rive-catalog-macos-aarch64.zip.provenance.json").read_text())
        self.assertEqual(mac_provenance["sourceCommit"], provenance["sourceCommit"])
        # An unrelated dirty file must still fail the original strict guard.
        (self.repo / "unexpected.txt").write_text("keep me")
        self.assert_success(self.run_shell(CLEANUP))
        self.assertTrue((self.repo / "unexpected.txt").exists())
        failed = subprocess.run(package, text=True, capture_output=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("Source checkout has changes", failed.stderr)

    def test_shared_checkout_validation_precedes_relocation(self):
        self.assertLess(CLEANUP_START, RELOCATE_START)
        self.assert_success(self.run_shell(BEFORE))
        self.make_lockfile()
        lock_bytes = self.lockfile.read_bytes()
        self.assert_success(self.run_shell(CLEANUP + "\n" + RELOCATE))
        self.assertEqual(self.preserved.read_bytes(), lock_bytes)
        self.assertFalse(self.lockfile.exists())
        # Reproduce the hosted failure exactly. Moving .build invalidates the
        # working checkout's absolute alternate; this is not safe to inspect
        # after relocation. The binary smoke itself no longer needs .build.
        relocated = self.root / "build-before-smoke/checkouts/rive-ios"
        status = subprocess.run(["git", "-C", str(relocated), "status", "--porcelain",
                                 "--untracked-files=all"], text=True, capture_output=True)
        self.assertNotEqual(status.returncode, 0)
        self.assertIn("alternate object path", status.stderr)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")

    def test_modified_shared_dependency_is_rejected(self):
        self.assert_success(self.run_shell(BEFORE))
        self.make_lockfile()
        original = self.lockfile.read_bytes()
        (self.repo / ".build/checkouts/rive-ios/sdk.txt").write_text("modified SDK\n")
        result = self.run_shell(CLEANUP)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unexpected or modified Apple SDK dependency", result.stderr)
        self.assertEqual(self.lockfile.read_bytes(), original)
        self.assertFalse(self.preserved.exists())

    def test_preexisting_untracked_selector_is_not_accepted(self):
        self.selector.write_bytes(VERSION.encode())
        result = self.run_shell(BEFORE)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.selector.read_bytes(), VERSION.encode())

    def test_wrong_bytes_and_symlink_are_rejected_without_removal(self):
        self.assert_success(self.run_shell(BEFORE))
        for data in (b"6.4.3", b"6.4.4\n"):
            self.selector.write_bytes(data)
            self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
            self.assertEqual(self.selector.read_bytes(), data)
        self.selector.unlink()
        target = self.root / "selector-target"
        target.write_bytes(VERSION.encode())
        self.selector.symlink_to(target)
        self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
        self.assertTrue(self.selector.is_symlink())
        self.assertEqual(target.read_bytes(), VERSION.encode())

    def test_tracked_selector_is_never_changed(self):
        self.selector.write_bytes(VERSION.encode())
        self.git("add", ".swift-version")
        self.git("commit", "-qm", "Reviewed selector")
        self.assert_success(self.run_shell(BEFORE))
        self.selector.write_bytes(b"changed by setup")
        self.assert_success(self.run_shell(CLEANUP))
        self.assertEqual(self.selector.read_bytes(), b"changed by setup")
        self.assertIn(".swift-version", self.git("status", "--porcelain"))

    def test_preexisting_untracked_lockfile_is_rejected(self):
        self.lockfile.write_text("preexisting")
        self.assertNotEqual(self.run_shell(BEFORE).returncode, 0)
        self.assertEqual(self.lockfile.read_text(), "preexisting")

    def test_generated_lockfile_wrong_pin_or_host_is_rejected(self):
        self.assert_success(self.run_shell(BEFORE))
        self.make_lockfile()
        original = self.lockfile.read_text()
        for field, value in (("version", "6.32.0"), ("revision", "0" * 40)):
            changed = json.loads(original)
            changed["pins"][0]["state"][field] = value
            self.lockfile.write_text(json.dumps(changed))
            self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
            self.assertTrue(self.lockfile.exists())
        self.lockfile.write_text(original)
        self.host = "linux-x86_64"
        self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
        self.assertFalse(self.preserved.exists())
        self.assertEqual(self.lockfile.read_text(), original)

    def test_existing_preserved_lockfile_is_not_overwritten(self):
        self.assert_success(self.run_shell(BEFORE))
        self.make_lockfile()
        original = self.lockfile.read_bytes()
        self.preserved.write_text("keep me")
        self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
        self.assertEqual(self.lockfile.read_bytes(), original)
        self.assertEqual(self.preserved.read_text(), "keep me")

    def test_lockfile_symlink_and_tracked_file_are_not_removed(self):
        self.assert_success(self.run_shell(BEFORE))
        source = self.root / "elsewhere"
        source.write_text("keep me")
        self.lockfile.symlink_to(source)
        self.assertNotEqual(self.run_shell(CLEANUP).returncode, 0)
        self.assertTrue(self.lockfile.is_symlink())
        self.lockfile.unlink()
        self.lockfile.write_text("reviewed")
        self.git("add", "Package.resolved")
        self.git("commit", "-qm", "Reviewed lockfile")
        self.assert_success(self.run_shell(BEFORE))
        self.lockfile.write_text("modified")
        self.assert_success(self.run_shell(CLEANUP))
        self.assertEqual(self.lockfile.read_text(), "modified")
        self.assertIn("Package.resolved", self.git("status", "--porcelain"))
        self.assertEqual(source.read_text(), "keep me")

    def test_missing_selector_is_noop(self):
        self.assert_success(self.run_shell(BEFORE))
        self.assert_success(self.run_shell(CLEANUP))
        self.assertFalse(self.selector.exists())


if __name__ == "__main__":
    unittest.main()
