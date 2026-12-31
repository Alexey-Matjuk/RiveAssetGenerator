from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


gate = load("ci_gate")
setup = load("ci_swift_setup")
VERSION = "6.4.4"
RESET = (
    "Installing Swift 6.4.4\nDownloading Swift 6.4.4\n"
    "59%: Downloaded 909.9 MiB of 1519.6 MiB\n"
    "Error: POSIXErrorCode(rawValue: 54): Connection reset by peer\n"
    "##[error]Unexpected error, unable to continue.\n"
)


class CIGateTests(unittest.TestCase):
    def test_required_success_cases_only(self):
        results = ["success", "failure", "cancelled", "skipped", ""]
        scopes = ["docs", "automation", "apple", "android", "full", "", "unknown"]
        approved = {("success", "docs", "skipped"), ("success", "automation", "skipped"),
                    ("success", "full", "success"), ("success", "apple", "success"),
                    ("success", "android", "success")}
        for classify in results:
            for scope in scopes:
                for native in results:
                    with self.subTest(classify=classify, scope=scope, native=native):
                        self.assertEqual(gate.evaluate(classify, scope, native, gate.required_matrix(scope, "pull_request"))[0],
                                         (classify, scope, native) in approved)

    def test_cancelled_is_not_a_test_failure_or_success(self):
        matrix = gate.required_matrix("full", "pull_request")
        self.assertEqual(gate.evaluate("success", "full", "cancelled", matrix)[:2], (False, "cancelled"))
        self.assertEqual(gate.evaluate("success", "full", "failure", matrix)[:2], (False, "failed"))
        self.assertEqual(gate.evaluate("success", "full", "skipped", matrix)[:2], (False, "incomplete"))

    def test_matrix_must_match_exact_required_hosts(self):
        from ci_change_scope import validation_matrix
        for event in ("pull_request", "push", "workflow_dispatch"):
            for scope in ("docs", "automation", "apple", "android", "full"):
                with self.subTest(event=event, scope=scope):
                    self.assertEqual(gate.required_matrix(scope, event), validation_matrix(scope, event))
        for scope in ["docs", "automation", "apple", "android", "full"]:
            expected = gate.required_matrix(scope, "pull_request")
            result = "skipped" if scope in {"docs", "automation"} else "success"
            for candidate in [None, {}, {"include": [{"runner":"unknown", "host":"unknown"}]},
                              gate.required_matrix("android" if scope == "apple" else "apple", "pull_request")]:
                with self.subTest(scope=scope, candidate=candidate):
                    if candidate != expected:
                        self.assertEqual(gate.evaluate("success", scope, result, candidate)[:2],
                                         (False, "incomplete"))
        manual = gate.required_matrix("full", "workflow_dispatch")
        self.assertTrue(gate.evaluate("success", "full", "success", manual, "workflow_dispatch")[0])
        self.assertFalse(gate.evaluate("success", "apple", "success", manual, "workflow_dispatch")[0])
        self.assertFalse(gate.evaluate("success", "full", "success",
                                       gate.required_matrix("apple", "push"), "workflow_dispatch")[0])


