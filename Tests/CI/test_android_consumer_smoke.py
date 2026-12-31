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
    def test_packaging_failure_keeps_stacktrace_and_exit_status(self):
        script = SCRIPT.read_text()
        run = re.search(r"^run\(\) \{.*\}$", script, re.M).group()
        first = next(line for line in script.splitlines()
                     if "assembleDebug" in line and "tee first.log" in line)
        repeat = next(line for line in script.splitlines()
                      if "assembleDebug" in line and "tee repeat.log" in line)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            gradle = root / "gradle"
            gradle.write_text(
                '#!/bin/bash\nprintf "<%s>\\n" "$@"\n'
                'echo "fixture: underlying packaging failure" >&2\nexit 7\n'
            )
            gradle.chmod(0o755)
            for command, log in ((first, "first.log"), (repeat, "repeat.log")):
                with self.subTest(log=log):
                    result = subprocess.run(
                        ["bash", "-c", "set -euo pipefail\n" + run + "\n" + command,
                         "fixture", "--offline"],
                        cwd=root, env={**os.environ, "GRADLE": str(gradle)},
                        text=True, capture_output=True
                    )
                    self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
                    for marker in ("<--stacktrace>", "<--configuration-cache>",
                                   "<--offline>", "<assembleDebug>",
                                   "fixture: underlying packaging failure"):
                        self.assertIn(marker, result.stdout)
                        self.assertIn(marker, (root / log).read_text())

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
