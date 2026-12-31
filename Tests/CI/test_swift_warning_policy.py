"""Check CI-only warning scope and fail-closed enforcement without a toolchain."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
POLICY = "RIVE_CI_SWIFT_WARNINGS_AS_ERRORS"
TIMING_FLAGS = ["-warn-long-function-bodies=150", "-warn-long-expression-type-checking=150"]
RAW_STRICT_FLAGS = "-warnings-as-errors " + " ".join("-Xfrontend " + flag for flag in TIMING_FLAGS)
SWIFTPM_STRICT_FLAGS = " ".join("-Xswiftc " + arg for arg in RAW_STRICT_FLAGS.split())
PLUGIN_STRICT_FLAGS = SWIFTPM_STRICT_FLAGS.replace("-Xswiftc", "-Xbuild-tools-swiftc")


class SwiftWarningPolicyTests(unittest.TestCase):
    def test_native_swift_test_opt_in_preserves_other_flags(self):
        with tempfile.TemporaryDirectory() as folder:
            bin_dir = Path(folder)
            swift = bin_dir / "swift"
            swift.write_text('#!/bin/bash\nif [[ "$1" == build ]]; then printf "%s\\n" "$TEST_BIN"; else printf "<%s>\\n" "$@"; fi\n')
            swift.chmod(0o755)
            uname = bin_dir / "uname"
            uname.write_text('#!/bin/bash\nprintf "%s\\n" "$TEST_OS"\n')
            uname.chmod(0o755)
            env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
                   "TEST_OS": "Linux", "TEST_BIN": folder}
            env.pop(POLICY, None)
            args = ["bash", str(ROOT / "tools/ci_swift_test.sh"), "--scratch-path", folder,
                    "--build-system", "native", "--disable-index-store"]
            local = subprocess.run(args, env=env, text=True, capture_output=True, check=True).stdout
            ci = subprocess.run(args, env={**env, POLICY: "1"}, text=True, capture_output=True, check=True).stdout
            self.assertNotIn("<-warnings-as-errors>", local)
            self.assertEqual(ci.count("<-warnings-as-errors>"), 1)
            for flag in TIMING_FLAGS:
                self.assertNotIn(f"<{flag}>", local)
                self.assertEqual(ci.count(f"<{flag}>"), 1)
            self.assertEqual(ci.count("<-Xfrontend>"), 2)
            self.assertIn("<-index-store-path>", local)
            self.assertIn("<-index-store-path>", ci)
            self.assertNotIn("<-Xcc>", ci)

    def test_probe_requires_real_failure_and_diagnostic(self):
        with tempfile.TemporaryDirectory() as folder:
            bin_dir = Path(folder)
            stub = '''#!/bin/bash
strict=0
for arg in "$@"; do [[ "$arg" != -warnings-as-errors ]] || strict=1; done
if ! grep -Fq RIVE_CI_SWIFT_WARNING_PROBE Sources/WarningProbe/WarningProbe.swift; then exit 0; fi
if [[ "$strict" == 0 ]]; then
    if [[ "${COLOR_DIAGNOSTIC:-0}" == 1 ]]; then
        printf '\033[1;33mwarning: \033[1;39mRIVE_CI_SWIFT_WARNING_PROBE\033[0;0m\n'
    else echo 'warning: RIVE_CI_SWIFT_WARNING_PROBE'; fi
    exit 0
fi
if [[ "${ACCEPT_WARNING:-0}" == 1 ]]; then exit 0; fi
if [[ "${WRONG_DIAGNOSTIC:-0}" == 1 ]]; then echo 'error: unrelated'; exit 1; fi
if [[ "${COLOR_DIAGNOSTIC:-0}" == 1 ]]; then
    printf '\033[1;31merror: \033[1;39mRIVE_CI_SWIFT_WARNING_PROBE\033[0;0m\n'
else echo 'error: RIVE_CI_SWIFT_WARNING_PROBE'; fi
exit 1
'''
            for name in ("swift", "swiftc"):
                tool = bin_dir / name
                tool.write_text(stub)
                tool.chmod(0o755)
            env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"], POLICY: "1"}
            args = ["bash", str(ROOT / "tools/ci_swift_warning_probe.sh")]
            for color in ("0", "1"):
                good = subprocess.run(args, env={**env, "COLOR_DIAGNOSTIC": color}, text=True, capture_output=True)
                self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
                self.assertIn("Swift warning enforcement: PASS", good.stdout)
                self.assertNotIn("error: RIVE_CI_SWIFT_WARNING_PROBE", good.stdout + good.stderr)
            for override in ({"ACCEPT_WARNING": "1"}, {"WRONG_DIAGNOSTIC": "1"}, {POLICY: "0"}):
                result = subprocess.run(args, env={**env, **override}, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_workflow_scope_and_negative_compiler_contracts(self):
        native = (ROOT / ".github/workflows/native-metadata.yml").read_text()
        release = (ROOT / ".github/workflows/release-artifacts.yml").read_text()
        for workflow in (native, release):
            self.assertIn("    runs-on: ${{ matrix.runner }}\n    env:\n      " + POLICY + ": '1'", workflow)
        self.assertIn(f"build_args=(-c release {SWIFTPM_STRICT_FLAGS})", native)
        self.assertIn(f"swift test --disable-xctest {SWIFTPM_STRICT_FLAGS}", release)
        self.assertIn(f"swift build -c release {SWIFTPM_STRICT_FLAGS} --product rive-catalog", release)
        self.assertIn(f'swift build -c release --swift-sdk "$sdk" {SWIFTPM_STRICT_FLAGS} --product rive-catalog', release)
        apple = (ROOT / "Tests/Smoke/apple-bindings.sh").read_text()
        negative = [line for line in apple.splitlines() if line.startswith('if "${swiftc_sim[@]}"')]
        self.assertEqual(len(negative), 11)
        self.assertTrue(all("-typecheck Incorrect.swift" in line and not any(flag in line for flag in RAW_STRICT_FLAGS.split()) for line in negative))
        self.assertIn(f'swiftc_positive+=({RAW_STRICT_FLAGS})', apple)
        self.assertIn('"${swiftc_positive[@]}" -disable-sandbox -I "$fixture" -typecheck Caller.swift', apple)
        self.assertIn("SWIFT_TREAT_WARNINGS_AS_ERRORS=YES", (ROOT / "Tests/Smoke/ios-example.sh").read_text())
        self.assertIn("OTHER_SWIFT_FLAGS=$(inherited) " + RAW_STRICT_FLAGS.removeprefix("-warnings-as-errors "), (ROOT / "Tests/Smoke/ios-example.sh").read_text())
        self.assertIn(PLUGIN_STRICT_FLAGS, (ROOT / "Tests/Smoke/swiftpm-resources.sh").read_text())
        for path in ("Tests/Smoke/swiftpm-resources.sh", "Tests/Smoke/swiftpm-binary.sh", "Tests/Smoke/apple-bindings.sh", "tools/ci_swift_test.sh", "tools/ci_swift_warning_probe.sh"):
            self.assertIn(SWIFTPM_STRICT_FLAGS, (ROOT / path).read_text(), path)
        for path in ("Tests/Smoke/apple-bindings.sh", "Tests/Smoke/apple-platforms.sh", "tools/ci_swift_warning_probe.sh"):
            self.assertIn(RAW_STRICT_FLAGS, (ROOT / path).read_text(), path)

    def test_current_source_graph_has_no_external_swift_source_target(self):
        # If a new package dependency is added, revisit broad SwiftPM compiler
        # flags rather than accidentally making its source warnings mandatory.
        expected = ['.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")']
        for path in ("Package.swift", "tools/swiftpm_distribution.py"):
            manifest = (ROOT / path).read_text()
            self.assertEqual(re.findall(r'\.package\([^\n]*?\)', manifest), expected)


if __name__ == "__main__":
    unittest.main()