class SwiftDownloadRetryTests(unittest.TestCase):
    def assert_attempt(self, action, attempt, status, expected_output):
        # Simulated runner commands must never reach the real Actions runner.
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            observed_status = setup.run_attempt(action, VERSION, attempt)
        self.assertEqual(observed_status, status)
        # Keep diagnostics useful even when an assertion fails, while escaping
        # both legacy and current runner command prefixes in the diff itself.
        def safe(text):
            return text.replace("::", r"\x3a\x3a").replace("##[", r"\x23\x23[")
        self.assertTrue(stdout.getvalue() == expected_output,
                        f"Expected {safe(expected_output)!r}, got {safe(stdout.getvalue())!r}")
        self.assertTrue(stderr.getvalue() == "", f"Unexpected stderr: {safe(stderr.getvalue())!r}")

    def test_exact_observed_download_error_can_retry(self):
        self.assertTrue(setup.retryable_download(RESET, VERSION))
        self.assertTrue(setup.retryable_download(
            "Downloading Swift 6.4.4\nError: POSIXErrorCode(rawValue: 60): Operation timed out\n", VERSION))

    def test_other_failures_do_not_retry(self):
        for text in [
            "Error: POSIXErrorCode(rawValue: 54): Connection reset by peer",
            RESET.replace("Downloading Swift 6.4.4", "Downloading Swift 6.4.3"),
            RESET.replace("Connection reset by peer", "Operation not permitted"),
            RESET.replace("59%: Downloaded", "100%: Downloaded"),
            RESET + "gpg: BAD signature",
            RESET + "signature verification failed",
            RESET + "checksum mismatch",
            RESET + "SSL certificate problem",
            RESET + "permission denied",
            RESET + "installer: The install failed",
            "Downloading Swift 6.4.4\nTests failed with exit code 1",
        ]:
            with self.subTest(text=text):
                self.assertFalse(setup.retryable_download(text, VERSION))

    def test_version_is_exact(self):
        self.assertTrue(setup.verify_version("Apple Swift version 6.4.4 (swiftlang-x)\nTarget: arm64", VERSION))
        self.assertTrue(setup.verify_version("Swift version 6.4.4 (swift-6.4.4-RELEASE)\n", VERSION))
        self.assertFalse(setup.verify_version("Swift version 6.4.40 (swift-6.4.40)\n", VERSION))
        self.assertFalse(setup.verify_version("Swift version 6.4.4-dev (swift-dev)\n", VERSION))
        self.assertFalse(setup.verify_version("Swift version 6.4.3\n", VERSION))

    def test_retry_is_bounded_and_signature_input_never_skipped(self):
        with tempfile.TemporaryDirectory() as directory:
            action = Path(directory) / "action.js"
            with patch.object(setup, "verify_action"), patch.object(setup, "fetch_action"), \
                 patch.object(setup, "action_output") as output, \
                 patch.object(setup.subprocess, "Popen") as popen:
                process = popen.return_value
                process.stdout = io.StringIO(RESET)
                process.wait.return_value = 1
                self.assert_attempt(
                    action, 1, 0, RESET +
                    "::warning title=Swift toolchain download interrupted::Retrying the pinned Swift download once; signature verification remains enabled.\n")
                output.assert_called_once_with("retry", "true")
                self.assertEqual(popen.call_args.kwargs["env"]["INPUT_SKIP-VERIFY-SIGNATURE"], "false")
                output.reset_mock()
                process.stdout = io.StringIO(RESET)
                self.assert_attempt(
                    action, 2, 1, RESET +
                    "::error title=Swift toolchain setup failed::No further retry; inspect setup-swift output.\n")
                output.assert_called_once_with("transfer_interruption", "true")

    def test_signature_error_never_retry_and_checksum_mismatch_never_runs_node(self):
        with tempfile.TemporaryDirectory() as directory:
            action = Path(directory) / "action.js"
            action.write_bytes(b"untrusted")
            with patch.object(setup.subprocess, "Popen") as popen:
                with self.assertRaisesRegex(RuntimeError, "checksum mismatch"):
                    setup.run_attempt(action, VERSION, 2)
                popen.assert_not_called()
            with patch.object(setup, "fetch_action"), patch.object(setup, "verify_action"), \
                 patch.object(setup, "action_output") as output, \
                 patch.object(setup.subprocess, "Popen") as popen:
                process = popen.return_value
                process.stdout = io.StringIO(RESET + "gpg: BAD signature\n")
                process.wait.return_value = 1
                self.assert_attempt(
                    action, 1, 1, RESET + "gpg: BAD signature\n" +
                    "::error title=Swift toolchain setup failed::No further retry; inspect setup-swift output.\n")
                output.assert_not_called()
