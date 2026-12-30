"""Exercise real SDK helper logic without provisioning a device or downloading SDKs."""
from pathlib import Path
import platform
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "gradle-plugin/smoke/android-ui.sh"
MOCK_TEST = ROOT / "Tests/CI/android_ui_sdk_mock.sh"


@unittest.skipUnless(platform.system() == "Linux" and platform.machine() == "x86_64",
                     "Hosted emulator provisioning targets Linux x86_64")
class AndroidUISdkSetupTests(unittest.TestCase):
    def test_discovery_install_reuse_and_fail_closed(self):
        result = subprocess.run(["bash", str(MOCK_TEST)], cwd=ROOT,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Android SDK discovery/bootstrap, package reuse, and checksum fail-closed tests passed.",
                      result.stdout)

    def test_prepare_only_exits_before_creating_avd_or_running_tests(self):
        lines = SCRIPT.read_text()
        setup = lines.index("prepare_android_sdk")
        kvm = lines.index("if [[ ! -c /dev/kvm ]]")
        image = lines.index("prepare_android_image")
        prepare = lines.index('if [[ "$mode" == --prepare-only ]]')
        prepare_end = lines.index("\nfi", prepare)
        self.assertLess(kvm, setup)
        self.assertLess(setup, image)
        self.assertLess(image, prepare)
        self.assertIn("exit 0", lines[prepare:prepare_end])
        self.assertNotIn('create avd', lines[:prepare_end])
        self.assertNotIn('connectedDebugAndroidTest 2>&1', lines[:prepare_end])
