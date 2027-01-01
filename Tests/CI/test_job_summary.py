"""Check CI diagnostics without copying raw logs or claiming unknown root causes."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from ci_job_summary import render


def item(outcome, conclusion=None, **outputs):
    return {"outcome": outcome, "conclusion": conclusion or outcome, "outputs": outputs}


class JobSummaryTests(unittest.TestCase):
    def test_verified_retry_recovered_only_after_exact_version_check(self):
        steps = {"swift-setup": item("success", retry="true"),
                 "swift-retry": item("success"), "swift-verify": item("success")}
        summary = render("macos-aarch64", "success", steps)
        self.assertIn("PASSED", summary)
        self.assertIn("Recovered verified Swift download interruption", summary)
        steps["swift-verify"] = item("failure")
        summary = render("macos-aarch64", "failure", steps)
        self.assertIn("recovery is not confirmed", summary)
        self.assertIn("Verify exact Swift version", summary)
        self.assertNotIn("Recovered", summary)

    def test_retry_exhausted_only_known_if_verified(self):
        steps = {"swift-setup": item("success", retry="true"),
                 "swift-retry": item("failure", transfer_interruption="true")}
        summary = render("linux-x86_64", "failure", steps)
        self.assertIn("FAILED", summary)
        self.assertIn("bounded retry exhausted", summary)
        steps["swift-retry"] = item("failure")
        summary = render("linux-x86_64", "failure", steps)
        self.assertIn("cause unclassified", summary)
        self.assertNotIn("bounded retry exhausted", summary)

    def test_ui_failure_artifact_platform_and_exact_stage(self):
        for stage, host, filename in (
            ("ios-ui", "macos-aarch64", "ios-ui-failure-macos-aarch64-2"),
            ("android-ui", "linux-x86_64", "android-ui-failure-linux-x86_64-2"),
        ):
            summary = render(host, "failure", {stage: item("failure")},
                             "https://github.com/example/repo/actions/runs/42", "2")
            self.assertIn("UI validation", summary)
            self.assertIn("assertion or runner cause unclassified", summary)
            self.assertIn(filename, summary)
            self.assertIn("/actions/runs/42", summary)
            self.assertNotIn("Recovered", summary)

    def test_definitive_android_infrastructure_markers(self):
        for kind, expected in (
            ("emulator_acceleration_unavailable", "KVM acceleration unavailable"),
            ("emulator_boot_failed", "provisioning/boot failed before tests"),
            ("emulator_window_not_ready", "emulator window not ready before tests"),
            ("emulator_launcher_anr", "launcher3 ANR observed; validation did not pass"),
            ("emulator_preexisting_device", "unexpected existing device"),
            ("android_sdk_setup_failed", "SDK setup failed before tests"),
            ("untrusted", "assertion or runner cause unclassified"),
        ):
            with self.subTest(kind=kind):
                summary = render("linux-x86_64", "failure",
                                 {"android-ui": item("failure", failure_kind=kind)})
                self.assertIn(expected, summary)
                self.assertIn("FAILED", summary)
                self.assertNotIn("PASSED", summary)

    def test_android_consumer_java_heap_classification_requires_verified_marker(self):
        for kind in ("gradle_java_heap_exhausted", "unknown", ""):
            summary = render("linux-x86_64", "failure",
                             {"android-consumer": item("failure", failure_kind=kind)})
            self.assertIn("FAILED", summary)
            self.assertEqual("Gradle JVM heap exhausted (Java heap space)" in summary,
                             kind == "gradle_java_heap_exhausted")
            self.assertNotIn("PASSED", summary)
        summary = render("linux-x86_64", "success",
                         {"android-consumer": item("success", failure_kind="gradle_java_heap_exhausted")})
        self.assertNotIn("Gradle JVM heap exhausted", summary)

    def test_early_android_preflight_and_verified_artifact_link(self):
        url = "https://github.com/example/repo/actions/runs/42"
        steps = {"android-sdk": item("failure", failure_kind="android_sdk_setup_failed"),
                 "android-ui": item("skipped"),
                 "android-artifact": item("success", **{"artifact-url": url + "/artifacts/123"})}
        summary = render("linux-x86_64", "failure", steps, url)
        self.assertIn("Prepare hosted Android SDK and emulator", summary)
        self.assertIn("SDK setup failed before tests", summary)
        self.assertIn("inspect SDK/emulator setup logs", summary)
        self.assertIn("[android-ui-failure-linux-x86_64-1](" + url + "/artifacts/123)", summary)
        steps["android-artifact"] = item("success", **{"artifact-url": "https://untrusted.invalid/secret"})
        summary = render("linux-x86_64", "failure", steps, url)
        self.assertNotIn("untrusted.invalid", summary)
        self.assertIn("Artifacts section", summary)

    def test_optional_failures_unknown_and_cancelled(self):
        summary = render("macos-aarch64", "success", {"save-debug": item("failure", "success")})
        self.assertIn("Non-blocking warnings", summary)
        self.assertIn("PASSED", summary)
        self.assertNotIn("Failed stage(s)", summary)
        summary = render("linux-x86_64", "failure", {"unexpected": item("failure")})
        self.assertIn("could not be determined", summary)
        self.assertNotIn("PASSED", summary)
        summary = render("linux-x86_64", "cancelled", {"android-ui": item("cancelled")})
        self.assertIn("CANCELLED", summary)
        self.assertIn("not a passing result", summary)
        self.assertNotIn("PASSED", summary)

    def test_no_raw_step_outputs_or_unknown_labels_leak(self):
        summary = render("classification", "failure",
                         {"docs-check": item("failure", secret="SENSITIVE-DATA"),
                          "unknown-SENSITIVE-DATA": item("failure")})
        self.assertIn("Check Markdown and offline CI tests", summary)
        self.assertNotIn("SENSITIVE-DATA", summary)

    def test_failed_stage_order_is_deterministic_and_lane_is_named(self):
        steps = {"ios-ui": item("failure"), "checkout": item("failure"),
                 "native-debug": item("failure"), "ccache-install": item("failure", "success")}
        first = render("macos-aarch64", "failure", steps, lane="debug")
        second = render("macos-aarch64", "failure", dict(reversed(list(steps.items()))), lane="debug")
        self.assertEqual(first, second)
        self.assertIn("Apple · macOS arm64 · debug: FAILED", first)
        self.assertLess(first.index("Checkout repository"), first.index("Run native Swift tests"))
        self.assertLess(first.index("Run native Swift tests"), first.index("Test iOS example UI"))

    def test_cache_only_workflow_is_not_a_full_ci_pass(self):
        summary = render("macos-aarch64", "success", {"native-debug": item("skipped")},
                         lane="debug", warm_only=True)
        self.assertIn("cache warming only", summary)
        self.assertIn("not the required CI gate", summary)
        self.assertNotIn("Selected checks completed successfully", summary)
