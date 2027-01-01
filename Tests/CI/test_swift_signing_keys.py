"""Exercise the actual Linux key bootstrap script with deterministic HTTP/GPG responses."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "tools/import_swift_signing_keys.sh"
AUTO = "E813C892820A6FA13755B268F167DF1ACF9CE069"
RELEASE = "52BB7E3DE28A71BE22EC05FFEF80A866B47A981F"
WRONG = "A" * 40

# Model only the machine-readable outputs expected from curl/GPG. The real
# Linux workflow still uses real GPG and authentic HTTPS signing-key packets.
STUB = r'''
import json, os, pathlib, sys
root = pathlib.Path(os.environ['TEST_ROOT'])
plan = json.loads((root / 'plan.json').read_text())
command = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
if command == 'sleep':
    sys.exit(0)
if command == 'curl':
    url = args[-1]
    expected = 'AUTO' if 'automatic-signing-key-4' in url or '0x' + os.environ['AUTO'] in url else 'RELEASE'
    state_path = root / 'state.json'
    state = json.loads(state_path.read_text()) if state_path.exists() else {}
    index = state.get(expected, 0)
    state[expected] = index + 1
    state_path.write_text(json.dumps(state))
    with (root / 'downloads.jsonl').open('a') as log:
        log.write(json.dumps({'key':expected, 'url':url, 'args':args}) + '\n')
    response = plan[expected][index] if index < len(plan[expected]) else 'html'
    output = pathlib.Path(args[args.index('--output') + 1])
    if response == 'transport':
        sys.exit(22)
    if response == 'empty':
        output.write_bytes(b'')
    else:
        output.write_text(response + ':' + os.environ[expected])
    sys.exit(0)
if command == 'gpg':
    def pub(): print('pub:-:4096:1:123:0:0::::::')
    def fpr(value): print('fpr:::::::::' + value + ':')
    if '--show-keys' in args:
        response, expected = pathlib.Path(args[-1]).read_text().split(':', 1)
        wrong = os.environ['WRONG']
        if response == 'html':
            print('gpg: no valid OpenPGP data found.', file=sys.stderr)
            sys.exit(2)
        if response in ('valid', 'exit-with-matching', 'import-fails'):
            pub(); fpr(expected)
            print('uid:::::::::Swift Signing Key:')
            print('sub:-:4096:1:789:0:0::::::'); fpr(wrong)
            sys.exit(2 if response == 'exit-with-matching' else 0)
        if response == 'wrong-primary':
            pub(); fpr(wrong)
        elif response == 'matching-subkey':
            pub(); fpr(wrong); print('sub:-:4096:1:789:0:0::::::'); fpr(expected)
        elif response == 'two-primary':
            pub(); fpr(expected); pub(); fpr(wrong)
        elif response == 'missing-primary-fpr':
            pub(); print('sub:-:4096:1:789:0:0::::::'); fpr(expected)
        elif response == 'secret':
            pub(); fpr(expected); print('sec:-:4096:1:123:0:0::::::')
        else:
            sys.exit(3)
        sys.exit(0)
    if '--import' in args:
        response, expected = pathlib.Path(args[-1]).read_text().split(':', 1)
        with (root / 'imports.jsonl').open('a') as log:
            log.write(json.dumps({'response':response, 'fingerprint':expected}) + '\n')
        sys.exit(4 if response == 'import-fails' else 0)
    if '--fingerprint' in args:
        print(args[-1]); sys.exit(0)
sys.exit(5)
'''


class SwiftSigningKeysTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="swift-signing-keys-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in ("curl", "gpg", "sleep"):
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + STUB)
            path.chmod(0o755)
        self.runner = self.root / "runner"
        self.runner.mkdir()
        self.github_env = self.root / "github-env"

    def run_script(self, auto, release):
        (self.root / "plan.json").write_text(json.dumps({"AUTO": auto, "RELEASE": release}))
        env = {**os.environ, "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
               "TEST_ROOT": str(self.root), "RUNNER_TEMP": str(self.runner),
               "GITHUB_ENV": str(self.github_env), "GNUPGHOME": str(self.root / "must-not-use"),
               "AUTO": AUTO, "RELEASE": RELEASE, "WRONG": WRONG}
        return subprocess.run(["/bin/bash", str(SCRIPT)], env=env, cwd=REPO,
                              text=True, capture_output=True, timeout=20)

    def log(self, name):
        path = self.root / (name + ".jsonl")
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([entry["fingerprint"] for entry in self.log("imports")], [AUTO, RELEASE])
        self.assertTrue(all(entry["response"] == "valid" for entry in self.log("imports")))
        keyring = Path(self.github_env.read_text().strip().split("=", 1)[1])
        self.assertEqual(keyring.parent, self.runner)
        self.assertTrue(keyring.is_dir())
        self.assertEqual(keyring.stat().st_mode & 0o777, 0o700)
        self.assertFalse((self.root / "must-not-use").exists())
        self.assertFalse(list(self.runner.glob("swift-signing-key.*")))
        for entry in self.log("downloads"):
            self.assertTrue(entry["url"].startswith("https://"))
            self.assertEqual(entry["args"][entry["args"].index("--proto") + 1], "=https")
            self.assertEqual(entry["args"][entry["args"].index("--proto-redir") + 1], "=https")

    def test_valid_swift_keys_first_attempt(self):
        self.assert_success(self.run_script(["valid"], ["valid"]))
        self.assertEqual(len(self.log("downloads")), 2)
        self.assertTrue(all("swift.org/keys/" in entry["url"] for entry in self.log("downloads")))

    def test_transport_and_invalid_body_retry_then_fallback(self):
        self.assert_success(self.run_script(["transport", "valid"], ["empty", "html", "wrong-primary", "valid"]))
        release = [entry for entry in self.log("downloads") if entry["key"] == "RELEASE"]
        self.assertEqual(len(release), 4)
        self.assertTrue(all("swift.org/keys/" in entry["url"] for entry in release[:3]))
        self.assertEqual(release[3]["url"], "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x" + RELEASE)

    def test_matching_subkey_extra_primary_and_secret_are_rejected(self):
        self.assert_success(self.run_script(["matching-subkey", "two-primary", "secret", "missing-primary-fpr", "valid"], ["valid"]))
        self.assertEqual(len([entry for entry in self.log("downloads") if entry["key"] == "AUTO"]), 5)

    def test_parse_exit_nonzero_cannot_be_accepted_with_matching_output(self):
        self.assert_success(self.run_script(["exit-with-matching", "valid"], ["valid"]))
        self.assertEqual(len(self.log("downloads")), 3)

    def test_terminal_failure_never_imports_invalid_key_or_exports_keyring(self):
        result = self.run_script(["valid"], ["html", "empty", "wrong-primary", "matching-subkey", "two-primary"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing to continue", result.stderr)
        self.assertEqual(self.log("imports"), [{"response": "valid", "fingerprint": AUTO}])
        self.assertEqual(len(self.log("downloads")), 6)
        self.assertFalse(self.github_env.exists())
        self.assertFalse(list(self.runner.glob("swift-signing-key.*")))

    def test_import_failure_stops_before_second_key(self):
        result = self.run_script(["import-fails"], ["valid"])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.log("downloads")), 1)
        self.assertFalse(self.github_env.exists())

    def test_both_workflows_use_same_bootstrap_before_pinned_setup_swift(self):
        pin = "364295d9c23900ce04d4e5cc708387921b4e50f9"
        for name in ("native-validation", "release-artifacts"):
            workflow = (REPO / f".github/workflows/{name}.yml").read_text()
            self.assertEqual(workflow.count("run: ./tools/import_swift_signing_keys.sh"), 1)
            target = ("python3 tools/ci_swift_setup.py --version" if name == "native-validation"
                      else f"uses: swift-actions/setup-swift@{pin}")
            self.assertLess(workflow.index("run: ./tools/import_swift_signing_keys.sh"), workflow.index(target))
            self.assertNotIn("--skip-signature", workflow)
        wrapper = (REPO / "tools/ci_swift_setup.py").read_text()
        self.assertIn(f'ACTION_COMMIT = "{pin}"', wrapper)
        self.assertIn('ACTION_SHA256 = "58b0ff386ff216122528e110d56d0f500fb5cf6f11944e7fe7293ac357b51a52"', wrapper)
        self.assertIn('env["INPUT_SKIP-VERIFY-SIGNATURE"] = "false"', wrapper)
        self.assertNotIn('env["INPUT_SKIP-VERIFY-SIGNATURE"] = "true"', wrapper)


if __name__ == "__main__":
    unittest.main()
