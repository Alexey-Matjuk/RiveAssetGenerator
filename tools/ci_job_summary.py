#!/usr/bin/env python3
"""Summarize observed CI step outcomes, without publishing raw logs or outputs."""
import argparse
import json
import os
import re
from pathlib import Path

# Keep human-readable stage labels independent of arbitrary log/step output.
# Classifications below describe the failed stage, not an inferred root cause.
STAGES = {
    "lane": ("Verify validation lane and runner", "classification / runner configuration"),
    "checkout": ("Checkout repository", "checkout / infrastructure (cause unclassified)"),
    "release-reuse": ("Verify exact previously tested release merge", "release CI proof lookup"),
    "scope": ("Select validation scope", "classification / configuration"),
    "docs-check": ("Check Markdown and offline CI tests", "validation / test"),
    "whitespace": ("Check diff whitespace", "validation"),
    "xcode-setup": ("Select and verify Xcode 27.3 (Swift Testing UI)", "infrastructure / toolchain"),
    "java-setup": ("Set up pinned Java", "toolchain setup (cause unclassified)"),
    "android-sdk": ("Prepare hosted Android SDK and emulator", "Android SDK / emulator setup (cause unclassified)"),
    "swift-keys": ("Import pinned Swift signing keys", "toolchain setup (cause unclassified)"),
    "swift-setup": ("Set up pinned Swift toolchain", "toolchain setup (cause unclassified)"),
    "swift-retry": ("Retry Swift download", "toolchain setup (cause unclassified)"),
    "swift-verify": ("Verify exact Swift version", "toolchain version verification"),
    "swift-warning-policy": ("Verify Swift compiler warning enforcement", "compiler / warning policy"),
    "swiftpm-manifests": ("Verify SwiftPM manifests", "build / validation"),
    "ccache-install": ("Install optional compiler cache", "optional infrastructure"),
    "source-pin": ("Verify pinned runtime source snapshot", "source / build validation"),
    "debug-cache": ("Probe debug compiler cache", "build configuration"),
    "restore-debug": ("Restore debug compiler cache", "optional infrastructure"),
    "native-debug": ("Run native Swift tests", "build / test"),
    "swiftpm-resources": ("Verify SwiftPM plugin and resource isolation", "integration / test"),
    "apple-bindings": ("Verify generated Apple bindings", "integration / build / test"),
    "ios-build": ("Build iOS example and UI test bundle", "build"),
    "source-plugin": ("Verify source-backed SwiftPM plugin", "integration / test"),
    "ios-ui": ("Test iOS example UI on simulator", "UI validation (assertion or runner cause unclassified)"),
    "ios-artifact": ("Preserve iOS UI failure result", "artifact / infrastructure"),
    "static-sdk": ("Install pinned Linux static SDK", "toolchain setup (cause unclassified)"),
    "release-cache": ("Probe release-validation compiler cache", "build configuration"),
    "restore-release": ("Restore release compiler cache", "optional infrastructure"),
    "release-host": ("Build and exercise release host executable", "build / integration / test"),
    "gradle-setup": ("Set up Gradle", "toolchain setup (cause unclassified)"),
    "macos-gradle-host": ("Resolve macOS Gradle host CLI and compile Kotlin consumer", "build / integration / test"),
    "kotlin-consumer": ("Compile Kotlin consumer and test libraries", "build / integration / test"),
    "android-consumer": ("Compile Android Compose consumer and test bindings", "build / integration / test"),
    "android-example": ("Build and package Android rating example", "build / package validation"),
    "android-ui": ("Test Android example UI on emulator", "UI validation (assertion or runner cause unclassified)"),
    "android-artifact": ("Preserve Android UI failure diagnostics", "artifact / infrastructure"),
    "cache-size": ("Check compiler cache size limits", "build configuration"),
    "save-debug": ("Save debug compiler cache", "optional infrastructure"),
    "save-release": ("Save release compiler cache", "optional infrastructure"),
    "cache-warm-result": ("Report shared cache outcome", "cache reporting"),
}

HOSTS = {
    "classification": "Change scope and documentation",
    "macos-aarch64": "Apple · macOS arm64",
    "linux-x86_64": "Android / Linux · x86_64",
}


def step(steps, name):
    value = steps.get(name, {})
    return value if isinstance(value, dict) else {}


def outcome(steps, name):
    return step(steps, name).get("outcome")


def output(steps, name, key):
    values = step(steps, name).get("outputs", {})
    return values.get(key) if isinstance(values, dict) else None


