"""Test the real emulator readiness helper with a deterministic fake ADB."""
from pathlib import Path
import os
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "gradle-plugin/smoke/android-ui.sh"
HELPER = ROOT / "gradle-plugin/smoke/android-ui-readiness.sh"
HOME = "mCurrentFocus=Window{abc u0 com.android.launcher3/com.android.launcher3.uioverrides.QuickstepLauncher}"
LAUNCHER_ANR = "mCurrentFocus=Window{abc u0 Application Not Responding: com.android.launcher3}"
APP_ANR = "mCurrentFocus=Window{abc u0 Application Not Responding: example.riveassets.demo}"
OTHER_ANR = "mCurrentFocus=Window{abc u0 Application Not Responding: com.android.launcher3.other}"
NO_FOCUS = "mCurrentFocus=null"
APP_FOCUS = "mCurrentFocus=Window{abc u0 example.riveassets.demo/.BindingUiFixtureActivity}"

# ADB returns a sequence of focus dumps; repeat the last if exhausted.
# Record every command and reject any unexpected device/package operation.
FAKE_ADB = """#!/usr/bin/env bash
set -eu
printf '%s\\n' "$*" >> "$MOCK_DIR/commands"
[[ "$1" == -s && "$2" == emulator-5556 ]] || exit 99
shift 2
case "$*" in
    "shell cmd window dismiss-keyguard") exit "${DISMISS_STATUS:-0}" ;;
    "shell dumpsys window displays")
        i=$(cat "$MOCK_DIR/index")
        i=$((i + 1))
        echo "$i" > "$MOCK_DIR/index"
        line=$(sed -n "${i}p" "$MOCK_DIR/focus")
        [[ -n "$line" ]] || line=$(tail -1 "$MOCK_DIR/focus")
        if [[ "$line" == ERROR ]]; then exit 1; fi
        if [[ "$line" == PARTIAL ]]; then
            printf '%s\\n' "mCurrentFocus=Window{abc u0 Application Not Responding: com.android.launcher3}"
            exit 1
        fi
        if [[ "$line" == EMPTY ]]; then exit 0; fi
        printf 'WINDOW MANAGER DISPLAY CONTENTS\\n    %s\\r\\n' "$line"
        ;;
    "shell am force-stop --user current com.android.launcher3") exit "${STOP_STATUS:-0}" ;;
    "shell am start -W --user current -a android.intent.action.MAIN -c android.intent.category.HOME -p com.android.launcher3")
        exit "${START_STATUS:-0}" ;;
    *) exit 98 ;;
esac
"""

HARNESS = """
set -euo pipefail
source "$1"
adb="$MOCK_DIR/adb"
ANDROID_SERIAL=emulator-5556
artifacts="$MOCK_DIR"
pid=$$
# Advance bash's real deadline without slowing unit tests.
sleep() { SECONDS=$((SECONDS + 10)); }
failure_kind() { printf '%s\\n' "$1" >> "$MOCK_DIR/kinds"; }
"$2"
"""


@unittest.skipUnless(platform.system() == "Linux" and platform.machine() == "x86_64",
                     "Hosted emulator provisioning targets Linux x86_64")
