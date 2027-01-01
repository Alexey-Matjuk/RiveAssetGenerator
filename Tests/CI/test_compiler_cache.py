"""Unit coverage for optional object-cache identity, fallback and size guard."""
import argparse
import io
import os
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import ci_compiler_cache as cache


class CompilerCacheTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cache = self.root / "object cache with spaces"
        self.cache.mkdir()
        self.marker = self.root / "disabled"

    def test_build_flags_and_isolated_cache_environment(self):
        self.assertEqual(cache.BUILD_FLAGS[:2], ["--build-system", "native"])
        self.assertIn("--disable-index-store", cache.BUILD_FLAGS)
        self.assertIn("-fdebug-compilation-dir=.", cache.BUILD_FLAGS)
        with patch.dict(os.environ, {"CCACHE_SLOPPINESS": "time_macros", "LLVM_CACHE_CAS_PATH": "/old"}):
            env = cache.env_for_cache(self.cache, Path("/wrapper/clang"))
        self.assertEqual(env["CC"], "/wrapper/clang")
        self.assertEqual(env["CCACHE_DIR"], str(self.cache))
        self.assertEqual(env["CCACHE_MAXSIZE"], "1G")
        self.assertNotIn("CCACHE_SLOPPINESS", env)
        self.assertNotIn("LLVM_CACHE_CAS_PATH", env)

    def test_cache_counts_are_machine_readable(self):
        stats = b"direct_cache_hit 10\npreprocessed_cache_hit 2\ncache_miss 3\n"
        with patch.object(cache, "capture", return_value=stats):
            self.assertEqual(cache.cache_counts({}), (12, 3))

    def test_keys_separate_host_config_sdk_and_source_identity(self):
        gitlink = b"160000 commit " + b"a" * 40 + b"\tSources/RiveRuntimeC/Runtime\n"
        objects = [gitlink]

        def capture(*args):
            return objects[0] if args[0] == "git" else " ".join(args).encode()

        with patch.object(cache, "capture", side_effect=capture), \
             patch.object(cache.platform, "system", return_value="Linux"), \
             patch.object(cache.platform, "machine", return_value="x86_64"), \
             patch.object(cache.platform, "freedesktop_os_release", return_value={"ID": "ubuntu", "VERSION_ID": "24.04"}), \
             patch.object(cache.platform, "libc_ver", return_value=("glibc", "2.39")):
            key = cache.cache_key("linux-x86_64", "debug", "", "", Path("/clang"))
            self.assertEqual(key, cache.cache_key("linux-x86_64", "debug", "", "", Path("/clang")))
            self.assertNotEqual(key, cache.cache_key("linux-x86_64", "release", "", "", Path("/clang")))
            self.assertNotEqual(key, cache.cache_key("macos-aarch64", "debug", "", "", Path("/clang")))
            self.assertNotEqual(key, cache.cache_key("linux-x86_64", "debug", "sdk", "b" * 64, Path("/clang")))
            with self.assertRaises(ValueError):
                cache.cache_key("linux-x86_64", "release", "sdk", "invalid", Path("/clang"))
            objects[0] = gitlink.replace(b"a" * 40, b"b" * 40)
            self.assertNotEqual(key, cache.cache_key("linux-x86_64", "debug", "", "", Path("/clang")))
            objects[0] = b""
            with self.assertRaises(ValueError):
                cache.cache_key("linux-x86_64", "debug", "", "", Path("/clang"))

    def test_linux_cache_key_is_shared_between_cloud_kernel_versions_only_when_abi_matches(self):
        gitlink = b"160000 commit " + b"a" * 40 + b"\tSources/RiveRuntimeC/Runtime\n"

        def capture(*args):
            return gitlink if args[0] == "git" else " ".join(args).encode()

        with patch.object(cache, "capture", side_effect=capture), \
             patch.object(cache.platform, "system", return_value="Linux"), \
             patch.object(cache.platform, "machine", return_value="x86_64"), \
             patch.object(cache.platform, "freedesktop_os_release", return_value={"ID": "ubuntu", "VERSION_ID": "24.04"}) as distro, \
             patch.object(cache.platform, "libc_ver", return_value=("glibc", "2.39")) as libc, \
             patch.object(cache.platform, "platform", return_value="Linux-azure-kernel-a") as machine_string, \
             patch.dict(os.environ, {"ImageOS": "ubuntu24", "ImageVersion": "20261129.29.1"}):
            key = lambda: cache.cache_key("linux-x86_64", "debug", "", "", Path("/clang"))
            with patch.dict(os.environ, {"GITHUB_REF": "refs/heads/main", "GITHUB_HEAD_REF": ""}):
                azure = key()
            machine_string.return_value = "Linux-aws-kernel-b"
            with patch.dict(os.environ, {"GITHUB_REF": "refs/pull/39/merge", "GITHUB_HEAD_REF": "feature/shared-cache"}):
                self.assertEqual(key(), azure)
            with patch.dict(os.environ, {"GITHUB_REF": "refs/heads/release/0.2.0"}):
                self.assertEqual(key(), azure)
            machine_string.assert_not_called()
            with patch.dict(os.environ, {"ImageVersion": "20261130.1"}):
                self.assertNotEqual(key(), azure)
            libc.return_value = ("glibc", "2.40")
            self.assertNotEqual(key(), azure)
            libc.return_value = ("glibc", "2.39")
            distro.return_value = {"ID": "ubuntu", "VERSION_ID": "26.04"}
            self.assertNotEqual(key(), azure)
            distro.return_value = {"ID": "ubuntu"}
            with self.assertRaises(ValueError):
                key()

    def test_probe_failure_disables_optional_cache(self):
        args = argparse.Namespace(host="macos-aarch64", config="debug", sdk="", sdk_checksum="", cache=self.cache)
        with patch.object(cache, "toolchain_clang", return_value=Path("/clang")), patch.object(cache, "cache_key", return_value="key"), patch.object(cache, "platform_identity", return_value="test-abi"), patch.object(cache, "probe", return_value=False), patch.object(cache, "output") as output:
            cache.prepare(args)
            output.assert_called_once_with(enabled="false", key="")
        with patch.object(cache, "toolchain_clang", return_value=Path("/clang")), patch.object(cache, "cache_key", return_value="key"), patch.object(cache, "platform_identity", return_value="test-abi"), patch.object(cache, "probe", return_value=True), patch.object(cache, "output") as output:
            cache.prepare(args)
            output.assert_called_once_with(enabled="true", key="key")

    def args(self, enabled="true", scratch=True):
        return argparse.Namespace(enabled=enabled, cache=self.cache, disabled=self.marker,
                                  scratch=self.root / "build" if scratch else None,
                                  result=self.root / "result" if scratch else None,
                                  command=["--", "swift", "test"])

    def test_cached_failure_retries_fresh_and_disables_cache(self):
        args = self.args()
        with patch.object(cache, "execute", side_effect=[1, 0]) as execute:
            self.assertEqual(cache.run(args), 0)
            execute.assert_any_call(["swift", "test", "--scratch-path", str(args.scratch)], self.cache)
            execute.assert_called_with(["swift", "test", "--scratch-path", str(args.scratch) + "-uncached"])
            self.assertTrue(self.marker.exists())
            self.assertEqual(args.result.read_text().strip(), str(args.scratch) + "-uncached")
        with patch.object(cache, "execute", return_value=0) as execute:
            self.assertEqual(cache.run(self.args(scratch=False)), 0)
            execute.assert_called_once_with(["swift", "test"], None)

    def test_cached_swift_timing_error_preserves_exit_output_and_no_retry(self):
        args = self.args()
        # A real subprocess produces the exact Swift frontend diagnostic form.
        # The second invocation would succeed, so an accidental retry fails
        # this test even though the compiler failure is otherwise intermittent.
        script = self.root / "compiler.py"
        invoked = self.root / "invocations"
        script.write_text(
            "import pathlib, sys\n"
            f"marker = pathlib.Path({str(invoked)!r})\n"
            "if marker.exists(): sys.exit(0)\n"
            "marker.write_text('1')\n"
            "print('building', flush=True)\n"
            "print('/repo/Sources/RiveAssetCore/Selection.swift:12:9: "
            "error: expression took 191ms to type-check (limit: 150ms)', "
            "file=sys.stderr, flush=True)\n"
            "print('compiler ended', flush=True)\n"
            "sys.exit(17)\n"
        )
        args.command = ["--", sys.executable, str(script)]
        output = io.BytesIO()
        stream = io.TextIOWrapper(output, encoding="utf-8", write_through=True)
        self.addCleanup(stream.detach)
        with patch.dict(os.environ, {"RIVE_CI_SWIFT_WARNINGS_AS_ERRORS": "1"}), \
             patch.object(cache, "toolchain_clang", return_value=Path("/clang")), \
             patch.object(cache, "wrapper_for", return_value=Path("/wrapper")), \
             patch.object(cache, "capture"), patch.object(cache.sys, "stdout", stream):
            self.assertEqual(cache.run(args), 17)
        self.assertEqual(invoked.read_text(), "1")
        self.assertIn(b"building\n/repo/Sources/RiveAssetCore/Selection.swift:12:9: error: expression took 191ms to type-check (limit: 150ms)\ncompiler ended\n", output.getvalue())
        self.assertIn(b"preserving compiler failure without cache fallback", output.getvalue())
        self.assertNotIn(b"retrying once", output.getvalue())
        self.assertFalse(self.marker.exists())
        self.assertFalse(args.result.exists())

    def test_strict_cached_infrastructure_failure_still_retries_without_cache(self):
        args = self.args()
        script = self.root / "compiler.py"
        script.write_text(
            "import os, sys\n"
            "if 'CCACHE_DIR' in os.environ:\n"
            "    print('ccache: error: cache read failed', file=sys.stderr)\n"
            "    sys.exit(5)\n"
            "print('fresh build succeeded')\n"
        )
        args.command = ["--", sys.executable, str(script)]
        output = io.BytesIO()
        stream = io.TextIOWrapper(output, encoding="utf-8", write_through=True)
        self.addCleanup(stream.detach)
        with patch.dict(os.environ, {"RIVE_CI_SWIFT_WARNINGS_AS_ERRORS": "1"}), \
             patch.object(cache, "toolchain_clang", return_value=Path("/clang")), \
             patch.object(cache, "wrapper_for", return_value=Path("/wrapper")), \
             patch.object(cache, "capture", return_value=b""), patch.object(cache.sys, "stdout", stream):
            self.assertEqual(cache.run(args), 0)
        self.assertIn(b"ccache: error: cache read failed", output.getvalue())
        self.assertIn(b"retrying once without cache", output.getvalue())
        self.assertTrue(self.marker.exists())
        self.assertEqual(args.result.read_text().strip(), str(args.scratch) + "-uncached")

    def test_timing_guard_does_not_misclassify_cache_or_non_error_diagnostics(self):
        candidates = (
            b"/repo/Source.swift:1:2: error: instance method 'load()' took 162ms to type-check (limit: 150ms)",
            b"/repo/Source.swift:1:2: error: closure took 200ms to type-check (limit: 150ms)",
            b"error: /repo/Sources with spaces/Source.swift:1:2 expression took 200ms to type-check (limit: 150ms)",
        )
        for line in candidates:
            self.assertIsNotNone(cache.SWIFT_TIMING_ERROR.search(line))
        for line in (
            b"ccache: error: expression took 200ms to type-check (limit: 150ms)",
            b"/repo/Source.swift:1:2: warning: expression took 200ms to type-check (limit: 150ms)",
            b"/repo/Source.swift:1:2: error: expression took 200ms to type-check (limit: 100ms)",
            b"/repo/Source.swift:1:2: error: unknown compiler command",
            b"warning: /repo/Source.swift:1:2 expression took 200ms to type-check (limit: 150ms)",
            b"swiftc -D /repo/Source.swift:1:2: error: expression took 200ms to type-check (limit: 150ms)",
        ):
            self.assertIsNone(cache.SWIFT_TIMING_ERROR.search(line))

    def test_cache_tool_exception_retries_fresh(self):
        args = self.args()
        error = subprocess.CalledProcessError(1, ["ccache", "--print-stats"])
        with patch.object(cache, "execute", side_effect=[error, 0]) as execute:
            self.assertEqual(cache.run(args), 0)
            execute.assert_any_call(["swift", "test", "--scratch-path", str(args.scratch)], self.cache)
            execute.assert_called_with(["swift", "test", "--scratch-path", str(args.scratch) + "-uncached"])
            self.assertTrue(self.marker.exists())
            self.assertEqual(args.result.read_text().strip(), str(args.scratch) + "-uncached")

    def test_uncached_failure_is_not_swallowed(self):
        with patch.object(cache, "execute", side_effect=[1, 2]):
            self.assertEqual(cache.run(self.args()), 2)
        self.assertFalse((self.root / "result").exists())

    def test_probe_unavailable_runs_only_uncached(self):
        args = self.args(enabled="false")
        with patch.object(cache, "execute", return_value=0) as execute:
            self.assertEqual(cache.run(args), 0)
            execute.assert_called_once_with(["swift", "test", "--scratch-path", str(args.scratch) + "-uncached"], None)

    def test_workflow_sdk_args_are_bash_nounset_safe(self):
        # Exercise the actual workflow shell blocks, not a separate copy of
        # their array logic. macOS's built-in /bin/bash 3.2 treats expansion of
        # an empty array as an unbound variable under set -u.
        workflow = (cache.REPO / ".github/workflows/native-validation.yml").read_text()

        def step(name):
            block = workflow.split(f"      - name: {name}\n", 1)[1].split("        run: |\n", 1)[1]
            commands = []
            for line in block.splitlines():
                if line and not line.startswith("          "):
                    break
                commands.append(line[10:])
            return "\n".join(commands)

        probe = step("Probe release-validation compiler cache")
        build = step("Build and exercise release host executable").split('if [ "$HOST" = linux-x86_64 ]; then', 1)[0]
        stubs = r'''uname() { echo "$TEST_ARCH"; }
python3() {
    printf 'python3 <%s>\n' "$@"
    while (( $# )); do
        if [[ "$1" == --result ]]; then shift; printf '%s\n' "$RUNNER_TEMP/build" > "$1"; fi
        shift
    done
}
swift() { printf '%s\n' "$RUNNER_TEMP/bin"; }
cp() { printf 'cp <%s>\n' "$@"; }
'''
        for host, architecture in (("macos-aarch64", "arm64"), ("linux-x86_64", "x86_64")):
            env = {**os.environ, "HOST": host, "TEST_ARCH": architecture, "RUNNER_TEMP": str(self.root),
                   "STATIC_SDK_CHECKSUM": "a" * 64, "CACHE_ENABLED": "true"}
            for script, option in ((probe, "--sdk"), (build, "--swift-sdk")):
                result = subprocess.run(["/bin/bash", "-c", stubs + script], cwd=self.root,
                                        env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(f"<{option}>" in result.stdout, host == "linux-x86_64")

    def test_linux_native_tests_enable_swift_index_only(self):
        root = self.root / "bin"
        root.mkdir()
        swift = root / "swift"
        swift.write_text('#!/bin/bash\nif [[ "$1" == build ]]; then printf "%s\\n" "$TEST_BIN"; else printf "<%s>\\n" "$@"; fi\n')
        swift.chmod(0o755)
        uname = root / "uname"
        uname.write_text('#!/bin/bash\nprintf "%s\\n" "$TEST_OS"\n')
        uname.chmod(0o755)
        env = {**os.environ, "PATH": str(root) + os.pathsep + os.environ["PATH"],
               "TEST_BIN": str(self.root / "debug"), "TEST_OS": "Linux"}
        command = ["bash", str(cache.REPO / "tools/ci_swift_test.sh"),
                   "--scratch-path", str(self.root / "build")]
        native = ["--build-system", "native", "--disable-index-store"]
        result = subprocess.run(command + native, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("<-index-store-path>", result.stdout)
        self.assertIn("<" + env["TEST_BIN"] + "/index/store>", result.stdout)
        self.assertEqual(result.stdout.count("<-Xswiftc>"), 2)
        for os_name, flags in (("Linux", []), ("Darwin", native)):
            result = subprocess.run(command + flags, env={**env, "TEST_OS": os_name},
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn("<-Xswiftc>", result.stdout)

    def test_smoke_refuses_existing_fixture(self):
        fixture = self.root / "existing"
        fixture.mkdir()
        keep = fixture / "sentinel"
        keep.write_text("keep")
        env = {**os.environ, "RIVE_CI_SMOKE_FIXTURE": str(fixture)}
        result = subprocess.run(["bash", str(cache.REPO / "Tests/Smoke/swiftpm-resources.sh")],
                                env=env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(keep.read_text(), "keep")

    def test_size_cap_links_and_disabled_marker(self):
        args = self.args(scratch=False)
        with patch.object(cache, "CAP", 4), patch.object(cache, "output") as output:
            (self.cache / "object").write_bytes(b"1234")
            cache.eligibility(args)
            output.assert_called_with(save="true")
            (self.cache / "object").write_bytes(b"12345")
            cache.eligibility(args)
            output.assert_called_with(save="false")
            (self.cache / "object").write_bytes(b"1234")
            self.marker.touch()
            cache.eligibility(args)
            output.assert_called_with(save="false")
            self.marker.unlink()
            (self.cache / "link").symlink_to(self.root)
            cache.eligibility(args)
            output.assert_called_with(save="false")


if __name__ == "__main__":
    unittest.main()
