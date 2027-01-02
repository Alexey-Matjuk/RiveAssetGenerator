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
CLEANUP = step("Build and stage host binary").split("# Swiftly install --use", 1)[1]
CLEANUP = "# Swiftly install --use" + CLEANUP.split("python3 tools/swiftpm_distribution.py host", 1)[0]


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
        self.git("add", "tracked.txt")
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
        checkout = self.root / "build-before-smoke/checkouts/rive-ios"
        checkout.mkdir(parents=True)
        subprocess.run(["git", "-C", str(checkout), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(checkout), "-c", "user.name=Regression Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "SDK fixture"], check=True)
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
        self.assert_success(self.run_shell(CLEANUP))
        self.assertFalse(self.selector.exists())
        self.assertFalse(self.lockfile.exists())
        self.assertEqual(self.preserved.read_bytes(), lock_bytes)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=all"), "")
        self.assert_success(subprocess.run(package, text=True, capture_output=True))
        provenance = json.loads((self.root / "artifacts/rive-catalog-linux-x86_64.zip.provenance.json").read_text())
        self.assertEqual(provenance["sourceCommit"], self.git("rev-parse", "HEAD").strip())
        # An unrelated dirty file must still fail the original strict guard.
        (self.repo / "unexpected.txt").write_text("keep me")
        self.assert_success(self.run_shell(CLEANUP))
        self.assertTrue((self.repo / "unexpected.txt").exists())
        failed = subprocess.run(package, text=True, capture_output=True)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("Source checkout has changes", failed.stderr)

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
