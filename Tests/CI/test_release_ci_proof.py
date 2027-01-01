"""Exercise the release CI protocol in disposable Git histories, never real branches."""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
import ci_release_proof as proof
from ci_gate import evaluate, required_matrix, LANES


class FakeGitHub:
    def __init__(self, pr, manifest, after):
        self.pr = pr
        self.manifest = manifest
        self.run = {
            "id": 42, "run_attempt": 2, "workflow_id": 7, "path": proof.WORKFLOW,
            "event": "pull_request", "status": "completed", "conclusion": "success",
            "head_sha": pr["head"]["sha"], "head_branch": pr["head"]["ref"],
            "repository": {"id": 13, "full_name": proof.REPOSITORY},
            "head_repository": {"id": 13, "full_name": proof.REPOSITORY},
        }
        self.artifact = {
            "id": 99, "name": proof.artifact_name(42, 2), "size_in_bytes": 1024,
            "digest": "sha256:" + "a" * 64, "expired": False,
            "workflow_run": {"id": 42, "head_sha": pr["head"]["sha"],
                             "head_branch": pr["head"]["ref"], "repository_id": 13,
                             "head_repository_id": 13},
        }
        self.jobs = [{"name": name, "head_sha": pr["head"]["sha"], "status": "completed",
                      "conclusion": "success"} for name in sorted(proof.JOBS)]
        self.after = after
        self.associated = [{"number": pr["number"]}]
        self.artifacts = [self.artifact]

    def responses(self):
        return {
            f"/commits/{self.after}/pulls?per_page=20": self.associated,
            f"/pulls/{self.pr['number']}": self.pr,
            "/actions/workflows/native-metadata.yml": {"id": 7, "path": proof.WORKFLOW},
            f"/actions/workflows/7/runs?event=pull_request&status=success&head_sha={self.pr['head']['sha']}&per_page=10":
                {"workflow_runs": [self.run]},
            "/actions/runs/42/artifacts?per_page=100": {"artifacts": self.artifacts},
            "/actions/runs/42/jobs?filter=latest&per_page=100": {"jobs": self.jobs},
        }

    def json(self, path):
        return self.responses()[path]

    def proof(self, artifact):
        return self.manifest


def archive(manifest, filename=proof.PROOF_FILE):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr(filename, json.dumps(manifest))
    return buffer.getvalue()


