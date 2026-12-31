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

    def select(self, paths, event="pull_request"):
        self.git("reset", "--hard", self.base)
        for path in paths:
            self.write(path, "changed\n")
        head = self.commit()
        output = self.runner_temp / "output"
        output.write_text("")
        env = {**os.environ, "EVENT_NAME": event, "BASE_SHA": self.base, "HEAD_SHA": head,
               "RUNNER_TEMP": str(self.runner_temp), "GITHUB_OUTPUT": str(output)}
        subprocess.run(["bash", "-c", SCOPE_SCRIPT], cwd=self.repo, env=env,
                       check=True, stdout=subprocess.PIPE, text=True)
        return dict(line.split("=", 1) for line in output.read_text().splitlines())

    def verify(self, selected, expected_scope, expected_hosts, event="pull_request"):
        self.assertEqual(selected["scope"], expected_scope)
        self.assertEqual([row["host"] for row in json.loads(selected["matrix"])["include"]], expected_hosts)
        expected_result = "success" if expected_hosts else "skipped"
        env = dict(os.environ)
        env.pop("GITHUB_STEP_SUMMARY", None)
        command = ["python3", "tools/ci_gate.py", "--classify", "success",
                   "--scope", selected["scope"], "--matrix", selected["matrix"], "--event", event]
        good = subprocess.run(command + ["--native", expected_result], cwd=self.repo, env=env,
                              capture_output=True, text=True)
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        for bad_result in ("failure", "cancelled", "skipped" if expected_hosts else "success"):
            bad = subprocess.run(command + ["--native", bad_result], cwd=self.repo, env=env,
                                 capture_output=True, text=True)
            self.assertNotEqual(bad.returncode, 0, bad.stdout)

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
             "--matrix", json.dumps(matrix), "--event", "pull_request", "--native", "success"],
            cwd=self.repo, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_macos_gradle_host_smoke_is_full_scope_only(self):
        for step_id in ("java-setup", "gradle-setup", "macos-gradle-host"):
            step = WORKFLOW.split(f"        id: {step_id}\n", 1)[1].split("      - ", 1)[0]
            expected = "runner.os == 'macOS' && needs.classify.outputs.scope == 'full'"
            condition = (f"runner.os == 'Linux' || ({expected})"
                         if step_id != "macos-gradle-host" else expected)
            self.assertIn(f"        if: {condition}\n", step)
        smoke = WORKFLOW.split("        id: macos-gradle-host\n", 1)[1].split("      - ", 1)[0]
        self.assertIn(":rive-asset-core:publishAllPublicationsToLocalTestRepository", smoke)
        self.assertIn("-PcliHosts=macos-aarch64", smoke)
        self.assertIn('--host-archive "$PWD/host-stage/rive-catalog-macos-aarch64.zip"', smoke)
        self.assertNotIn("riveCatalogExecutable", smoke)
        self.assertNotIn("sdkmanager", smoke)

    def test_ios_ui_does_not_prevent_independent_host_validation(self):
        self.assertLess(WORKFLOW.index("        id: release-host\n"), WORKFLOW.index("        id: ios-ui\n"))
        self.assertLess(WORKFLOW.index("        id: macos-gradle-host\n"), WORKFLOW.index("        id: ios-ui\n"))
        ui = WORKFLOW.split("      - name: Test iOS example UI on the preinstalled simulator\n", 1)[1].split("      - ", 1)[0]
        self.assertIn("!cancelled() && runner.os == 'macOS' && steps.ios-build.outcome == 'success'", ui)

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
             "--event", "workflow_dispatch", "--native", "success"],
            cwd=self.repo, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_main_push_uses_same_safe_platform_rules(self):
        self.verify(self.select(["gradle-plugin/build.gradle.kts"], "push"), "android",
                    ["linux-x86_64"], "push")
