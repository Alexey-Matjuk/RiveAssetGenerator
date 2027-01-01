"""Exercise the actual Actions classification shell and required gate in real Git repos."""
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/native-metadata.yml").read_text()
NATIVE = (ROOT / ".github/workflows/native-validation.yml").read_text()
WARM = (ROOT / ".github/workflows/warm-compiler-cache.yml").read_text()


def lane_results(hosts):
    return {f"{prefix}_{lane}": ("success" if host in hosts else "skipped")
            for prefix, host in (("apple", "macos-aarch64"), ("linux", "linux-x86_64"))
            for lane in ("debug", "release")}

# Extract exact block scalar from the workflow; avoid a YAML dependency in
# offline CI checks. This fails loudly if the scope step changes structure.
scope_step = WORKFLOW.split("        id: scope\n", 1)[1].split("      - name:", 1)[0]
SCOPE_SCRIPT = "\n".join(line[10:] for line in scope_step.split("        run: |\n", 1)[1].splitlines()
                         if line.strip()) + "\n"


class WorkflowSelectionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name) / "repo"
        self.repo.mkdir()
        self.runner_temp = Path(self.temp.name) / "runner"
        self.runner_temp.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI fixture")
        self.git("config", "user.email", "ci@example.invalid")
        (self.repo / "tools").mkdir()
        for name in ("ci_change_scope.py", "ci_gate.py"):
            shutil.copy2(ROOT / "tools" / name, self.repo / "tools" / name)
        self.write("README.md", "# Fixture\n")
        self.write(".gitignore", "__pycache__/\n")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo,
                                       stderr=subprocess.DEVNULL, text=True).strip()

    def write(self, path, text):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "fixture", "--allow-empty")
        return self.git("rev-parse", "HEAD")

    def select(self, paths, event="pull_request", base_ref="main", head_ref="feature/fixture"):
        self.git("reset", "--hard", self.base)
        for path in paths:
            self.write(path, "changed\n")
        head = self.commit()
        output = self.runner_temp / "output"
        output.write_text("")
        env = {**os.environ, "EVENT_NAME": event, "BASE_REF": base_ref, "HEAD_REF": head_ref, "BASE_SHA": self.base, "HEAD_SHA": head,
               "RUNNER_TEMP": str(self.runner_temp), "GITHUB_OUTPUT": str(output)}
        subprocess.run(["bash", "-c", SCOPE_SCRIPT], cwd=self.repo, env=env,
                       check=True, stdout=subprocess.PIPE, text=True)
        return dict(line.split("=", 1) for line in output.read_text().splitlines())

    def verify(self, selected, expected_scope, expected_hosts, event="pull_request"):
        self.assertEqual(selected["scope"], expected_scope)
        self.assertEqual([row["host"] for row in json.loads(selected["matrix"])["include"]], expected_hosts)
        results = lane_results(expected_hosts)
        env = dict(os.environ)
        env.pop("GITHUB_STEP_SUMMARY", None)
        command = ["python3", "tools/ci_gate.py", "--classify", "success",
                   "--scope", selected["scope"], "--matrix", selected["matrix"], "--event", event]
        good = subprocess.run(command + ["--lanes", json.dumps(results)], cwd=self.repo, env=env,
                              capture_output=True, text=True)
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        for key, result in results.items():
            bad_result = "skipped" if result == "success" else "success"
            bad = subprocess.run(command + ["--lanes", json.dumps({**results, key: bad_result})],
                                 cwd=self.repo, env=env, capture_output=True, text=True)
            self.assertNotEqual(bad.returncode, 0, bad.stdout)

    def test_gate_cli_report_is_identical_for_different_result_key_orders(self):
        selected = self.select(["Sources/RiveMetadata/Metadata.swift"])
        lanes = lane_results(["macos-aarch64", "linux-x86_64"])
        command = ["python3", "tools/ci_gate.py", "--classify", "success",
                   "--scope", selected["scope"], "--matrix", selected["matrix"],
                   "--event", "pull_request"]
        observed = []
        for results, filename in ((lanes, "first.md"), (dict(reversed(list(lanes.items()))), "second.md")):
            summary = self.runner_temp / filename
            run = subprocess.run(command + ["--lanes", json.dumps(results)], cwd=self.repo,
                                 env={**os.environ, "GITHUB_STEP_SUMMARY": str(summary)},
                                 capture_output=True, text=True, check=True)
            observed.append((run.stdout, summary.read_text()))
        self.assertEqual(observed[0], observed[1])
        report = observed[0][1]
        labels = ("Apple · Swift and iOS UI", "Apple · Release host and Gradle",
                  "Linux · Swift and SwiftPM", "Linux · Release host and Android")
        self.assertEqual([report.index(label) for label in labels],
                         sorted(report.index(label) for label in labels))
        self.assertEqual(report.count("| required | success |"), 4)

    def test_platform_and_fast_scope_through_workflow_shell(self):
        scenarios = [
            (["README.md"], "docs", []),
            (["tools/publish_maven.py"], "automation", []),
            (["Sources/RiveAssetRuntime/RiveBinding.swift"], "apple", ["macos-aarch64"]),
            (["Examples/iOS/RiveBindingExampleUITests/Test.swift"], "apple", ["macos-aarch64"]),
            (["android-libraries/rive-asset-runtime/src/main/kotlin/Binding.kt"],
             "android", ["linux-x86_64"]),
            (["Examples/Android/app/src/androidTest/kotlin/Test.kt"], "android", ["linux-x86_64"]),
            (["Sources/RiveAssetRuntime/RiveBinding.swift", "gradle-plugin/build.gradle.kts"],
             "full", ["macos-aarch64", "linux-x86_64"]),
            (["gradle-plugin/smoke/fixture.py"], "full", ["macos-aarch64", "linux-x86_64"]),
            (["Sources/RiveMetadata/Metadata.swift"], "full", ["macos-aarch64", "linux-x86_64"]),
            (["unknown.file"], "full", ["macos-aarch64", "linux-x86_64"]),
        ]
        for paths, scope, hosts in scenarios:
            with self.subTest(paths=paths):
                self.verify(self.select(paths), scope, hosts)

    def test_manual_full_even_for_docs(self):
        self.verify(self.select(["README.md"], "workflow_dispatch"), "full",
                    ["macos-aarch64", "linux-x86_64"], "workflow_dispatch")

    def test_apple_ui_runner_requires_xcode_27(self):
        selected = self.select(["Examples/iOS/RiveBindingExampleUITests/Test.swift"])
        matrix = json.loads(selected["matrix"])
        self.assertEqual(matrix["include"], [{"runner": "xcode-27", "host": "macos-aarch64"}])
        matrix["include"][0]["runner"] = "macos-26"
        result = subprocess.run(
            ["python3", "tools/ci_gate.py", "--classify", "success", "--scope", "apple",
             "--matrix", json.dumps(matrix), "--event", "pull_request", "--lanes", json.dumps(lane_results(["macos-aarch64"]))],
            cwd=self.repo, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_macos_gradle_host_smoke_is_full_scope_only(self):
        for step_id in ("java-setup", "gradle-setup", "macos-gradle-host"):
            step = NATIVE.split(f"        id: {step_id}\n", 1)[1].split("      - ", 1)[0]
            expected = "runner.os == 'macOS' && inputs.scope == 'full'"
            condition = (f"inputs.lane == 'release' && (runner.os == 'Linux' || ({expected}))"
                         if step_id != "macos-gradle-host" else f"inputs.lane == 'release' && {expected}")
            self.assertIn(f"        if: ${{{{ !inputs.warm_only && {condition} }}}}\n", step)
        smoke = NATIVE.split("        id: macos-gradle-host\n", 1)[1].split("      - ", 1)[0]
        self.assertIn(":rive-asset-core:publishAllPublicationsToLocalTestRepository", smoke)
        self.assertIn("-PcliHosts=macos-aarch64", smoke)
        self.assertIn('--host-archive "$PWD/host-stage/rive-catalog-macos-aarch64.zip"', smoke)
        self.assertNotIn("riveCatalogExecutable", smoke)
        self.assertNotIn("sdkmanager", smoke)

    def test_native_lanes_are_independent_with_exact_gate_dependencies(self):
        cases = (("apple_debug", "apple", "macos-aarch64", "xcode-27", "debug"),
                 ("apple_release", "apple", "macos-aarch64", "xcode-27", "release"),
                 ("linux_debug", "android", "linux-x86_64", "ubuntu-24.04", "debug"),
                 ("linux_release", "android", "linux-x86_64", "ubuntu-24.04", "release"))
        for key, scope, host, runner, lane in cases:
            block = re.search(rf"^  {key}:\n((?:    .+\n)+)", WORKFLOW, re.M)[1]
            self.assertIn("    needs: classify\n", block)
            self.assertIn(f"    if: needs.classify.outputs.reuse_run == '' && (needs.classify.outputs.scope == 'full' || needs.classify.outputs.scope == '{scope}')\n", block)
            self.assertIn("    uses: ./.github/workflows/native-validation.yml\n", block)
            self.assertNotIn("warm_only", block)
            self.assertIn(f"      host: {host}\n      runner: {runner}\n      lane: {lane}\n", block)
            self.assertIn(f'"{key}":"${{{{ needs.{key}.result }}}}"', WORKFLOW)
        self.assertIn("    needs: [classify, apple_debug, apple_release, linux_debug, linux_release]", WORKFLOW)
        self.assertIn("    if: ${{ always() }}", WORKFLOW.split("  ci:\n", 1)[1])
        self.assertIn("name: CI", WORKFLOW.split("  ci:\n", 1)[1])
        # No arbitrary runner/matrix job can substitute for a missing phase.
        self.assertNotIn("fail-fast:", WORKFLOW)
        # Only optional proof artifact storage may fail without affecting
        # CI; no classification, build, test, or required gate may do so.
        proof_upload = WORKFLOW.split("      - name: Preserve release validation proof", 1)[1].split("      - name:", 1)[0]
        self.assertEqual(WORKFLOW.count("continue-on-error"), 1)
        self.assertIn("continue-on-error: true", proof_upload)
        self.assertEqual(NATIVE.count("      RIVE_CI_SWIFT_WARNINGS_AS_ERRORS: '1'"), 1)

    def test_all_required_test_steps_have_the_correct_lane_and_dependencies(self):
        conditions = {
            "native-debug": "inputs.lane == 'debug' && (!inputs.warm_only || (steps.debug-cache.outputs.enabled == 'true' && steps.restore-debug.outputs.cache-hit != 'true'))",
            "swiftpm-resources": "${{ !inputs.warm_only && inputs.lane == 'debug' }}",
            "apple-bindings": "${{ !inputs.warm_only && inputs.lane == 'debug' && runner.os == 'macOS' }}",
            "ios-build": "${{ !inputs.warm_only && inputs.lane == 'debug' && runner.os == 'macOS' }}",
            "source-plugin": "${{ !inputs.warm_only && inputs.lane == 'debug' && github.event_name == 'workflow_dispatch' }}",
            "ios-ui": "${{ !cancelled() && !inputs.warm_only && inputs.lane == 'debug' && runner.os == 'macOS' && steps.ios-build.outcome == 'success' }}",
            "release-host": "inputs.lane == 'release' && (!inputs.warm_only || (steps.release-cache.outputs.enabled == 'true' && steps.restore-release.outputs.cache-hit != 'true'))",
            "static-sdk": "inputs.lane == 'release' && runner.os == 'Linux'",
            **{step: "${{ !inputs.warm_only && inputs.lane == 'release' && runner.os == 'Linux' }}"
               for step in ("android-sdk", "kotlin-consumer", "android-consumer", "android-example", "android-ui")},
        }
        for step_id, condition in conditions.items():
            block = NATIVE.split(f"        id: {step_id}\n", 1)[1].split("      - ", 1)[0]
            self.assertIn(f"        if: {condition}\n", block)
            self.assertNotIn("continue-on-error", block)
        for before, after in (("native-debug", "swiftpm-resources"), ("native-debug", "apple-bindings"),
                              ("apple-bindings", "ios-build"), ("ios-build", "ios-ui"),
                              ("static-sdk", "release-host"), ("release-host", "kotlin-consumer"),
                              ("kotlin-consumer", "android-consumer"), ("android-consumer", "android-example"),
                              ("android-example", "android-ui"), ("android-sdk", "release-host")):
            self.assertLess(NATIVE.index(f"        id: {before}\n"), NATIVE.index(f"        id: {after}\n"))
        self.assertIn("RIVE_IOS_EXAMPLE_PHASE: build", NATIVE)
        self.assertIn("RIVE_IOS_EXAMPLE_PHASE: test", NATIVE)
        self.assertIn("steps.ios-ui.outcome == 'failure'", NATIVE)
        self.assertIn("steps.android-ui.outcome == 'failure'", NATIVE)

    def test_warm_cache_preflight_rejects_prs_forks_and_untrusted_refs(self):
        block = NATIVE.split("        id: lane\n", 1)[1].split("      - ", 1)[0]
        script = "\n".join(line[10:] for line in block.split("        run: |\n", 1)[1].splitlines())
        uname_stub = 'uname() { case "$1" in -s) echo Linux;; -m) echo x86_64;; esac; }\n'
        env = {**os.environ, "HOST": "linux-x86_64", "LANE": "debug", "SCOPE": "full",
               "WARM_ONLY": "true", "EVENT": "push", "SOURCE_REF": "refs/heads/release/0.2.0",
               "REPOSITORY": "Alexey-Matjuk/RiveAssetGenerator",
               "PR_HEAD_REPOSITORY": "", "PR_OWNER": ""}
        ordinary_pr = {"EVENT": "pull_request", "WARM_ONLY": "false", "SOURCE_REF": "refs/pull/39/merge"}
        owner_pr = {**ordinary_pr, "PR_HEAD_REPOSITORY": env["REPOSITORY"], "PR_OWNER": "Alexey-Matjuk"}
        for edits, expected, may_save in (
            ({}, True, True),
            ({"SOURCE_REF": "refs/heads/main", "EVENT": "workflow_dispatch"}, True, True),
            ({"EVENT": "workflow_dispatch"}, True, True),
            (ordinary_pr, True, False),
            (owner_pr, True, True),
            ({**owner_pr, "PR_HEAD_REPOSITORY": "fork/RiveAssetGenerator"}, True, False),
            ({**owner_pr, "PR_OWNER": "another"}, True, False),
            ({**owner_pr, "SOURCE_REF": "refs/heads/main"}, True, False),
            ({"WARM_ONLY": "false", "SOURCE_REF": "refs/heads/main"}, True, True),
            ({"WARM_ONLY": "false"}, True, False),
            ({"WARM_ONLY": "false", "EVENT": "workflow_dispatch", "SOURCE_REF": "refs/heads/main"}, True, False),
            ({"EVENT": "pull_request"}, False, False),
            ({"EVENT": "pull_request_target"}, False, False),
            ({"SOURCE_REF": "refs/pull/39/merge"}, False, False),
            ({"SOURCE_REF": "refs/heads/feature/arbitrary"}, False, False),
            ({"SOURCE_REF": "refs/tags/release/0.2.0"}, False, False),
            ({"REPOSITORY": "fork/RiveAssetGenerator"}, False, False),
            ({"SCOPE": "android"}, False, False),
            ({"WARM_ONLY": ""}, False, False),
        ):
            with self.subTest(edits=edits):
                result_file = self.runner_temp / "may_save"
                result_file.write_text("")
                result = subprocess.run(["bash", "-c", uname_stub + script], capture_output=True, text=True,
                                        env={**env, **edits, "GITHUB_OUTPUT": str(result_file)})
                self.assertEqual(result.returncode == 0, expected, result.stdout + result.stderr)
                expected_output = f"cache_write_allowed={str(may_save).lower()}\n" if expected else ""
                self.assertEqual(result_file.read_text(), expected_output)

    def test_warm_workflow_is_separate_trusted_and_only_skips_on_exact_cache_restore(self):
        self.assertIn("      - 'release/**'\n  workflow_dispatch:", WARM)
        self.assertNotIn("pull_request:", WARM)
        self.assertNotIn("pull_request_target:", WARM)
        self.assertIn("contents: read", WARM)
        for key, host, runner, cfg in (("apple_debug", "macos-aarch64", "xcode-27", "debug"),
                                       ("apple_release", "macos-aarch64", "xcode-27", "release"),
                                       ("linux_debug", "linux-x86_64", "ubuntu-24.04", "debug"),
                                       ("linux_release", "linux-x86_64", "ubuntu-24.04", "release")):
            block = re.search(rf"^  {key}:\n((?:    .+\n)+)", WARM, re.M)[1]
            self.assertIn("github.repository == 'Alexey-Matjuk/RiveAssetGenerator'", block)
            self.assertIn("github.ref == 'refs/heads/main' || startsWith(github.ref, 'refs/heads/release/')", block)
            self.assertIn("uses: ./.github/workflows/native-validation.yml", block)
            self.assertIn(f"      host: {host}\n      runner: {runner}\n      lane: {cfg}\n      scope: full\n      warm_only: true", block)
        self.assertIn("        type: boolean\n        default: false", NATIVE)
        for cfg in ("debug", "release"):
            restore = NATIVE.split(f"        id: restore-{cfg}\n", 1)[1].split("      - ", 1)[0]
            save = NATIVE.split(f"        id: save-{cfg}\n", 1)[1].split("      - ", 1)[0]
            self.assertNotIn("restore-keys:", restore)
            self.assertIn(f"steps.{cfg}-cache.outputs.key", restore)
            self.assertIn(f"steps.{cfg}-cache.outputs.key", save)
            self.assertIn("steps.lane.outputs.cache_write_allowed == 'true'", save)
            self.assertIn("steps.cache-size.outputs.save == 'true'", save)
        self.assertNotIn("warm_only: true", WORKFLOW)
        self.assertIn("    needs: [apple_debug, apple_release, linux_debug, linux_release]", WARM)

    def test_warm_report_is_ordered_and_says_when_cache_is_not_seeded(self):
        shell = WARM.split("      - name: Report cache outcomes in fixed order\n", 1)[1].split("        run: |\n", 1)[1]
        script = "\n".join(line[10:] for line in shell.splitlines())
        expected = ["| Apple Debug | success | restored |",
                    "| Apple Release | success | save-completed |",
                    "| Linux Debug | success | not-seeded |",
                    "| Linux Release | failure | unknown |"]
        summary = self.runner_temp / "warm.md"
        env = {**os.environ, "GITHUB_STEP_SUMMARY": str(summary),
               "APPLE_DEBUG_RESULT": "success", "APPLE_DEBUG_CACHE": "restored",
               "APPLE_RELEASE_RESULT": "success", "APPLE_RELEASE_CACHE": "save-completed",
               "LINUX_DEBUG_RESULT": "success", "LINUX_DEBUG_CACHE": "not-seeded",
               "LINUX_RELEASE_RESULT": "failure", "LINUX_RELEASE_CACHE": "unverified"}
        output = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True, check=True)
        self.assertEqual(output.stdout, summary.read_text())
        self.assertEqual([line for line in output.stdout.splitlines() if line in expected], expected)
        self.assertIn("not the required CI gate", output.stdout)

    def test_release_workflow_builds_only_supported_hosts(self):
        release = (ROOT / ".github/workflows/release-artifacts.yml").read_text()
        rows = re.findall(r"^          - runner: ([^\n]+)\n            host: ([^\n]+)$",
                          release, re.M)
        self.assertEqual(rows, [("macos-26", "macos-aarch64"),
                                ("ubuntu-24.04", "linux-x86_64")])

    def test_gate_rejects_obsolete_intel_runner_in_manual_plan(self):
        selected = self.select(["README.md"], "workflow_dispatch")
        matrix = json.loads(selected["matrix"])
        matrix["include"].append({"runner": "macos-26-intel", "host": "macos-x86_64"})
        result = subprocess.run(
            ["python3", "tools/ci_gate.py", "--classify", "success",
             "--scope", selected["scope"], "--matrix", json.dumps(matrix),
             "--event", "workflow_dispatch", "--lanes", json.dumps(lane_results(["macos-aarch64", "linux-x86_64"]))],
            cwd=self.repo, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_main_push_without_proof_uses_every_host(self):
        for path in ("README.md", "gradle-plugin/build.gradle.kts", "Sources/RiveAssetRuntime/Rive.swift"):
            self.verify(self.select([path], "push"), "full",
                        ["macos-aarch64", "linux-x86_64"], "push")

    def test_release_pr_to_main_forces_full_scope_for_every_change(self):
        for path in ("README.md", "gradle-plugin/build.gradle.kts", "Sources/RiveAssetRuntime/Rive.swift"):
            self.verify(self.select([path], head_ref="release/fake"), "full",
                        ["macos-aarch64", "linux-x86_64"])

    def test_ordinary_pr_into_release_keeps_scoped_checks(self):
        self.verify(self.select(["README.md"], base_ref="release/fake"), "docs", [])
        self.verify(self.select(["gradle-plugin/build.gradle.kts"], base_ref="release/fake"),
                    "android", ["linux-x86_64"])

    def test_full_scope_and_proof_gate_enforced_independently(self):
        import sys
        sys.path.insert(0, str(ROOT / "tools"))
        from ci_gate import evaluate, required_matrix
        all_hosts = ["macos-aarch64", "linux-x86_64"]
        full = required_matrix("full", "push")
        skipped = lane_results([])
        self.assertTrue(evaluate("success", "full", skipped, full, "push", reuse_run="42")[0])
        for scope in ("docs", "automation", "apple", "android"):
            self.assertFalse(evaluate("success", scope, lane_results([]),
                                      required_matrix(scope, "pull_request"),
                                      "pull_request", "main", "release/fake")[0])
            self.assertFalse(evaluate("success", scope, lane_results([]),
                                      required_matrix(scope, "push"), "push")[0])
        self.assertFalse(evaluate("success", "full", skipped, full, "push")[0])
        self.assertFalse(evaluate("success", "full", skipped, full, "push", reuse_run="42;bad")[0])
        self.assertFalse(evaluate("success", "full", skipped, full, "pull_request",
                                  "main", "release/fake", "42")[0])
        self.assertFalse(evaluate("success", "full", skipped, full, "workflow_dispatch", reuse_run="42")[0])
        self.assertFalse(evaluate("success", "full", lane_results(all_hosts), full, "push", reuse_run="42")[0])
        self.assertFalse(evaluate("failure", "full", skipped, full, "push", reuse_run="42")[0])
        self.assertFalse(evaluate("success", "full", {**skipped, "apple_debug": "failure"},
                                  full, "push", reuse_run="42")[0])
        self.assertTrue(evaluate("success", "full", lane_results(all_hosts), full, "push")[0])

    def test_release_proof_is_only_used_from_main_push_and_saved_after_passed_gate(self):
        step = WORKFLOW.split("        id: release-reuse\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("if: github.event_name == 'push' && github.ref == 'refs/heads/main'", step)
        self.assertIn("python3 tools/ci_release_proof.py verify || echo", step)
        self.assertIn("id: docs-check\n        if: steps.release-reuse.outputs.run_id == ''", WORKFLOW)
        proof = WORKFLOW.split("        id: release-proof\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("if: success() && github.event_name == 'pull_request' && github.base_ref == 'main'", proof)
        self.assertIn("startsWith(github.head_ref, 'release/')", proof)
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", proof)
        self.assertLess(WORKFLOW.index("python3 tools/ci_gate.py"), WORKFLOW.index("python3 tools/ci_release_proof.py record"))
        self.assertIn("name: release-ci-proof-${{ github.run_id }}-${{ github.run_attempt }}", WORKFLOW)
        self.assertNotIn("pull_request_target:", WORKFLOW)