class ReleaseProofTests(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.tmp = Path(t.name)
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI fixture")
        self.git("config", "user.email", "ci@example.invalid")
        self.write("README.md", "base")
        self.base = self.commit("base")
        self.git("checkout", "-qb", "release/fake")
        self.write("README.md", "release documentation")
        self.write("Source.swift", "let release = true")
        self.head = self.commit("release")
        self.git("checkout", "-q", "main")
        self.git("merge", "--no-ff", "-qm", "prospective GitHub merge", self.head)
        self.tested = self.git("rev-parse", "HEAD")
        ref = {"full_name": proof.REPOSITORY}
        self.pr = {"number": 12, "merged": True,
                   "head": {"ref": "release/fake", "sha": self.head, "repo": ref.copy()},
                   "base": {"ref": "main", "sha": self.base, "repo": ref.copy()}}
        self.pr_event = {"number": 12, "pull_request": self.pr}
        self.record_env = {"GITHUB_REPOSITORY": proof.REPOSITORY,
                           "GITHUB_EVENT_NAME": "pull_request", "GITHUB_SHA": self.tested,
                           "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "2"}
        self.manifest = proof.record(self.repo, self.pr_event, self.record_env)
        # Production can create a different commit SHA with the same tree.
        self.git("reset", "--hard", self.base)
        self.git("merge", "--no-ff", "-qm", "actual merged release", self.head)
        self.after = self.git("rev-parse", "HEAD")
        self.assertNotEqual(self.after, self.tested)
        self.pr["merge_commit_sha"] = self.after
        self.event = {"before": self.base, "after": self.after, "ref": "refs/heads/main", "forced": False}
        self.env = {"GITHUB_REPOSITORY": proof.REPOSITORY, "GITHUB_EVENT_NAME": "push",
                    "GITHUB_REF": "refs/heads/main", "GITHUB_SHA": self.after}
        self.api = FakeGitHub(self.pr, self.manifest, self.after)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True,
                                       stderr=subprocess.DEVNULL).strip()

    def write(self, name, content):
        (self.repo / name).write_text(content)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-qm", message, "--allow-empty")
        return self.git("rev-parse", "HEAD")

    def verify(self):
        return proof.verify(self.repo, self.event, self.env, self.api)

    def test_same_tree_different_merge_commit_reuses_complete_release_validation(self):
        self.assertEqual(proof.tree(self.repo, self.after), self.manifest["tree"])
        self.assertEqual(self.verify(), 42)
        matrix = required_matrix("full", "push")
        skipped = {key: "skipped" for key, _, _ in LANES}
        self.assertEqual(evaluate("success", "full", skipped, matrix, "push", reuse_run=str(self.verify()))[:2],
                         (True, "reused"))

    def test_squash_merge_same_tree_reuses(self):
        self.git("reset", "--hard", self.base)
        self.git("merge", "--squash", self.head)
        self.after = self.commit("squash release")
        self.pr["merge_commit_sha"] = self.after
        self.event["after"] = self.env["GITHUB_SHA"] = self.api.after = self.after
        self.assertEqual(self.verify(), 42)

    def test_hotfix_changes_main_base_and_tree_without_git_conflict(self):
        self.git("reset", "--hard", self.base)
        self.write("Hotfix.swift", "let hotfix = 1")
        hotfix = self.commit("hotfix")
        self.git("merge", "--no-ff", "-qm", "merge after hotfix", self.head)
        after = self.git("rev-parse", "HEAD")
        self.pr["merge_commit_sha"] = after
        self.event.update(before=hotfix, after=after)
        self.env["GITHUB_SHA"] = self.api.after = after
        with self.assertRaises(ValueError):
            self.verify()
        self.assertTrue(evaluate("success", "full", {k: "success" for k, _, _ in LANES},
                                 required_matrix("full", "push"), "push")[0])

    def test_changed_merge_tree_with_same_base_is_not_reused(self):
        self.git("reset", "--hard", self.base)
        self.git("merge", "--no-ff", "--no-commit", self.head)
        self.write("Source.swift", "let unexpected = true")
        after = self.commit("different actual merge")
        self.pr["merge_commit_sha"] = after
        self.event["after"] = self.env["GITHUB_SHA"] = self.api.after = after
        with self.assertRaises(ValueError):
            self.verify()

    def test_untested_main_base_even_when_tree_identical_falls_back(self):
        self.git("reset", "--hard", self.base)
        before = self.commit("new empty main commit")
        self.git("merge", "--no-ff", "-qm", "merge after new base", self.head)
        after = self.git("rev-parse", "HEAD")
        self.pr["merge_commit_sha"] = after
        self.event.update(before=before, after=after)
        self.env["GITHUB_SHA"] = self.api.after = after
        self.assertEqual(proof.tree(self.repo, after), self.manifest["tree"])
        with self.assertRaises(ValueError):
            self.verify()

    def test_not_release_or_not_merged_or_wrong_repository_is_rejected(self):
        for edits in ({"merged": False}, {"merge_commit_sha": self.tested},
                      {"head": {**self.pr["head"], "ref": "feature/fake"}},
                      {"head": {**self.pr["head"], "repo": {"full_name": "fork/other"}}},
                      {"base": {**self.pr["base"], "ref": "develop"}}):
            with self.subTest(edits=edits):
                original = self.api.pr
                self.api.pr = {**original, **edits}
                with self.assertRaises(ValueError):
                    self.verify()
                self.api.pr = original

    def test_every_workflow_run_identity_field_is_required(self):
        for key, wrong in (("event", "push"), ("status", "in_progress"), ("conclusion", "failure"),
                           ("conclusion", "cancelled"), ("path", ".github/workflows/other.yml"),
                           ("workflow_id", 8), ("head_sha", self.base), ("head_branch", "feature/x"),
                           ("head_repository", {"id": 14, "full_name": "fork/other"})):
            with self.subTest(key=key, wrong=wrong), patch.dict(self.api.run, {key: wrong}):
                with self.assertRaises(ValueError):
                    self.verify()

    def test_every_required_job_must_have_completed_successfully(self):
        for job in self.api.jobs:
            for result in ("failure", "cancelled", "skipped", "neutral"):
                with self.subTest(job=job["name"], result=result), patch.dict(job, {"conclusion": result}):
                    with self.assertRaises(ValueError):
                        self.verify()
        self.api.jobs.pop()
        with self.assertRaises(ValueError):
            self.verify()

    def test_missing_or_expired_or_wrong_attempt_artifact_is_not_reused(self):
        for key, val in (("expired", True), ("name", proof.artifact_name(42, 1)),
                         ("size_in_bytes", proof.LIMIT + 1), ("digest", ""),
                         ("workflow_run", {**self.api.artifact["workflow_run"], "id": 43})):
            with self.subTest(key=key), patch.dict(self.api.artifact, {key: val}):
                with self.assertRaises(ValueError):
                    self.verify()
        self.api.artifacts.clear()
        with self.assertRaises(ValueError):
            self.verify()

    def test_proof_all_fields_bound_to_this_run_and_merge(self):
        for key, val in (("schema", 2), ("scope", "docs"), ("run_id", 43), ("run_attempt", 1),
                         ("pull_request", 11), ("head_sha", self.base), ("base_sha", self.head),
                         ("merge_sha", "invalid"), ("tree", self.base), ("repository", "fork/repo"),
                         ("workflow", "other"), ("head_ref", "release/other")):
            with self.subTest(key=key), patch.dict(self.manifest, {key: val}):
                with self.assertRaises(ValueError):
                    self.verify()

    def test_proof_not_recorded_for_nonrelease_or_nonmerge_checkout(self):
        self.git("checkout", "--detach", self.head)
        with self.assertRaises(ValueError):
            proof.record(self.repo, self.pr_event, self.record_env)
        self.git("checkout", "--detach", self.tested)
        with patch.dict(self.pr["head"], {"ref": "feature/fake"}):
            with self.assertRaises(ValueError):
                proof.record(self.repo, self.pr_event, self.record_env)

    def test_wrong_event_or_forced_push_never_reuses(self):
        with patch.dict(self.event, {"forced": True}):
            with self.assertRaises(ValueError):
                self.verify()
        with patch.dict(self.env, {"GITHUB_EVENT_NAME": "workflow_dispatch"}):
            with self.assertRaises(ValueError):
                self.verify()
        with patch.dict(self.env, {"GITHUB_REF": "refs/heads/release/fake"}):
            with self.assertRaises(ValueError):
                self.verify()

    def test_archive_checks_digest_file_name_and_bounds(self):
        raw = archive(self.manifest)
        self.assertEqual(proof.decode_proof(raw), self.manifest)
        with self.assertRaises(ValueError):
            proof.decode_proof(archive(self.manifest, "../unexpected.json"))
        with self.assertRaises(ValueError):
            proof.decode_proof(archive({"oversized": "X" * proof.LIMIT}))
        client = proof.GitHub()
        with patch.object(client, "raw", return_value=raw):
            with self.assertRaises(ValueError):
                client.proof(self.api.artifact)
            self.api.artifact["digest"] = "sha256:" + hashlib.sha256(raw).hexdigest()
            self.assertEqual(client.proof(self.api.artifact), self.manifest)

    def test_actual_cli_main_step_with_mocked_gh_and_missing_proof_fallback(self):
        # Exercise the real subprocess CLI, ZIP, output file and required gate;
        # no network, real GitHub branches, or heavy runner jobs are involved.
        raw = archive(self.manifest)
        self.api.artifact["digest"] = "sha256:" + hashlib.sha256(raw).hexdigest()
        self.api.artifact["size_in_bytes"] = len(raw)
        fixture = self.tmp / "responses.json"
        fixture.write_text(json.dumps(self.api.responses()))
        artifact = self.tmp / "artifact.zip"
        artifact.write_bytes(raw)
        gh = self.tmp / "gh"
        gh.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
path = sys.argv[-1].split("RiveAssetGenerator", 1)[1]
if path == "/actions/artifacts/99/zip":
    sys.stdout.buffer.write(Path(os.environ["FAKE_ARCHIVE"]).read_bytes())
else:
    print(json.dumps(json.loads(Path(os.environ["FAKE_RESPONSES"]).read_text())[path]))
""")
        gh.chmod(0o755)
        event_path = self.tmp / "push.json"
        event_path.write_text(json.dumps(self.event))
        output = self.tmp / "output"
        output.write_text("")
        env = {**os.environ, **self.env, "GITHUB_EVENT_PATH": str(event_path),
               "GITHUB_OUTPUT": str(output), "PATH": f"{self.tmp}:{os.environ['PATH']}",
               "FAKE_RESPONSES": str(fixture), "FAKE_ARCHIVE": str(artifact)}
        command = [sys.executable, str(ROOT / "tools/ci_release_proof.py"), "verify", "--repo", str(self.repo)]
        run = subprocess.run(command, env=env, capture_output=True, text=True, check=True)
        self.assertIn("/actions/runs/42", run.stdout)
        self.assertEqual(output.read_text(), "run_id=42\n")
        # Invalidates the proof as an actual missing/corrupt artifact would.
        artifact.write_bytes(b"invalid")
        output.write_text("")
        run = subprocess.run(command, env=env, capture_output=True, text=True, check=True)
        self.assertIn("run all validation", run.stdout)
        self.assertEqual(output.read_text(), "")


if __name__ == "__main__":
    unittest.main()
