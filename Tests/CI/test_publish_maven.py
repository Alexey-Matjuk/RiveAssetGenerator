"""Offline Maven publishing guard and Portal contract tests."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch
import sys
from urllib.error import HTTPError
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import publish_maven as maven
import configure_maven_signing as configure
from test_publish_release import FakeGitHub, VERSION, SOURCE, RUN_ID


class TestMavenPublication(unittest.TestCase):
    def test_workflow_secrets_only_in_owner_release_job(self):
        root = Path(__file__).resolve().parents[2] / ".github/workflows"
        workflow = (root / "publish-maven.yml").read_text()
        self.assertIn("environment: maven-central", workflow)
        self.assertIn("github.ref == 'refs/heads/main' && github.ref_protected", workflow)
        self.assertIn("github.actor == 'Alexey-Matjuk' && github.triggering_actor == 'Alexey-Matjuk'", workflow)
        self.assertNotIn("pull_request:", workflow)
        self.assertNotIn("contents: write", workflow)
        self.assertNotIn("secrets.", workflow.split("  verify:", 1)[1])
        combined = (root / "build-and-publish-release.yml").read_text()
        self.assertIn("needs: [build, publish]", combined)
        self.assertNotIn("uses: ./.github/workflows/publish-maven.yml", combined)
        self.assertNotIn("workflow_call:", workflow)
        self.assertIn("confirm_no_pending_deployment:", workflow)
        publish_job = combined.split("  maven:\n", 1)[1].split("  maven-verify:\n", 1)[0]
        self.assertIn("environment: maven-central", publish_job)
        self.assertIn("github.ref == 'refs/heads/main' && github.ref_protected", publish_job)
        self.assertIn("github.actor == 'Alexey-Matjuk' && github.triggering_actor == 'Alexey-Matjuk'", publish_job)
        self.assertIn("github.workflow_sha == github.sha", publish_job)
        self.assertIn("group: rive-assets-maven-publish", publish_job)
        self.assertIn("run: python3 tools/publish_maven.py", publish_job)
        self.assertNotIn("secrets.", combined.split("  maven:\n", 1)[0])
        self.assertNotIn("secrets.", combined.split("  maven-verify:\n", 1)[1])
        self.assertNotIn("contents: write", publish_job)

    def test_setup_operations_fail_closed(self):
        configure.check_operation("initialize", [configure.SETUP])
        configure.check_operation("rotate", [configure.SETUP, configure.SECRET])
        for operation, names in (("initialize", [configure.SETUP, configure.SECRET]),
                                 ("rotate", [configure.SETUP]), ("initialize", []), ("invalid", [configure.SETUP])):
            with self.assertRaises(ValueError):
                configure.check_operation(operation, names)

    def test_setup_workflow_is_manual_and_isolated(self):
        root = Path(__file__).resolve().parents[2] / ".github/workflows"
        workflow = (root / "configure-maven-signing.yml").read_text()
        self.assertIn("environment: maven-central", workflow)
        self.assertIn("github.ref == 'refs/heads/main' && github.ref_protected", workflow)
        self.assertIn("github.actor == 'Alexey-Matjuk' && github.triggering_actor == 'Alexey-Matjuk'", workflow)
        self.assertNotIn("pull_request:", workflow)
        self.assertNotIn("upload-artifact", workflow)
        self.assertNotIn("MAVEN_SETUP_TOKEN", (root / "publish-maven.yml").read_text())
        for workflow in ("native-metadata.yml", "native-validation.yml", "warm-compiler-cache.yml"):
            self.assertNotIn("MAVEN_SIGNING_CREDENTIALS", (root / workflow).read_text())

    def test_manual_recovery_accepts_successful_combined_build(self):
        api = FakeGitHub()
        path = maven.github.COMBINED_WORKFLOW
        run = api.responses[f"/actions/runs/{RUN_ID}"]
        run.update(path=path, actor={"login": maven.github.OWNER}, triggering_actor={"login": maven.github.OWNER})
        api.responses[f"/actions/workflows/{Path(path).name}"] = {"id": run["workflow_id"], "path": path}
        env = {"GITHUB_WORKFLOW_SHA": SOURCE, "GITHUB_WORKFLOW_REF": f"{maven.github.REPOSITORY}/{maven.WORKFLOW}@refs/heads/main"}
        self.assertEqual(maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)["id"], 9)
        with self.assertRaises(ValueError):
            maven.github.validate_run(api, RUN_ID, SOURCE, VERSION)
        for key, wrong in (("conclusion", "failure"), ("status", "in_progress"), ("path", "other.yml"),
                           ("actor", {"login": "someone-else"}), ("triggering_actor", {"login": "someone-else"})):
            with self.subTest(key=key):
                original = run[key]
                run[key] = wrong
                with self.assertRaises(ValueError):
                    maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)
                run[key] = original

    def failed_maven_only_api(self):
        api = FakeGitHub()
        path = maven.github.COMBINED_WORKFLOW
        run = api.responses[f"/actions/runs/{RUN_ID}"]
        run.update(path=path, actor={"login": maven.github.OWNER},
                   triggering_actor={"login": maven.github.OWNER},
                   run_attempt=1, conclusion="failure")
        api.responses[f"/actions/workflows/{Path(path).name}"] = {"id": run["workflow_id"], "path": path}
        names = [("build / validate", "success"),
                 ("build / host-cli (ubuntu-24.04, linux-x86_64)", "success"),
                 ("build / host-cli (macos-26, macos-aarch64)", "success"),
                 ("build / assemble", "success"), ("publish / publish", "success"),
                 ("publish / verify", "success"), ("maven / publish", "failure"),
                 ("maven / verify", "skipped")]
        jobs = [{"id": index + 1, "name": name, "conclusion": conclusion,
                 "run_id": RUN_ID, "head_sha": SOURCE, "run_attempt": 1, "status": "completed"}
                for index, (name, conclusion) in enumerate(names)]
        api.responses[f"/actions/runs/{RUN_ID}/jobs?per_page=100"] = {
            "total_count": len(jobs), "jobs": jobs}
        return api

    def test_confirmed_maven_only_failure_recovers_exact_original_kit(self):
        env = {"GITHUB_WORKFLOW_SHA": SOURCE,
               "GITHUB_WORKFLOW_REF": f"{maven.github.REPOSITORY}/{maven.WORKFLOW}@refs/heads/main",
               "CONFIRM_NO_PENDING_DEPLOYMENT": "true"}
        api = self.failed_maven_only_api()
        self.assertEqual(maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)["id"], 9)
        # GitHub release recovery cannot republish or accept a failed run.
        with self.assertRaises(ValueError):
            maven.github.validate_run(api, RUN_ID, SOURCE, VERSION,
                                      workflow_path=maven.github.COMBINED_WORKFLOW)
        self.assertTrue(all(method == "GET" for method, _ in api.calls))
        for flag in ("", "false"):
            with self.assertRaisesRegex(ValueError, "Confirm no pending"):
                maven.checked_artifact(self.failed_maven_only_api(),
                                       {**env, "CONFIRM_NO_PENDING_DEPLOYMENT": flag}, VERSION, RUN_ID, SOURCE, SOURCE)

    def test_failed_combined_recovery_rejects_incomplete_or_unverified_stage(self):
        env = {"GITHUB_WORKFLOW_SHA": SOURCE,
               "GITHUB_WORKFLOW_REF": f"{maven.github.REPOSITORY}/{maven.WORKFLOW}@refs/heads/main",
               "CONFIRM_NO_PENDING_DEPLOYMENT": "true"}
        for index in range(6):
            with self.subTest(failed_stage=index):
                api = self.failed_maven_only_api()
                api.responses[f"/actions/runs/{RUN_ID}/jobs?per_page=100"]["jobs"][index]["conclusion"] = "failure"
                with self.assertRaisesRegex(ValueError, "Maven-only failure"):
                    maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)
        for fault in ("missing", "duplicate", "pagination", "wronghead", "wrongrun",
                      "wrongattempt", "inprogress", "rerun", "artifact"):
            with self.subTest(fault=fault):
                api = self.failed_maven_only_api()
                result = api.responses[f"/actions/runs/{RUN_ID}/jobs?per_page=100"]
                if fault == "missing":
                    result["jobs"].pop()
                    result["total_count"] -= 1
                elif fault == "duplicate":
                    result["jobs"][-1] = result["jobs"][0].copy()
                elif fault == "pagination":
                    result["total_count"] += 1
                elif fault == "wronghead":
                    result["jobs"][0]["head_sha"] = "b" * 40
                elif fault == "wrongrun":
                    result["jobs"][0]["run_id"] = RUN_ID + 1
                elif fault == "wrongattempt":
                    result["jobs"][0]["run_attempt"] = 2
                elif fault == "inprogress":
                    result["jobs"][0]["status"] = "in_progress"
                elif fault == "rerun":
                    api.responses[f"/actions/runs/{RUN_ID}"]["run_attempt"] = 2
                else:
                    api.responses["/actions/artifacts/9"]["digest"] = "sha256:" + "0" * 64
                with self.assertRaises(ValueError):
                    maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)
                self.assertTrue(all(method == "GET" for method, _ in api.calls))

    def test_manual_recovery_requires_exact_unambiguous_build_artifact(self):
        env = {"GITHUB_WORKFLOW_SHA": SOURCE, "GITHUB_WORKFLOW_REF": f"{maven.github.REPOSITORY}/{maven.WORKFLOW}@refs/heads/main"}
        self.assertEqual(maven.checked_artifact(FakeGitHub(), env, VERSION, RUN_ID, SOURCE, SOURCE)["id"], 9)
        for fault in ("pagination", "duplicate", "origin", "readback"):
            with self.subTest(fault=fault):
                api = FakeGitHub()
                artifacts = api.responses[f"/actions/runs/{RUN_ID}/artifacts?per_page=100"]
                if fault == "pagination":
                    artifacts["total_count"] = 2
                elif fault == "duplicate":
                    artifacts["total_count"] = 2
                    artifacts["artifacts"] *= 2
                elif fault == "origin":
                    artifacts["artifacts"][0]["workflow_run"]["id"] = RUN_ID + 1
                else:
                    api.responses["/actions/artifacts/9"]["digest"] = "sha256:" + "0" * 64
                with self.assertRaises(ValueError):
                    maven.checked_artifact(api, env, VERSION, RUN_ID, SOURCE, SOURCE)
                self.assertTrue(all(method == "GET" for method, _ in api.calls))

    def test_rejected_untrusted_workflow(self):
        api = FakeGitHub()
        with self.assertRaises(ValueError):
            maven.checked_artifact(api, {"GITHUB_WORKFLOW_SHA": SOURCE, "GITHUB_WORKFLOW_REF": "other"}, VERSION, RUN_ID, SOURCE, SOURCE)
        self.assertFalse(api.calls)

    def test_upload_is_automatic_and_only_once(self):
        portal = maven.Portal("fixture-user", "fixture-password")
        deployment = "28570f16-da32-4c14-bd2e-c1acc0782365"
        portal.request = Mock(return_value=deployment.encode())
        with TemporaryDirectory() as temp:
            zip_path = Path(temp) / "central-upload.zip"
            zip_path.write_bytes(b"fixture bundle")
            self.assertEqual(portal.upload(zip_path, VERSION), deployment)
        endpoint, params, body, content_type = portal.request.call_args.args
        self.assertEqual(endpoint, "upload")
        self.assertEqual(params["publishingType"], "AUTOMATIC")
        self.assertIn(b'name="bundle"', body)
        self.assertIn(b"fixture bundle", body)
        self.assertTrue(content_type.startswith("multipart/form-data; boundary="))
        portal.request.assert_called_once()

    def test_polling_does_not_upload_or_delete(self):
        import json
        portal = maven.Portal("fixture-user", "fixture-password")
        deployment = "28570f16-da32-4c14-bd2e-c1acc0782365"
        portal.request = Mock(side_effect=[json.dumps({"deploymentId": deployment, "deploymentState": state}).encode()
                                         for state in ("PENDING", "PUBLISHED")])
        with patch.object(maven.time, "sleep"):
            portal.wait(deployment)
        self.assertEqual([call.args[0] for call in portal.request.call_args_list], ["status", "status"])

    @unittest.skipUnless(shutil.which("gpg") and shutil.which("gpgconf"), "GnuPG not installed")
    def test_noninteractive_signing_with_disposable_key(self):
        password = b"fixture-only-passphrase"
        with TemporaryDirectory(prefix="rive-qa-", dir="/tmp") as temp:
            root = Path(temp)
            home = root / "key"
            home.mkdir(mode=0o700)
            env = {**os.environ, "GNUPGHOME": str(home)}
            if not (Path(subprocess.check_output(["gpgconf", "--list-dirs", "libexecdir"], env=env)
                         .decode().strip()) / "gpg-preset-passphrase").is_file():
                self.skipTest("gpg-preset-passphrase not installed")
            args = ["gpg", "--batch", "--pinentry-mode", "loopback", "--passphrase-fd", "0"]
            try:
                subprocess.run(args + ["--quick-generate-key", "Rive disposable CI <fixture@example.invalid>",
                                       "rsa2048", "sign,cert", "1d"], input=password + b"\n", env=env, check=True)
                listing = subprocess.check_output(["gpg", "--batch", "--with-colons", "--list-keys"], env=env).decode()
                fingerprint = next(line.split(":")[9] for line in listing.splitlines() if line.startswith("fpr:"))
                key = subprocess.run(args + ["--armor", "--export-secret-keys", fingerprint], input=password + b"\n",
                                     env=env, check=True, stdout=subprocess.PIPE).stdout.decode()
                payload = root / "fixture.jar"
                payload.write_bytes(b"test artifact")
                bundle = root / "signed.zip"
                with maven.signing_key(key, password.decode(), fingerprint):
                    maven.central.sign_bundle(root, [payload], maven.central.artifact_manifest(root, [payload]),
                                              fingerprint, bundle)
                with ZipFile(bundle) as archive:
                    self.assertEqual(set(archive.namelist()), {"fixture.jar", "fixture.jar.asc", "fixture.jar.md5", "fixture.jar.sha1"})
                    self.assertEqual(archive.read("fixture.jar"), payload.read_bytes())
            finally:
                subprocess.run(["gpgconf", "--kill", "gpg-agent"], env=env, check=False)

    def test_existing_artifacts_match_exact_bytes_or_stop(self):
        from io import BytesIO
        with TemporaryDirectory() as temp:
            repository = Path(temp)
            files = [repository / "one.jar", repository / "two.jar"]
            for file in files:
                file.write_bytes(b"fixture")
            def missing():
                return HTTPError("https://repo.maven.apache.org", 404, "Not Found", {}, None)
            with patch.object(maven, "build_opener") as opener:
                opener.return_value.open.side_effect = [BytesIO(b"fixture"), BytesIO(b"fixture")]
                self.assertTrue(maven.public_artifacts(repository, files))
                opener.return_value.open.side_effect = [missing(), missing()]
                self.assertFalse(maven.public_artifacts(repository, files))
                opener.return_value.open.side_effect = [BytesIO(b"fixture"), missing()]
                with self.assertRaisesRegex(ValueError, "Only some"):
                    maven.public_artifacts(repository, files)
                opener.return_value.open.side_effect = [BytesIO(b"wrong")]
                with self.assertRaisesRegex(ValueError, "Different artifact"):
                    maven.public_artifacts(repository, files)


if __name__ == "__main__":
    unittest.main()