def render(host, status, steps, run_url=None, attempt="1", lane=None, warm_only=False):
    if host not in HOSTS:
        raise ValueError("Unknown CI job")
    if lane not in {None, "debug", "release"} or (host == "classification" and lane is not None):
        raise ValueError("Unknown CI lane")
    title = HOSTS[host] + (f" · {lane}" if lane else "") + (" · cache warming only" if warm_only else "")
    if status not in {"success", "failure", "cancelled", "skipped"}:
        status = "unknown"
    if not isinstance(steps, dict):
        steps = {}
    labels = {"success": "PASSED", "failure": "FAILED", "cancelled": "CANCELLED",
              "skipped": "SKIPPED", "unknown": "UNKNOWN"}
    lines = [f"### {title}: {labels[status]}", ""]
    blocking = []
    optional = []
    cancelled = []
    retry_requested = output(steps, "swift-setup", "retry") == "true"
    if retry_requested:
        if outcome(steps, "swift-retry") == "success" and outcome(steps, "swift-verify") == "success":
            lines += ["⚠️ Recovered verified Swift download interruption: the single retry succeeded "
                      "and the exact installed version was verified.", ""]
        else:
            lines += ["⚠️ Verified Swift download interruption: one retry was requested; "
                      "recovery is not confirmed.", ""]
    for name, (label, category) in STAGES.items():
        state = step(steps, name)
        if state.get("outcome") == "failure":
            if name == "swift-retry" and output(steps, name, "transfer_interruption") == "true":
                category = "verified Swift download interruption; bounded retry exhausted"
            if name == "android-consumer" and output(steps, name, "failure_kind") == "gradle_java_heap_exhausted":
                category = "Gradle JVM heap exhausted (Java heap space)"
            if name in {"android-sdk", "android-ui"}:
                category = {
                    "emulator_acceleration_unavailable": "emulator infrastructure; KVM acceleration unavailable",
                    "emulator_boot_failed": "emulator provisioning/boot failed before tests",
                    "emulator_window_not_ready": "emulator window not ready before tests",
                    "emulator_launcher_anr": "emulator launcher3 ANR observed; validation did not pass",
                    "emulator_preexisting_device": "emulator infrastructure; unexpected existing device",
                    "android_sdk_setup_failed": "Android SDK setup failed before tests (cause unclassified)",
                }.get(output(steps, name, "failure_kind"), category)
            entry = f"- **{label}** — {category}."
            (optional if state.get("conclusion") == "success" else blocking).append(entry)
        elif state.get("outcome") == "cancelled":
            cancelled.append(f"- **{label}** — cancelled; no completed validation.")
    if blocking:
        lines += ["**Failed stage(s)**", "", *blocking, ""]
    if optional:
        lines += ["**Non-blocking warnings**", "", *optional, ""]
    if cancelled:
        lines += ["**Interrupted stage(s)**", "", *cancelled, ""]
    if status == "failure" and not blocking:
        lines += ["The failing stage/cause could not be determined from completed step outcomes. "
                  "Inspect the job log; no successful validation is inferred.", ""]
    elif status == "cancelled":
        lines += ["Validation was interrupted or superseded; not a passing result.", ""]
    elif status == "success":
        prior = output(steps, "release-reuse", "run_id")
        if host == "classification" and isinstance(prior, str) and re.fullmatch(r"[1-9][0-9]*", prior):
            lines += ["The exact merged tree already passed complete release CI; "
                      "documentation and native jobs do not repeat.", ""]
        lines += ["Cache-only workflow completed; this is not the required CI gate." if warm_only
                  else "Selected checks completed successfully.", ""]
    elif status in {"unknown", "skipped"}:
        lines += ["No completed validation is claimed.", ""]
    def artifact_reference(step_id, filename):
        # Only an exact artifact URL for this trusted workflow run may be
        # included. Raw/unrelated step outputs are never emitted.
        url = output(steps, step_id, "artifact-url")
        if (run_url and outcome(steps, step_id) == "success" and isinstance(url, str)
                and re.fullmatch(re.escape(run_url) + r"/artifacts/[1-9][0-9]*", url)):
            return f"[{filename}]({url})"
        return f"**{filename}** from the run’s Artifacts section if upload succeeded"

    if outcome(steps, "ios-ui") == "failure":
        result = artifact_reference("ios-artifact", f"ios-ui-failure-{host}-{attempt}")
        lines += [f"iOS diagnostic: download {result}; open the Xcode result bundle "
                  "to see assertions and screenshots.", ""]
    if any(outcome(steps, name) == "failure" for name in ("android-sdk", "android-ui")):
        result = artifact_reference("android-artifact", f"android-ui-failure-{host}-{attempt}")
        detail = ("inspect SDK/emulator setup logs." if outcome(steps, "android-sdk") == "failure"
                  else "inspect instrumentation results, screenshots and emulator logs if produced.")
        lines += [f"Android diagnostic: download {result}; {detail}", ""]
    if run_url:
        lines += [f"[Open this workflow run: select the {title} job and expand the named step]({run_url}).", ""]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, choices=HOSTS)
    parser.add_argument("--status", required=True)
    parser.add_argument("--lane", choices=("debug", "release"))
    parser.add_argument("--warm-only", choices=("true", "false"), default="false")
    args = parser.parse_args()
    try:
        steps = json.loads(os.environ.get("CI_STEP_OUTCOMES", "{}"))
    except (ValueError, TypeError):
        steps = {}
    server, repo, run = (os.environ.get(name) for name in
                         ("GITHUB_SERVER_URL", "GITHUB_REPOSITORY", "GITHUB_RUN_ID"))
    url = f"{server}/{repo}/actions/runs/{run}" if all((server, repo, run)) else None
    attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "1")
    if not attempt.isdecimal():
        attempt = "unknown"
    summary = render(args.host, args.status, steps, url, attempt, args.lane, args.warm_only == "true")
    print(summary)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(path).open("a", encoding="utf-8") as out:
            out.write(summary + "\n")


if __name__ == "__main__":
    main()