class AndroidUIReadinessTests(unittest.TestCase):
    def invoke(self, focus, action="android_ui_ready", **env):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            adb = path / "adb"
            adb.write_text(FAKE_ADB)
            adb.chmod(0o755)
            (path / "focus").write_text("\n".join(focus) + "\n")
            (path / "index").write_text("0\n")
            (path / "kinds").touch()
            result = subprocess.run(["bash", "-c", HARNESS, "bash", str(HELPER), action],
                                    env={**os.environ, **env, "MOCK_DIR": directory},
                                    cwd=ROOT, capture_output=True, text=True, timeout=10)
            commands = (path / "commands").read_text().splitlines()
            kinds = (path / "kinds").read_text().splitlines()
            diag = path / ("window-readiness.txt" if action == "android_ui_ready"
                           else "window-on-failure.txt")
            return result, commands, kinds, diag.read_text() if diag.exists() else ""

    def test_clean_boot_requires_two_home_focus_samples(self):
        result, commands, kinds, diag = self.invoke([HOME])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(commands), 3)
        self.assertEqual(kinds, [])
        self.assertEqual(diag.count(HOME), 2)

    def test_focus_must_be_consecutive(self):
        result, commands, kinds, diag = self.invoke([HOME, NO_FOCUS, HOME, APP_FOCUS, HOME, HOME])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(commands), 7)
        self.assertEqual(kinds, [])
        self.assertIn(NO_FOCUS, diag)
        self.assertIn(APP_FOCUS, diag)

    def test_delayed_focus_and_adb_error(self):
        result, _, kinds, diag = self.invoke(["ERROR", "EMPTY", "PARTIAL", HOME, HOME])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(kinds, [])
        self.assertIn("No focused window reported", diag)
        self.assertNotIn(LAUNCHER_ANR, diag)

    def test_only_verified_launcher_anr_gets_one_recovery(self):
        result, commands, kinds, diag = self.invoke([LAUNCHER_ANR, NO_FOCUS, HOME, HOME])
        self.assertEqual(result.returncode, 0, result.stderr)
        mutations = [cmd for cmd in commands if "shell am " in cmd]
        self.assertEqual(len(mutations), 2)
        self.assertIn("force-stop --user current com.android.launcher3", mutations[0])
        self.assertIn("start -W --user current", mutations[1])
        self.assertIn("Recovering", result.stdout)
        self.assertIn(LAUNCHER_ANR, diag)
        self.assertEqual(kinds, [])

    def test_persistent_launcher_anr_fails_without_second_recovery(self):
        result, commands, kinds, _ = self.invoke([LAUNCHER_ANR])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(kinds, ["emulator_launcher_anr"])
        self.assertEqual(sum("force-stop" in c for c in commands), 1)
        self.assertEqual(sum("am start" in c for c in commands), 1)

    def test_failed_recovery_fails_closed(self):
        for env in ({"STOP_STATUS": "1"}, {"START_STATUS": "1"}):
            with self.subTest(env=env):
                result, commands, kinds, _ = self.invoke([LAUNCHER_ANR], **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(kinds, ["emulator_launcher_anr"])
                self.assertEqual(sum("force-stop" in c for c in commands), 1)

    def test_no_recovery_for_app_or_other_anr(self):
        for focus in (APP_ANR, OTHER_ANR):
            with self.subTest(focus=focus):
                result, commands, kinds, _ = self.invoke([focus])
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(kinds, ["emulator_window_not_ready"])
                self.assertFalse(any("shell am " in c for c in commands))

    def test_never_ready_and_unlock_failure(self):
        for focus, env in ((NO_FOCUS, {}), ("ERROR", {}), ("EMPTY", {}),
                           (HOME, {"DISMISS_STATUS": "1"})):
            with self.subTest(focus=focus, env=env):
                result, commands, kinds, _ = self.invoke([focus], **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(kinds, ["emulator_window_not_ready"])
                self.assertFalse(any("shell am " in c for c in commands))

    def test_failed_instrumentation_classification_reads_only_current_focus(self):
        for focus, expected in ((LAUNCHER_ANR, ["emulator_launcher_anr"]),
                                (APP_ANR, []), (OTHER_ANR, []), (HOME, []), ("ERROR", []), ("PARTIAL", [])):
            with self.subTest(focus=focus):
                result, commands, kinds, diag = self.invoke(
                    [focus], action="android_ui_classify_failure")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(kinds, expected)
                self.assertEqual(commands, ["-s emulator-5556 shell dumpsys window displays"])
                self.assertTrue(diag)

    def test_entrypoint_prebuilds_then_requires_readiness_and_never_retries(self):
        script = SCRIPT.read_text()
        self.assertLess(script.index(":app:assembleDebugAndroidTest"), script.index('devices-before.txt'))
        self.assertLess(script.index('devices-before.txt'), script.index('"$emulator" @rive-ui'))
        self.assertLess(script.index("android_ui_ready\n"), script.index(":app:connectedDebugAndroidTest"))
        self.assertEqual(script.count(":app:connectedDebugAndroidTest"), 1)
        self.assertIn("android_ui_classify_failure\n    exit 1", script)
        self.assertIn("assert len(found) == 1", script)
        self.assertNotIn("input keyevent", script)
