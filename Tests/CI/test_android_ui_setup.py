"""Verify hosted SDK provisioning separately from actual KVM/device execution."""
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "gradle-plugin/smoke/android-ui.sh"
# Execute the real script's setup prefix; stop before creating any AVD.
SETUP = SCRIPT.read_text().split('\nwork="$(mktemp', 1)[0]
assert 'Required Android SDK tools remain missing' in SETUP
assert 'ANDROID_AVD_HOME=' not in SETUP


@unittest.skipUnless(platform.system() == "Linux" and platform.machine() == "x86_64",
                     "Hosted emulator provisioning targets Linux x86_64")
class AndroidUISdkSetupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.sdk = self.directory / "sdk root"
        self.bin = self.sdk / "cmdline-tools" / "latest" / "bin"
        self.bin.mkdir(parents=True)
        self.output = self.directory / "output"
        self.install = self.directory / "install.txt"
        self.artifacts = self.directory / "artifacts"
        self.executable(self.bin / "sdkmanager", """#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$@" > "$MOCK_INSTALL"
root="${1#--sdk_root=}"
test "$2" = --install
for package in "${@:3}"; do
    case "$package" in
        emulator) target="$root/emulator/emulator" ;;
        platform-tools) target="$root/platform-tools/adb" ;;
        *) exit 3 ;;
    esac
    mkdir -p "$(dirname "$target")"
    printf '#!/usr/bin/env bash\\nexit 0\\n' > "$target"
    chmod +x "$target"
done
""".replace("\\$","$"))
        self.executable(self.bin / "avdmanager", "#!/usr/bin/env bash\nexit 0\n")

    @staticmethod
    def executable(path, contents):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)
        path.chmod(0o755)

    def run_setup(self, sdk=None, path=None):
        env = dict(os.environ)
        for key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
            env.pop(key, None)
        env.update(GITHUB_ACTIONS="true", GITHUB_OUTPUT=str(self.output),
                   PATH=str(path or self.bin) + os.pathsep + os.defpath,
                   MOCK_INSTALL=str(self.install))
        if sdk is not None:
            env["ANDROID_HOME"] = str(sdk)
        return subprocess.run(["bash", "-c", SETUP, str(SCRIPT),
                               "file:///example", "0.0.0-test", str(self.artifacts)],
                              env=env, capture_output=True, text=True)

    def test_missing_tools_install_from_resolved_official_sdk(self):
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.install.read_text().splitlines(),
                         [f"--sdk_root={self.sdk}", "--install", "emulator", "platform-tools"])
        self.assertTrue((self.artifacts / "sdk-tools.txt").is_file())
        self.assertFalse(self.output.exists())

    def test_existing_tools_reused_and_only_missing_package_installed(self):
        self.executable(self.sdk / "emulator" / "emulator", "#!/usr/bin/env bash\nexit 0\n")
        result = self.run_setup(self.sdk)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.install.read_text().splitlines(),
                         [f"--sdk_root={self.sdk}", "--install", "platform-tools"])
        self.install.unlink()
        result = self.run_setup(self.sdk)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.install.exists(), "Provisioning must not reinstall existing tools")

    def test_invalid_root_and_unrecognized_manager_path_fail_closed(self):
        result = self.run_setup("/")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("failure_kind=android_sdk_setup_failed", self.output.read_text())
        self.assertIn("SDK directory is invalid", (self.artifacts / "sdk-tools-install.txt").read_text())
        self.assertFalse(self.install.exists())
        self.output.unlink()
        other = self.directory / "not-an-sdk"
        self.executable(other / "sdkmanager", "#!/usr/bin/env bash\nexit 0\n")
        result = self.run_setup(path=other)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("failure_kind=android_sdk_setup_failed", self.output.read_text())
        self.assertIn("Cannot infer Android SDK root", (self.artifacts / "sdk-tools-install.txt").read_text())
        self.assertFalse(self.install.exists())
