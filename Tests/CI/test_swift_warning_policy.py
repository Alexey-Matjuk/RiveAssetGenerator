"""Check CI-only warning scope and fail-closed enforcement without a toolchain."""
import os
from pathlib import Path
import re
import subprocess
import sys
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
            stub = r'''#!/bin/bash
strict=0
for arg in "$@"; do [[ "$arg" != -warnings-as-errors ]] || strict=1; done
if ! grep -Fq RIVE_CI_SWIFT_WARNING_PROBE Sources/WarningProbe/WarningProbe.swift; then exit 0; fi
if [[ "$strict" == 1 && "${ACCEPT_WARNING:-0}" == 1 ]]; then exit 0; fi
severity=warning
if [[ "$strict" == 1 ]]; then severity=error; fi
source='Sources/WarningProbe/WarningProbe.swift:1:10'
marker=RIVE_CI_SWIFT_WARNING_PROBE
if [[ "$strict" == 1 && ( "${WRONG_TOOL:-any}" == any || "${0##*/}" == "$WRONG_TOOL" ) ]]; then
    case "${WRONG_DIAGNOSTIC:-0}" in
        1) marker=unrelated ;;
        missing-source) printf '%s: %s\n' "$severity" "$marker"; exit 1 ;;
        other-source) source='Sources/Other.swift:1:10' ;;
        command-line) printf 'swiftc -D "%s: %s: %s"\n' "$source" "$severity" "$marker"; exit 1 ;;
        wrong-severity) severity=warning ;;
    esac
fi
if [[ "${FORMAT:-native}" == xcode && "${0##*/}" == swift ]]; then
    line="$severity: /private/var/folders/tmp/fixture with spaces/$source $marker"
else
    line="$source: $severity: $marker"
fi
if [[ "${COLOR_DIAGNOSTIC:-0}" == 1 ]]; then
    # Severity and marker are separately colored as observed in hosted SwiftBuild.
    line="${line/"$severity"/$'\033[1;33m'"$severity"$'\033[0m'}"
    line="${line/"$marker"/$'\033[1;39m'"$marker"$'\033[0;0m'}"
fi
printf '%s\n' "$line"
exit "$strict"
'''
            for name in ("swift", "swiftc"):
                tool = bin_dir / name
                tool.write_text(stub)
                tool.chmod(0o755)
            env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"], POLICY: "1"}
            args = ["bash", str(ROOT / "tools/ci_swift_warning_probe.sh")]
            for color in ("0", "1"):
                for format in ("native", "xcode"):
                    good = subprocess.run(args, env={**env, "COLOR_DIAGNOSTIC": color, "FORMAT": format}, text=True, capture_output=True)
                    self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
                    self.assertIn("Swift warning enforcement: PASS", good.stdout)
                    self.assertNotIn("RIVE_CI_SWIFT_WARNING_PROBE", good.stdout + good.stderr)
            incorrect_diagnostics = [{"WRONG_DIAGNOSTIC": mode} for mode in
                                     ("1", "missing-source", "other-source", "command-line", "wrong-severity")]
            for override in ({"ACCEPT_WARNING": "1"}, {POLICY: "0"}, *incorrect_diagnostics):
                result = subprocess.run(args, env={**env, **override}, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            for override in incorrect_diagnostics:
                result = subprocess.run(args, env={**env, **override, "WRONG_TOOL": "swift", "FORMAT": "xcode"}, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_workflow_scope_and_negative_compiler_contracts(self):
        native = (ROOT / ".github/workflows/native-validation.yml").read_text()
        release = (ROOT / ".github/workflows/release-artifacts.yml").read_text()
        for workflow, runner in ((native, "inputs.runner"), (release, "matrix.runner")):
            self.assertIn("    runs-on: ${{ " + runner + " }}\n    env:\n      " + POLICY + ": '1'", workflow)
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

    def test_intentional_unhandled_resources_are_verified_before_strict_build(self):
        script = (ROOT / "Tests/Smoke/swiftpm-resources.sh").read_text()
        probe = script.split("<<'PYTHON_UNHANDLED'\n", 1)[1].split("\nPYTHON_UNHANDLED", 1)[0]
        initial_manifest = 'exclude: ["Excluded"]\n.target(name: "Empty", plugins: []),\n'
        message = ("found 1 file(s) which are unhandled; explicitly declare them "
                   "as resources or exclude from the target")
        with tempfile.TemporaryDirectory() as folder:
            fixture = Path(folder)
            probe_file = fixture / "Sources/Probe/unhandled.riv"
            empty_file = fixture / "Sources/Empty/stray.riv"
            for path in (probe_file, empty_file):
                path.parent.mkdir(parents=True)
                path.write_bytes(b"invalid")
            manifest = fixture / "Package.swift"
            warning = f"warning: 'rive-resource-smoke': {message}\n    "
            expected_log = f"{warning}{probe_file}\n{warning}{empty_file}\n"
            log = fixture / "unhandled.log"
            cases = [
                (expected_log, True),
                (expected_log.replace("warning:", "\x1b[1;33mwarning:\x1b[0m"), True),
                (expected_log.replace("warning:", "error:"), False),
                (f"{warning}{probe_file}\n", False),
                (expected_log.replace(str(empty_file), str(fixture / "unexpected.riv")), False),
                (expected_log + warning.replace("1 file", "2 file") + str(probe_file) + "\n", False),
                (expected_log + f"{warning}{fixture / 'unexpected.riv'}\n", False),
            ]
            for diagnostic, should_pass in cases:
                with self.subTest(diagnostic=diagnostic):
                    manifest.write_text(initial_manifest)
                    log.write_text(diagnostic)
                    result = subprocess.run([sys.executable, "-c", probe, str(fixture)], capture_output=True, text=True)
                    self.assertEqual(result.returncode == 0, should_pass, result.stdout + result.stderr)
                    if should_pass:
                        self.assertEqual(manifest.read_text(), 'exclude: ["Excluded", "unhandled.riv"]\n.target(name: "Empty", exclude: ["stray.riv"], plugins: []),\n')
                    else:
                        self.assertEqual(manifest.read_text(), initial_manifest)
                    self.assertEqual(probe_file.read_bytes(), b"invalid")
                    self.assertEqual(empty_file.read_bytes(), b"invalid")
        # Assert ordering in the real shell entry point: the first build uses
        # the original manifest and independent scratch path, before strict
        # compiler flags. The same catalog checks run in both builds.
        ordinary = script.index('swift build "$@" --scratch-path "$unhandled_build"')
        strict = script.index('set -- ' + SWIFTPM_STRICT_FLAGS)
        self.assertLess(ordinary, script.index('verify_generated_catalogs "$unhandled_build"'))
        self.assertLess(script.index("PYTHON_UNHANDLED", ordinary), strict)
        self.assertLess(strict, script.index('swift test "$@" --disable-xctest'))
        self.assertGreater(script.index("verify_generated_catalogs .build"), strict)

    def test_generated_catalog_checks_reject_unhandled_and_wrong_owners(self):
        script = (ROOT / "Tests/Smoke/swiftpm-resources.sh").read_text()
        function = "verify_generated_catalogs() {" + script.split("verify_generated_catalogs() {", 1)[1].split("\n}\n", 1)[0] + "\n}\n"
        with tempfile.TemporaryDirectory() as folder:
            build = Path(folder)
            source = build / "Probe/destination/Host/RiveAsset.generated.swift"
            other = build / "OtherTarget/destination/Host/RiveAsset.generated.swift"
            empty = build / "Empty/destination/Host/RiveAsset.generated.swift"
            for path in (source, other, empty):
                path.parent.mkdir(parents=True)
            declared = 'public static let `copied` = CopiedAsset()\npublic static let `processed` = ProcessedAsset()\n'
            other.write_text('public static let `other` = OtherAsset()\n')
            empty.write_text('No Rive resources.\n')
            args = ["bash", "-euc", function + 'verify_generated_catalogs "$1"', "test", str(build)]
            source.write_text(declared)
            self.assertEqual(subprocess.run(args, capture_output=True).returncode, 0)
            for forbidden in ("unhandled", "excluded", "compiled", "public static let `other`"):
                source.write_text(declared + forbidden)
                self.assertNotEqual(subprocess.run(args, capture_output=True).returncode, 0)
            source.write_text(declared)
            other.write_text("wrong owner")
            self.assertNotEqual(subprocess.run(args, capture_output=True).returncode, 0)

    def test_current_source_graph_has_no_external_swift_source_target(self):
        # If a new package dependency is added, revisit broad SwiftPM compiler
        # flags rather than accidentally making its source warnings mandatory.
        expected = ['.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")']
        for path in ("Package.swift", "tools/swiftpm_distribution.py"):
            manifest = (ROOT / path).read_text()
            self.assertEqual(re.findall(r'\.package\([^\n]*?\)', manifest), expected)


if __name__ == "__main__":
    unittest.main()
