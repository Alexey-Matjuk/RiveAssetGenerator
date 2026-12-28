"""Unit coverage for optional CAS identity, fallback and size guard."""
import argparse
import os
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import ci_compiler_cache as cas


class CompilerCacheTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cache = self.root / "cas with spaces"
        self.cache.mkdir()
        self.marker = self.root / "disabled"

    def test_flags_are_individual_tokens(self):
        flags = cas.flags(self.cache)
        self.assertEqual(flags[::2], ["-Xcxx"] * (len(flags) // 2))
        self.assertIn(str(self.cache), flags)
        self.assertIn("-fcache-compile-job", flags)
        self.assertIn("-fdepscan=inline", flags)
        self.assertEqual(cas.cache_counts("compile job cache hit for 'x'\ncompile job cache miss for 'y'"), (1, 1))

    def test_keys_separate_host_config_sdk_and_source_identity(self):
        gitlink = b"160000 commit " + b"a" * 40 + b"\tSources/RiveRuntimeC/Runtime\n"
        objects = [gitlink]

        def capture(*args):
            return objects[0] if args[0] == "git" else " ".join(args).encode()

        with patch.object(cas, "capture", side_effect=capture), patch.object(cas.platform, "system", return_value="Linux"):
            key = cas.cache_key("linux-x86_64", "debug", "", "")
            self.assertEqual(key, cas.cache_key("linux-x86_64", "debug", "", ""))
            self.assertNotEqual(key, cas.cache_key("linux-x86_64", "release", "", ""))
            self.assertNotEqual(key, cas.cache_key("macos-aarch64", "debug", "", ""))
            self.assertNotEqual(key, cas.cache_key("linux-x86_64", "debug", "sdk", "b" * 64))
            with self.assertRaises(ValueError):
                cas.cache_key("linux-x86_64", "release", "sdk", "invalid")
            objects[0] = gitlink.replace(b"a" * 40, b"b" * 40)
            self.assertNotEqual(key, cas.cache_key("linux-x86_64", "debug", "", ""))
            objects[0] = b""
            with self.assertRaises(ValueError):
                cas.cache_key("linux-x86_64", "debug", "", "")

    def test_probe_failure_disables_optional_cache(self):
        args = argparse.Namespace(host="macos-aarch64", config="debug", sdk="", sdk_checksum="", cas=self.cache)
        with patch.object(cas, "cache_key", return_value="key"), patch.object(cas, "probe", return_value=False), patch.object(cas, "output") as output:
            cas.prepare(args)
            output.assert_called_once_with(enabled="false", key="")
        with patch.object(cas, "cache_key", return_value="key"), patch.object(cas, "probe", return_value=True), patch.object(cas, "output") as output:
            cas.prepare(args)
            output.assert_called_once_with(enabled="true", key="key")

    def args(self, enabled="true", scratch=True):
        return argparse.Namespace(enabled=enabled, cas=self.cache, disabled=self.marker,
                                  scratch=self.root / "build" if scratch else None,
                                  result=self.root / "result" if scratch else None,
                                  command=["--", "swift", "test"])

    def test_cached_failure_retries_fresh_and_disables_cache(self):
        args = self.args()
        with patch.object(cas, "execute", side_effect=[1, 0]) as execute:
            self.assertEqual(cas.run(args), 0)
            execute.assert_any_call(["swift", "test", "--scratch-path", str(args.scratch)], self.cache)
            execute.assert_called_with(["swift", "test", "--scratch-path", str(args.scratch) + "-uncached"])
            self.assertTrue(self.marker.exists())
            self.assertEqual(args.result.read_text().strip(), str(args.scratch) + "-uncached")
        with patch.object(cas, "execute", return_value=0) as execute:
            self.assertEqual(cas.run(self.args(scratch=False)), 0)
            execute.assert_called_once_with(["swift", "test"], None)

    def test_uncached_failure_is_not_swallowed(self):
        with patch.object(cas, "execute", side_effect=[1, 2]):
            self.assertEqual(cas.run(self.args()), 2)
        self.assertFalse((self.root / "result").exists())

    def test_probe_unavailable_runs_only_uncached(self):
        args = self.args(enabled="false")
        with patch.object(cas, "execute", return_value=0) as execute:
            self.assertEqual(cas.run(args), 0)
            execute.assert_called_once_with(["swift", "test", "--scratch-path", str(args.scratch) + "-uncached"], None)

    def test_workflow_sdk_args_are_bash_nounset_safe(self):
        # Exercise the actual workflow shell blocks, not a separate copy of
        # their array logic. macOS's built-in /bin/bash 3.2 treats expansion of
        # an empty array as an unbound variable under set -u.
        workflow = (cas.REPO / ".github/workflows/native-metadata.yml").read_text()

        def step(name):
            block = workflow.split(f"      - name: {name}\n", 1)[1].split("        run: |\n", 1)[1]
            commands = []
            for line in block.splitlines():
                if line and not line.startswith("          "):
                    break
                commands.append(line[10:])
            return "\n".join(commands)

        probe = step("Probe release-validation compiler CAS")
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
        for host, architecture in (("macos-aarch64", "arm64"), ("macos-x86_64", "x86_64"), ("linux-x86_64", "x86_64")):
            env = {**os.environ, "HOST": host, "TEST_ARCH": architecture, "RUNNER_TEMP": str(self.root),
                   "STATIC_SDK_CHECKSUM": "a" * 64, "CAS_ENABLED": "true"}
            for script, option in ((probe, "--sdk"), (build, "--swift-sdk")):
                result = subprocess.run(["/bin/bash", "-c", stubs + script], cwd=self.root,
                                        env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(f"<{option}>" in result.stdout, host == "linux-x86_64")

    def test_size_cap_links_and_disabled_marker(self):
        args = self.args(scratch=False)
        with patch.object(cas, "CAP", 4), patch.object(cas, "output") as output:
            (self.cache / "object").write_bytes(b"1234")
            cas.eligibility(args)
            output.assert_called_with(save="true")
            (self.cache / "object").write_bytes(b"12345")
            cas.eligibility(args)
            output.assert_called_with(save="false")
            (self.cache / "object").write_bytes(b"1234")
            self.marker.touch()
            cas.eligibility(args)
            output.assert_called_with(save="false")
            self.marker.unlink()
            (self.cache / "link").symlink_to(self.root)
            cas.eligibility(args)
            output.assert_called_with(save="false")


if __name__ == "__main__":
    unittest.main()
