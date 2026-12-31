"""Verify Android consumer Gradle failures preserve the worker stack trace."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "gradle-plugin/smoke/android.sh"


class AndroidConsumerSmokeDiagnostics(unittest.TestCase):
    def test_bounded_consumer_heap_matches_android_projects(self):
        script = SCRIPT.read_text()
        settings = script.split("cat > gradle.properties <<'PROPERTIES'\n", 1)[1].split("\nPROPERTIES", 1)[0]
        self.assertIn("android.useAndroidX=true", settings.splitlines())
        self.assertIn("org.gradle.jvmargs=-Xmx2g -Dfile.encoding=UTF-8", settings.splitlines())
        self.assertIn("run_consumer_build first.log", script)
        self.assertIn("run_consumer_build repeat.log", script)

    def test_packaging_failure_keeps_stacktrace_and_exit_status(self):
        script = SCRIPT.read_text()
        run = script.split("# Retain the nested AGP worker exception", 1)[1].split("run() ", 1)[1].split("\nfail() ", 1)[0]
        run = "run() " + run
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gradle = root / "gradle"
            gradle.write_text(
                '#!/bin/bash\nprintf "<%s>\\n" "$@"\n'
                'printf "%s\\n" "$FIXTURE_ERROR" >&2\nexit "$FIXTURE_STATUS"\n'
            )
            gradle.chmod(0o755)
            output = root / "github-output"
            scenarios = (
                ("fixture: underlying packaging failure", "7", ""),
                ("Caused by: java.lang.OutOfMemoryError: Java heap space", "7",
                 "failure_kind=gradle_java_heap_exhausted\n"),
                ("Caused by: java.lang.OutOfMemoryError: Metaspace", "7", ""),
                ("Caused by: java.lang.OutOfMemoryError: Java heap space", "0", ""),
            )
            for log in ("first.log", "repeat.log"):
                for error, status, expected_output in scenarios:
                    with self.subTest(log=log, error=error, status=status):
                        output.write_text("")
                        result = subprocess.run(
                            ["bash", "-c", "set -euo pipefail\n" + run +
                             f'\nrun_consumer_build {log} "$@"',
                             "fixture", "--offline"],
                            cwd=root, env={**os.environ, "GRADLE": str(gradle),
                                           "GITHUB_OUTPUT": str(output), "FIXTURE_ERROR": error,
                                           "FIXTURE_STATUS": status},
                            text=True, capture_output=True
                        )
                        self.assertEqual(result.returncode, int(status), result.stdout + result.stderr)
                        for marker in ("<--stacktrace>", "<--configuration-cache>", "<--offline>",
                                       "<compileDebugKotlin>", "<mergeDebugAssets>",
                                       "<testDebugUnitTest>", "<assembleDebug>", error):
                            self.assertIn(marker, result.stdout)
                            self.assertIn(marker, (root / log).read_text())
                        self.assertEqual(output.read_text(), expected_output)

    def test_each_named_binding_contract_requires_its_original_diagnostic_line(self):
        script = SCRIPT.read_text()
        fixture = script.split("cat > src/main/kotlin/Invalid.kt <<'KTS'\n", 1)[1].split("\nKTS\n", 1)[0]
        loop = script.split("fail invalid.log 'Invalid.kt:'", 1)[1].split("\n", 1)[1].split("\nrm src/main/kotlin/Invalid.kt", 1)[0]
        contracts = {}
        for number, line in enumerate(fixture.splitlines(), 1):
            match = re.search(r"// ([a-z-]+): (.+)$", line)
            if match:
                contracts[match[1]] = (number, match[2])
        self.assertEqual(set(contracts), {"wrong-model", "wrong-property", "wrong-preset",
                                          "wrong-value-type", "wrong-trigger-kind",
                                          "wrong-trigger-owner", "trigger-not-scalar"})
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "src/main/kotlin/Invalid.kt"
            path.parent.mkdir(parents=True)
            path.write_text(fixture)
            log = root / "invalid.log"
            log.write_text("".join(f"Invalid.kt:{line}:1: error: fixture\n"
                                   for line, _ in contracts.values()))
            command = ["bash", "-c", "set -euo pipefail\n" + loop]
            success = subprocess.run(command, cwd=root, text=True, capture_output=True)
            self.assertEqual(success.returncode, 0, success.stdout + success.stderr)
            for _, description in contracts.values():
                self.assertIn(f"Expected compiler rejection: {description} PASS", success.stdout)
            # A different compile failure may never stand in for a missing one.
            missing = "wrong-trigger-owner"
            log.write_text("".join(f"Invalid.kt:{line}:1: error: fixture\n"
                                   for marker, (line, _) in contracts.items() if marker != missing))
            failure = subprocess.run(command, cwd=root, text=True, capture_output=True)
            self.assertNotEqual(failure.returncode, 0)
            self.assertIn(f"Expected compiler rejection missing: {contracts[missing][1]} ({missing})",
                          failure.stderr)
