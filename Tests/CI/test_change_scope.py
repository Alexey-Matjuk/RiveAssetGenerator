"""Exercise classification against real Git changes, not mocked path lists."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from ci_change_scope import (ANDROID, APPLE, AUTOMATION, AUTOMATION_PATHS, DOCS, FULL,
                             change_scope, scope_for_raw_diff, validation_matrix)
from check_docs import check


class ChangeScopeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name).resolve()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI fixture")
        self.git("config", "user.email", "ci@example.invalid")
        self.write("README.md", "[Guide](docs/guide.md)\n")
        self.write("docs/guide.md", "# Guide\n")
        self.write("Sources/sample.swift", "let x = 1\n")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args],
                                       stderr=subprocess.DEVNULL).decode().strip()

    def write(self, name, text):
        file = self.repo / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def commit(self):
        self.git("add", "-A")
        return self.commit_staged()

    def commit_staged(self):
        self.git("commit", "-qm", "fixture", "--allow-empty")
        return self.git("rev-parse", "HEAD")

    def scope(self, event="push", base=None, head=None):
        return change_scope(self.repo, event, base or self.base,
                            head or self.git("rev-parse", "HEAD"))

    def test_docs_only_add_modify_delete_and_rename(self):
        self.write("README.md", "# Changed\n")
        self.write("docs/nested/new.md", "# New\n")
        self.commit()
        self.assertEqual(self.scope(), DOCS)
        self.git("mv", "docs/guide.md", "docs/renamed.md")
        (self.repo / "docs/nested/new.md").unlink()
        self.commit()
        self.assertEqual(self.scope(), DOCS)

    def test_example_readmes_only_are_docs(self):
        for name in ("Examples/iOS/README.md", "Examples/Android/README.md"):
            self.write(name, "# Example\n")
        self.commit()
        self.assertEqual(self.scope(), DOCS)
        self.write("Examples/iOS/README.md", "# Updated\n")
        self.commit()
        self.assertEqual(self.scope(), DOCS)

    def test_example_readme_mixed_with_code_or_unknown_paths_is_full(self):
        for name in ("Examples/iOS/RiveCatalog.json", "Examples/iOS/run.sh",
                     "Examples/Android/other.md", "Examples/Android/README.MD"):
            with self.subTest(name=name):
                self.git("reset", "--hard", self.base)
                self.write("Examples/iOS/README.md", "# Example\n")
                self.write(name, "changed")
                self.commit()
                self.assertEqual(self.scope(), FULL)

    def test_platform_owned_paths_with_docs(self):
        paths = {
            APPLE: ("Sources/RiveAssetRuntime/RiveBinding.swift",
                    "Examples/iOS/RiveBindingExample/App.swift",
                    "Examples/iOS/RiveBindingExampleUITests/BindingExampleUITests.swift",
                    "Examples/iOS/RiveBindingExample.xcodeproj/project.pbxproj",
                    "Examples/iOS/RiveBindingExample.xcodeproj/project.xcproj",
                    "Tests/Smoke/apple-bindings.sh", "Tests/Smoke/ios-example.sh"),
            ANDROID: ("android-libraries/rive-asset-core/src/commonMain/kotlin/Core.kt",
                      "android-libraries/rive-asset-runtime/src/test/kotlin/Test.kt",
                      "gradle-plugin/src/main/java/Emitter.java", "gradle-plugin/build.gradle.kts",
                      "gradle-plugin/smoke/android-ui.sh", "Examples/Android/app/build.gradle.kts",
                      "Examples/Android/app/src/main/AndroidManifest.xml"),
        }
        for expected, names in paths.items():
            for name in names:
                with self.subTest(name=name):
                    self.git("reset", "--hard", self.base)
                    self.write("Examples/iOS/README.md", "# Example\\n")
                    self.write(name, "changed")
                    self.commit()
                    self.assertEqual(self.scope(), expected)
                    self.assertEqual(self.scope("pull_request"), expected)

    def test_shared_and_unknown_paths_always_require_both(self):
        for name in ("Sources/RiveCatalogCLI/SwiftEmitter.swift",
                     "Sources/RiveMetadata/Metadata.swift", "Sources/RiveRuntimeC/MetadataBridge.cpp",
                     "Sources/RiveAssetCore/RiveCatalogMetadata.swift",
                     "Plugins/RiveCatalogPlugin/plugin.swift", "Package.swift", "Package.resolved",
                     "Tests/RiveCatalogCLITests/SwiftEmitterTests.swift",
                     "Tests/Smoke/swiftpm-resources.sh", "gradle-plugin/smoke/fixture.py",
                     ".github/workflows/native-metadata.yml", "tools/ci_gate.py",
                     "Examples/Android/unknown.txt"):
            with self.subTest(name=name):
                self.git("reset", "--hard", self.base)
                self.write("Sources/RiveAssetRuntime/RiveAssetView.swift", "changed")
                self.write(name, "changed")
                self.commit()
                self.assertEqual(self.scope(), FULL)

    def test_cross_platform_mix_rename_and_delete(self):
        apple = "Sources/RiveAssetRuntime/Old.swift"
        android = "android-libraries/rive-asset-runtime/Old.kt"
        self.write(apple, "initial")
        self.write(android, "initial")
        base = self.commit()
        self.assertEqual(self.scope(), FULL)
        (self.repo / apple).unlink()
        self.commit()
        self.assertEqual(self.scope(base=base), APPLE)
        self.git("reset", "--hard", base)
        self.git("mv", apple, "android-libraries/rive-asset-runtime/from_apple.swift")
        self.commit()
        self.assertEqual(self.scope(base=base), FULL)

    def test_platform_modes_fail_closed(self):
        name = "gradle-plugin/smoke/android-ui.sh"
        self.write(name, "initial")
        (self.repo / name).chmod(0o755)
        base = self.commit()
        self.assertEqual(self.scope(), ANDROID)
        self.write(name, "new")
        self.commit()
        self.assertEqual(self.scope(base=base), ANDROID)
        (self.repo / name).chmod(0o644)
        self.commit()
        self.assertEqual(self.scope(base=base), FULL)
        self.git("reset", "--hard", self.base)
        path = self.repo / "Sources/RiveAssetRuntime/link.swift"
        path.parent.mkdir(parents=True)
        path.symlink_to("../../README.md")
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_platform_matrix_and_manual(self):
        hosts = lambda scope, event="pull_request": [entry["host"] for entry in
                                                      validation_matrix(scope, event)["include"]]
        self.assertEqual(hosts(DOCS), [])
        self.assertEqual(hosts(AUTOMATION), [])
        self.assertEqual(hosts(APPLE), ["macos-aarch64"])
        self.assertEqual(hosts(ANDROID), ["linux-x86_64"])
        self.assertEqual(hosts(FULL), ["macos-aarch64", "linux-x86_64"])
        self.assertEqual(hosts(FULL, "workflow_dispatch"),
                         ["macos-aarch64", "linux-x86_64"])

    def test_example_readme_modes_and_links_fail_closed(self):
        name = "Examples/iOS/README.md"
        self.write(name, "[Broken](missing.md)\n")
        self.commit()
        self.assertEqual(self.scope(), DOCS)
        self.assertIn("missing.md", check(self.repo)[0])
        self.git("reset", "--hard", self.base)
        self.write(name, "# Example\n")
        os.chmod(self.repo / name, 0o755)
        self.commit()
        self.assertEqual(self.scope(), FULL)
        self.git("reset", "--hard", self.base)
        (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / name).symlink_to("../../README.md")
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_code_mixed_with_docs(self):
        self.write("README.md", "# Changed\n")
        self.write("Sources/sample.swift", "let x = 2\n")
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_release_admin_paths_skip_native_build(self):
        for name in sorted(AUTOMATION_PATHS):
            with self.subTest(name=name):
                self.git("reset", "--hard", self.base)
                self.write(name, "changed")
                self.write("README.md", "# Updated\n")
                self.commit()
                self.assertEqual(self.scope(), AUTOMATION)

    def test_release_admin_mixed_with_native_or_build_inputs_is_full(self):
        for name in ("Package.swift", "Package.resolved", "Sources/sample.swift",
                     "Plugins/RiveCatalogPlugin/plugin.swift", "gradle-plugin/build.gradle.kts",
                     "tools/verify_release_kit.py", "tools/swiftpm_distribution.py",
                     "tools/ci_change_scope.py", ".github/workflows/native-metadata.yml",
                     ".github/workflows/release-artifacts.yml"):
            with self.subTest(name=name):
                self.git("reset", "--hard", self.base)
                self.write(".github/workflows/publish-maven.yml", "changed")
                self.write(name, "changed")
                self.commit()
                self.assertEqual(self.scope(), FULL)

    def test_executable_release_admin_scripts_stay_fast(self):
        name = "tools/configure_maven_signing.py"
        self.write(name, "initial")
        path = self.repo / name
        path.chmod(0o755)
        base = self.commit()
        self.assertEqual(self.scope(), AUTOMATION)
        self.write(name, "modified")
        self.commit()
        self.assertEqual(self.scope(base=base), AUTOMATION)
        path.chmod(0o644)
        self.commit()
        self.assertEqual(self.scope(base=base), FULL)

    def test_release_admin_symlink_requires_full(self):
        path = self.repo / "tools/publish_maven.py"
        path.parent.mkdir()
        path.symlink_to("../README.md")
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_unknown_and_config_script_tests_workflow(self):
        for name in ("random.md", "docs/settings.json", "Package.swift",
                     "tools/new.sh", "Tests/new.py", ".github/workflows/new.yml",
                     ".gitmodules", "LICENSE", "docs/CAPS.MD"):
            with self.subTest(name=name):
                self.git("reset", "--hard", self.base)
                self.write(name, "changed")
                self.commit()
                self.assertEqual(self.scope(), FULL)

    def test_rename_from_code_or_delete_code(self):
        self.git("mv", "Sources/sample.swift", "docs/sample.md")
        self.commit()
        self.assertEqual(self.scope(), FULL)
        self.git("reset", "--hard", self.base)
        (self.repo / "Sources/sample.swift").unlink()
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_gitlink_symlink_and_executable_markdown(self):
        # An ignored submodule still changes build inputs.
        self.git("config", "diff.ignoreSubmodules", "all")
        self.git("update-index", "--add", "--cacheinfo", f"160000,{self.base},docs/runtime.md")
        self.commit_staged()
        self.assertEqual(self.scope(), FULL)
        self.git("reset", "--hard", self.base)
        (self.repo / "docs/link.md").symlink_to("guide.md")
        self.commit()
        self.assertEqual(self.scope(), FULL)
        self.git("reset", "--hard", self.base)
        os.chmod(self.repo / "README.md", 0o755)
        self.commit()
        self.assertEqual(self.scope(), FULL)

    def test_pull_request_three_dot_and_main_push_two_dot(self):
        self.git("checkout", "-qb", "docs-change")
        self.write("docs/guide.md", "# Edited\n")
        head = self.commit()
        self.git("checkout", "-q", "main")
        self.write("Sources/sample.swift", "let x = 3\n")
        newer_base = self.commit()
        self.assertEqual(self.scope("pull_request", newer_base, head), DOCS)
        self.assertEqual(self.scope("push", self.base, newer_base), FULL)
        self.assertEqual(self.scope("push", newer_base, head), FULL)  # non-fast-forward

    def test_manual_empty_missing_and_invalid_history_fail_closed(self):
        self.assertEqual(self.scope(), FULL)
        self.write("README.md", "# Changed\n")
        self.commit()
        self.assertEqual(self.scope("workflow_dispatch"), FULL)
        for missing in ("0" * 40, "f" * 40, "HEAD", "bad"):
            self.assertEqual(self.scope("push", missing), FULL)
        self.assertEqual(self.scope("push", head="f" * 40), FULL)
        self.assertEqual(change_scope(self.repo / "missing", "push", self.base,
                                      self.git("rev-parse", "HEAD")), FULL)

    def test_raw_diff_rejects_malformed_and_invalid_paths(self):
        for diff in (b"", b"garbage", b"garbage\0README.md\0", b":100644 100644 " +
                     b"0" * 40 + b" " + b"1" * 40 + b" M\0docs/\xff.md\0"):
            self.assertEqual(scope_for_raw_diff(diff), FULL)

    def test_relative_docs_links(self):
        self.assertEqual(check(self.repo), [])
        self.write("docs/guide.md", "[Good](../README.md)\n"
                   "[External](https://example.org)\n```sh\n[Not a link](absent)\n```\n"
                   "[Missing](missing.md)\n[Escape](../../outside.md)\n")
        errors = check(self.repo)
        self.assertEqual(len(errors), 2)
        self.assertIn("missing.md", errors[0])
        self.assertIn("outside.md", errors[1])


if __name__ == "__main__":
    unittest.main()
