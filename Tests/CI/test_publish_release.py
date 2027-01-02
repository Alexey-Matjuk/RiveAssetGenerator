"""Offline release publisher regression: no network, no real publication."""
from copy import deepcopy
from contextlib import nullcontext, redirect_stdout
from io import BytesIO, StringIO
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import unquote
from unittest.mock import Mock, patch
from zipfile import ZipFile, ZipInfo

from test_swiftpm_distribution import binary, git, PLUGIN, REPO, LIBRARY_SOURCES

sys.path.insert(0, str(REPO / "tools"))
import central_bundle as central
import publish_release as publisher
from verify_release_kit import materialize

SOURCE = "a" * 40
DIST = "b" * 40
TREE = "c" * 40
VERSION = "0.1.1"
RUN_ID = 41
RELEASE_ID = 42


class FakeGitHub:
    def __init__(self, corrupt_upload=False, deny_source_tag=False):
        repo = {"id": 7, "full_name": publisher.REPOSITORY, "default_branch": "main", "private": False}
        run = {"id": RUN_ID, "workflow_id": 8, "path": publisher.SOURCE_WORKFLOW, "event": "workflow_dispatch",
               "head_branch": "main", "head_sha": SOURCE, "status": "completed", "conclusion": "success",
               "repository": repo, "head_repository": repo}
        artifact = {"id": 9, "name": "release-kit-" + VERSION, "expired": False,
                    "expires_at": "2099-01-01T00:00:00Z", "size_in_bytes": 100,
                    "digest": "sha256:" + "d" * 64, "workflow_run": {"id": RUN_ID,
                    "repository_id": 7, "head_repository_id": 7, "head_branch": "main", "head_sha": SOURCE}}
        self.responses = {"": repo, "/actions/workflows/release-artifacts.yml": {"id": 8, "path": publisher.SOURCE_WORKFLOW},
                          f"/actions/runs/{RUN_ID}": run,
                          f"/actions/runs/{RUN_ID}/artifacts?per_page=100": {"total_count": 1, "artifacts": [artifact]},
                          "/actions/artifacts/9": deepcopy(artifact)}
        self.calls, self.refs, self.assets, self.entries = [], {}, [], []
        self.release = None
        self.corrupt_upload, self.deny_source_tag = corrupt_upload, deny_source_tag
        self.ref_writes = []

    def json(self, path, method="GET", payload=None, *, missing=False, upload=None):
        self.calls.append((method, path))
        if path in self.responses:
            return deepcopy(self.responses[path])
        if path.startswith("/git/ref/"):
            ref = path.removeprefix("/git/ref/")
            return {"ref": "refs/" + ref, "object": {"type": "commit", "sha": self.refs[ref]}} if ref in self.refs else None
        if method == "DELETE":
            assert path == f"/git/refs/heads/release/{VERSION}" and self.release["immutable"]
            assert self.refs["tags/" + VERSION] == self.refs["heads/release/" + VERSION] == DIST
            del self.refs["heads/release/" + VERSION]
            return None
        if path.startswith("/releases?per_page="):
            return [self.release] if self.release else []
        if method == "POST":
            if path == "/git/blobs":
                import base64
                data = base64.b64decode(payload["content"])
                return {"sha": hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()}
            if path == "/git/trees":
                self.entries = payload["tree"]
                return {"sha": TREE}
            if path == "/git/commits":
                assert payload["parents"] == [] and payload["tree"] == TREE
                return {"sha": DIST}
            if path == "/git/refs":
                tag = payload["ref"].removeprefix("refs/")
                self.ref_writes.append((tag, payload["sha"]))
                assert tag not in self.refs
                if self.deny_source_tag and tag == "tags/source/" + VERSION:
                    raise ValueError("GitHub API POST /git/refs: HTTP 403 (Resource not accessible by integration)")
                self.refs[tag] = payload["sha"]
                return {}
            if path == "/releases":
                assert self.release is None and payload["draft"] is True and "tags/" + VERSION not in self.refs
                self.release = {**payload, "id": RELEASE_ID, "immutable": False}
                return self.release
            if path.startswith(f"/releases/{RELEASE_ID}/assets?name="):
                name = unquote(path.split("?name=")[1])
                assert name not in [x["name"] for x in self.assets] and self.release["draft"]
                item = {"name": name, "state": "uploaded", "size": upload.stat().st_size,
                        "digest": "sha256:" + hashlib.sha256(upload.read_bytes()).hexdigest()}
                if self.corrupt_upload:
                    item["digest"] = "sha256:" + "0" * 64
                self.assets.append(item)
                return item
        if path == f"/git/trees/{TREE}?recursive=1":
            dirs = {str(p) for e in self.entries for p in PurePosixPath(e["path"]).parents} - {"."}
            return {"sha": TREE, "truncated": False, "tree": self.entries + [{"path": p, "mode": "040000", "type": "tree", "sha": TREE} for p in dirs]}
        if path == f"/git/commits/{DIST}":
            return {"sha": DIST, "tree": {"sha": TREE}, "parents": []}
        if path == f"/releases/{RELEASE_ID}/assets":
            raise AssertionError("Expected bounded asset list")
        if path == f"/releases/{RELEASE_ID}/assets?per_page=100":
            return self.assets
        if path == f"/releases/{RELEASE_ID}":
            if method == "PATCH":
                assert payload == {"draft": False} and len(self.assets) == 6
                assert "tags/" + VERSION not in self.refs and self.refs["tags/source/" + VERSION] == SOURCE
                self.refs["tags/" + VERSION] = DIST
                self.release.update(draft=False, immutable=True)
            return self.release
        raise AssertionError((method, path))


class PublishTests(unittest.TestCase):
    def test_dispatch_validation_and_exact_run(self):
        env = {"GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REPOSITORY": publisher.REPOSITORY,
               "GITHUB_REF": "refs/heads/main", "GITHUB_REF_PROTECTED": "true", "GITHUB_ACTOR": publisher.OWNER,
               "GITHUB_TRIGGERING_ACTOR": publisher.OWNER, "GITHUB_SHA": SOURCE}
        self.assertEqual(publisher.context(env), SOURCE)
        self.assertEqual(publisher.validate_inputs(VERSION, str(RUN_ID), SOURCE), RUN_ID)
        for key, value in (("GITHUB_EVENT_NAME", "pull_request"), ("GITHUB_REPOSITORY", "fork/project"),
                           ("GITHUB_REF_PROTECTED", "false"), ("GITHUB_ACTOR", "someone-else"), ("GITHUB_TRIGGERING_ACTOR", "someone-else")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                publisher.context({**env, key: value})
        for values in (("0.1.1;bad", "41", SOURCE), (VERSION, "41;bad", SOURCE), (VERSION, "41", "main")):
            with self.assertRaises(ValueError):
                publisher.validate_inputs(*values)
        api = FakeGitHub()
        self.assertEqual(publisher.validate_run(api, RUN_ID, SOURCE, VERSION)["id"], 9)
        for key, wrong in (("status", "in_progress"), ("conclusion", "failure"), ("event", "push"),
                           ("head_branch", "feature"), ("head_sha", DIST), ("workflow_id", 999), ("path", "wrong.yml")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bad = FakeGitHub()
                bad.responses[f"/actions/runs/{RUN_ID}"][key] = wrong
                publisher.validate_run(bad, RUN_ID, SOURCE, VERSION)
        for key, wrong in (("expired", True), ("name", "release-kit-0.1.0"), ("digest", "sha1:abc"), ("size_in_bytes", 0)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bad = FakeGitHub()
                bad.responses[f"/actions/runs/{RUN_ID}/artifacts?per_page=100"]["artifacts"][0][key] = wrong
                publisher.validate_run(bad, RUN_ID, SOURCE, VERSION)
        bad = FakeGitHub()
        bad.responses["/actions/artifacts/9"]["digest"] = "sha256:" + "0" * 64
        with self.assertRaisesRegex(ValueError, "metadata changed"):
            publisher.validate_run(bad, RUN_ID, SOURCE, VERSION)
        self.assertTrue(all(method == "GET" for method, _ in api.calls + bad.calls))

    def test_combined_inputs_are_private_and_bound_to_current_run(self):
        standalone = {"GITHUB_WORKFLOW_SHA": SOURCE, "GITHUB_WORKFLOW_REF":
                      f"{publisher.REPOSITORY}/{publisher.PUBLISH_WORKFLOW}@refs/heads/main", "GITHUB_RUN_ID": str(RUN_ID)}
        combined = {**standalone, "GITHUB_WORKFLOW_REF": f"{publisher.REPOSITORY}/{publisher.COMBINED_WORKFLOW}@refs/heads/main"}
        for env, wanted in ((standalone, publisher.PUBLISH_WORKFLOW), (combined, publisher.COMBINED_WORKFLOW)):
            self.assertEqual(publisher.trusted_caller(env, SOURCE), wanted)
        for update in ({"GITHUB_WORKFLOW_REF": "other/workflow@refs/heads/main"}, {"GITHUB_WORKFLOW_SHA": DIST}):
            with self.assertRaises(ValueError):
                publisher.trusted_caller({**combined, **update}, SOURCE)
        self.assertIsNone(publisher.same_run_artifact(standalone, publisher.PUBLISH_WORKFLOW, SOURCE, RUN_ID, DIST, "", ""))
        with self.assertRaisesRegex(ValueError, "private"):
            publisher.same_run_artifact(standalone, publisher.PUBLISH_WORKFLOW, SOURCE, RUN_ID, SOURCE, "9", "d" * 64)
        self.assertEqual(publisher.same_run_artifact(combined, publisher.COMBINED_WORKFLOW, SOURCE, RUN_ID, SOURCE, "9", "d" * 64),
                         (9, "sha256:" + "d" * 64))
        for run, source, artifact_id, digest in ((RUN_ID + 1, SOURCE, "9", "d" * 64), (RUN_ID, DIST, "9", "d" * 64),
                                                  (RUN_ID, SOURCE, "", "d" * 64), (RUN_ID, SOURCE, "9", "bad"),
                                                  (RUN_ID, SOURCE, "9;bad", "d" * 64)):
            with self.subTest(run=run, source=source, artifact_id=artifact_id, digest=digest), self.assertRaises(ValueError):
                publisher.same_run_artifact(combined, publisher.COMBINED_WORKFLOW, SOURCE, run, source, artifact_id, digest)

    def test_combined_run_checks_exact_assembly_artifact_and_does_not_weaken_recovery(self):
        def combined_api():
            api = FakeGitHub()
            api.responses["/actions/workflows/build-and-publish-release.yml"] = {"id": 18, "path": publisher.COMBINED_WORKFLOW}
            api.responses[f"/actions/runs/{RUN_ID}"].update(workflow_id=18, path=publisher.COMBINED_WORKFLOW,
                    status="in_progress", conclusion=None, actor={"login": publisher.OWNER}, triggering_actor={"login": publisher.OWNER})
            return api
        digest = "sha256:" + "d" * 64
        api = combined_api()
        self.assertEqual(publisher.validate_combined_run(api, RUN_ID, SOURCE, VERSION, 9, digest)["id"], 9)
        self.assertNotIn(("GET", f"/actions/runs/{RUN_ID}/artifacts?per_page=100"), api.calls)
        with self.assertRaises(ValueError):
            publisher.validate_run(api, RUN_ID, SOURCE, VERSION)
        other = FakeGitHub()
        other.responses["/actions/workflows/build-and-publish-release.yml"] = {"id": 18, "path": publisher.COMBINED_WORKFLOW}
        with self.assertRaises(ValueError):
            publisher.validate_combined_run(other, RUN_ID, SOURCE, VERSION, 9, digest)
        for key, wrong in (("status", "completed"), ("conclusion", "failure"), ("head_sha", DIST), ("workflow_id", 8),
                           ("event", "push"), ("actor", {"login": "someone-else"}), ("triggering_actor", {"login": "someone-else"})):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bad = combined_api()
                bad.responses[f"/actions/runs/{RUN_ID}"][key] = wrong
                publisher.validate_combined_run(bad, RUN_ID, SOURCE, VERSION, 9, digest)
        for key, wrong in (("id", 10), ("digest", "sha256:" + "0" * 64), ("name", "release-kit-0.1.0"), ("expired", True)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bad = combined_api()
                bad.responses["/actions/artifacts/9"][key] = wrong
                publisher.validate_combined_run(bad, RUN_ID, SOURCE, VERSION, 9, digest)
        bad = combined_api()
        bad.responses["/actions/artifacts/9"]["workflow_run"]["head_sha"] = DIST
        with self.assertRaisesRegex(ValueError, "approved run"):
            publisher.validate_combined_run(bad, RUN_ID, SOURCE, VERSION, 9, digest)

    def test_only_exact_lightweight_source_tag_may_be_reused(self):
        api = FakeGitHub()
        source_tag = "tags/source/" + VERSION
        self.assertFalse(publisher.unused(api, VERSION, SOURCE))
        api.refs[source_tag] = SOURCE
        self.assertTrue(publisher.unused(api, VERSION, SOURCE))
        api.refs[source_tag] = DIST
        with self.assertRaisesRegex(ValueError, "Wrong ref target"):
            publisher.unused(api, VERSION, SOURCE)
        api.responses[publisher.ref_path(source_tag)] = {"ref": "refs/" + source_tag, "object": {"type": "tag", "sha": SOURCE}}
        with self.assertRaisesRegex(ValueError, "Wrong ref target"):
            publisher.unused(api, VERSION, SOURCE)
        self.assertFalse(api.ref_writes)

    def test_existing_stable_tag_branch_or_draft_are_rejected_even_with_exact_source(self):
        for already_tagged in (False, True):
            for tag in ("tags/" + VERSION, "heads/release/" + VERSION):
                api = FakeGitHub()
                if already_tagged:
                    api.refs["tags/source/" + VERSION] = SOURCE
                api.refs[tag] = SOURCE
                with self.assertRaisesRegex(ValueError, "Ref already exists"):
                    publisher.unused(api, VERSION, SOURCE)
                self.assertFalse(api.ref_writes)
            api = FakeGitHub()
            if already_tagged:
                api.refs["tags/source/" + VERSION] = SOURCE
            api.release = {"tag_name": VERSION, "draft": True}
            with self.assertRaisesRegex(ValueError, "Release/draft already exists"):
                publisher.unused(api, VERSION, SOURCE)
            self.assertFalse(api.ref_writes)

    def test_exact_publication_order_and_upload_digest_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name in ("package", "assets"):
                (root / name).mkdir()
            (root / "package/Plugins/RiveCatalogPlugin").mkdir(parents=True)
            (root / "package/Package.swift").write_text("Verified fixture")
            (root / "package/Plugins/RiveCatalogPlugin/plugin.swift").write_text("Fixture")
            for name in publisher.asset_names(VERSION):
                (root / "assets" / name).write_text(name)
            api = FakeGitHub()
            with redirect_stdout(StringIO()):
                self.assertEqual(publisher.publish(api, root, VERSION, SOURCE, RUN_ID), (DIST, RELEASE_ID))
            self.assertEqual(api.refs, {"tags/source/" + VERSION: SOURCE, "tags/" + VERSION: DIST})
            self.assertFalse(api.release["draft"])
            self.assertEqual(api.ref_writes, [("tags/source/" + VERSION, SOURCE), ("heads/release/" + VERSION, DIST)])
            self.assertEqual(next(c for c in api.calls if c[0] != "GET"), ("POST", "/git/refs"))
            publish_call = ("PATCH", f"/releases/{RELEASE_ID}")
            self.assertEqual(api.calls.count(publish_call), 1)
            self.assertLess(api.calls.index(("GET", f"/releases/{RELEASE_ID}/assets?per_page=100")), api.calls.index(publish_call))
            bad = FakeGitHub(corrupt_upload=True)
            with redirect_stdout(StringIO()), self.assertRaisesRegex(ValueError, "Uploaded asset mismatch"):
                publisher.publish(bad, root, VERSION, SOURCE, RUN_ID)
            self.assertNotIn(publish_call, bad.calls)
            self.assertTrue(bad.release["draft"])
            self.assertEqual(bad.refs, {"tags/source/" + VERSION: SOURCE, "heads/release/" + VERSION: DIST})
            self.assertNotIn("DELETE", [method for method, _ in bad.calls])
            with self.assertRaisesRegex(ValueError, "Ref already exists"):
                publisher.unused(bad, VERSION, SOURCE)

            # A source-tag permission failure must leave no distribution
            # objects, branch, draft, uploads, or other mutation.
            denied = FakeGitHub(deny_source_tag=True)
            with redirect_stdout(StringIO()), self.assertRaisesRegex(ValueError, "HTTP 403.*No release branch or draft.*Workflows-capable"):
                publisher.publish(denied, root, VERSION, SOURCE, RUN_ID)
            self.assertEqual([c for c in denied.calls if c[0] != "GET"], [("POST", "/git/refs")])
            self.assertEqual(denied.ref_writes, [("tags/source/" + VERSION, SOURCE)])
            self.assertEqual(denied.refs, {})
            self.assertIsNone(denied.release)
            self.assertEqual(denied.assets, [])

            # A previous attempt with the exact source tag only needs no
            # new source-tag write; any other partial release is rejected.
            existing = FakeGitHub(deny_source_tag=True)
            existing.refs["tags/source/" + VERSION] = SOURCE
            with redirect_stdout(StringIO()):
                self.assertEqual(publisher.publish(existing, root, VERSION, SOURCE, RUN_ID), (DIST, RELEASE_ID))
            self.assertEqual(existing.ref_writes, [("heads/release/" + VERSION, DIST)])
            self.assertEqual(existing.refs, {"tags/source/" + VERSION: SOURCE, "tags/" + VERSION: DIST})
            for conflict in ("tags/source/" + VERSION, "tags/" + VERSION, "heads/release/" + VERSION):
                blocked = FakeGitHub()
                blocked.refs[conflict] = DIST
                with self.assertRaises(ValueError):
                    publisher.publish(blocked, root, VERSION, SOURCE, RUN_ID)
                self.assertTrue(all(method == "GET" for method, _ in blocked.calls))
            draft = FakeGitHub()
            draft.release = {"tag_name": VERSION, "draft": True}
            with self.assertRaisesRegex(ValueError, "Release/draft already exists"):
                publisher.publish(draft, root, VERSION, SOURCE, RUN_ID)
            self.assertTrue(all(method == "GET" for method, _ in draft.calls))

    def test_actual_publisher_verifies_complete_kit_before_writing_source_ref(self):
        api = FakeGitHub()
        api.responses["/releases/latest"] = {"immutable": True}
        env = {"GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REPOSITORY": publisher.REPOSITORY,
               "GITHUB_REF": "refs/heads/main", "GITHUB_REF_PROTECTED": "true", "GITHUB_ACTOR": publisher.OWNER,
               "GITHUB_TRIGGERING_ACTOR": publisher.OWNER, "GITHUB_SHA": SOURCE, "GITHUB_WORKFLOW_SHA": SOURCE,
               "GITHUB_WORKFLOW_REF": f"{publisher.REPOSITORY}/{publisher.PUBLISH_WORKFLOW}@refs/heads/main",
               "GITHUB_TOKEN": "test-token"}
        argv = ["publish_release.py", "publish", "--run-id", str(RUN_ID), "--version", VERSION, "--source", SOURCE]
        with patch.dict(os.environ, env), patch.object(sys, "argv", argv), patch.object(publisher, "git", return_value=SOURCE), \
             patch.object(publisher, "gh_preflight"), patch.object(publisher, "check_protection"), \
             patch.object(publisher, "GitHub", return_value=api), patch.object(api, "download", create=True), \
             patch.object(publisher, "materialize", return_value=nullcontext(REPO)), \
             patch.object(publisher, "verify", side_effect=ValueError("Invalid complete kit")) as verify:
            with self.assertRaisesRegex(ValueError, "Invalid complete kit"):
                publisher.main()
            verify.assert_called_once_with(REPO, REPO, SOURCE, VERSION)
        self.assertTrue(all(method == "GET" for method, _ in api.calls))
        self.assertEqual(api.ref_writes, [])

    def test_bounded_api_error_detail_never_echoes_arbitrary_body(self):
        class Response(BytesIO):
            code = 403
        api = publisher.GitHub("dummy-test-token")
        cases = [(b'{"message":"Resource not accessible by integration"}', "Resource not accessible by integration"),
                 (b'{"message":"Cannot create workflow without permission"}', "GitHub requires Workflows permission"),
                 (b'{"message":"dummy-test-token https://example.invalid/signed?secret=token\n::warning::untrusted"}', ""),
                 (b'{"message":123}', ""), (b'["unexpected"]', ""), (b'not JSON', ""),
                 (b'{"message":"Resource not accessible by integration","padding":"' + b'x' * 4096 + b'"}', "")]
        for body, detail in cases:
            with self.subTest(detail=detail), patch.object(api, "request", return_value=Response(body)):
                with self.assertRaises(ValueError) as error:
                    api.json("/git/refs", "POST", {"ref": "test"})
                self.assertEqual(str(error.exception), "GitHub API POST /git/refs: HTTP 403" + (f" ({detail})" if detail else ""))

    def test_artifact_download_never_forwards_authorization_to_storage(self):
        class Response(BytesIO):
            def __init__(self, code, data=b"", headers=None):
                super().__init__(data)
                self.code, self.headers = code, headers or {}
        api = publisher.GitHub("dummy-test-token")
        api.opener = Mock()
        payload = b"exact artifact bytes"
        storage = "https://example.invalid/storage?temporary=redacted"
        api.opener.open.side_effect = [Response(302, headers={"Location": storage}), Response(200, payload)]
        with tempfile.TemporaryDirectory() as temp:
            target = Path(temp) / "kit.zip"
            api.download({"id": 9, "digest": "sha256:" + hashlib.sha256(payload).hexdigest()}, target)
            self.assertEqual(target.read_bytes(), payload)
        requests = [call.args[0] for call in api.opener.open.call_args_list]
        self.assertEqual(requests[0].get_header("Authorization"), "Bearer dummy-test-token")
        self.assertEqual(requests[1].full_url, storage)
        self.assertIsNone(requests[1].get_header("Authorization"))
        with self.assertRaisesRegex(ValueError, "Invalid API host"):
            api.request(storage)
        self.assertIsNone(publisher.NoRedirect().redirect_request(None, None, 302, "", {}, storage))

    def test_zip_digest_traversal_symlink_duplicate_and_safe_copy(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = root / "kit.zip"
            with ZipFile(archive, "w") as z:
                z.writestr("package/RELEASE.json", "fixture")
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                with materialize(archive, "sha256:" + "0" * 64):
                    self.fail("wrong digest accepted")
            digest = hashlib.sha256(archive.read_bytes()).hexdigest()
            with materialize(archive, "sha256:" + digest) as extracted:
                self.assertEqual((extracted / "package/RELEASE.json").read_text(), "fixture")
            for name, mode, duplicate in (("../escaped", 0o100644, False), ("link", 0o120777, False), ("file", 0o100644, True)):
                with self.subTest(name=name, duplicate=duplicate):
                    with ZipFile(archive, "w") as z:
                        item = ZipInfo(name)
                        item.external_attr = mode << 16
                        z.writestr(item, "payload")
                        if duplicate:
                            z.writestr(name.upper(), "other")
                    with self.assertRaises(ValueError):
                        with materialize(archive, hashlib.sha256(archive.read_bytes()).hexdigest()):
                            self.fail("unsafe artifact accepted")
            self.assertFalse((root / "escaped").exists())


class ReleaseWorkflowContractTests(unittest.TestCase):
    @staticmethod
    def workflow(name):
        return (REPO / ".github/workflows" / name).read_text()

    @staticmethod
    def step(workflow, name):
        block = workflow.split(f"      - name: {name}\n", 1)[1].split("        run: |\n", 1)[1]
        commands = []
        for line in block.splitlines():
            if line and not line.startswith("          "):
                break
            commands.append(line[10:])
        return "\n".join(commands)

    def test_reusable_outputs_permissions_and_manual_inputs(self):
        build = self.workflow("release-artifacts.yml")
        publish = self.workflow("publish-release.yml")
        combined = self.workflow("build-and-publish-release.yml")
        for workflow in (build, publish, combined):
            # Display names are documentation, not workflow identity.
            triggers = workflow.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
            self.assertIn("  workflow_dispatch:", triggers)
            self.assertNotIn("  push:", triggers)
            self.assertNotIn("  pull_request:", triggers)
            self.assertNotIn("  workflow_run:", triggers)
        self.assertNotIn("contents: write", build)
        self.assertIn("  workflow_call:", build)
        self.assertIn("  workflow_call:", publish)
        manual = publish.split("  workflow_dispatch:", 1)[1].split("  workflow_call:", 1)[0]
        self.assertNotIn("artifact_id:", manual)
        self.assertNotIn("artifact_digest:", manual)
        self.assertNotIn("  workflow_call:", combined)
        self.assertIn("uses: ./.github/workflows/release-artifacts.yml\n    permissions:\n      contents: read", combined)
        self.assertIn("needs: build\n    if: needs.build.result == 'success'\n    uses: ./.github/workflows/publish-release.yml", combined)
        self.assertIn("      contents: write\n      actions: read\n      attestations: read", combined)
        self.assertIn("artifact_id: ${{ steps.kit.outputs.artifact-id }}", build)
        self.assertIn("artifact_digest: ${{ steps.kit.outputs.artifact-digest }}", build)
        self.assertIn("        id: kit\n        with:\n          name: release-kit-${{ inputs.version }}", build)
        for field in ("run_id", "source_sha", "artifact_id", "artifact_digest"):
            self.assertIn(f"{field}: ${{{{ needs.build.outputs.{field} }}}}", combined)
        self.assertNotIn("    steps:", combined.split("  maven:\n", 1)[0])

    def test_actual_build_validation_step_accepts_only_reviewed_owner_dispatch(self):
        script = self.step(self.workflow("release-artifacts.yml"), "Verify exact source and unused tag names")
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp); repo = root / "source"; repo.mkdir(); git(repo, "init", "-q")
            (repo / "source.txt").write_text("reviewed source")
            git(repo, "add", "."); git(repo, "commit", "-qm", "Reviewed source")
            source = git(repo, "rev-parse", "HEAD")
            output = root / "outputs"
            env = {**os.environ, "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REPOSITORY": publisher.REPOSITORY,
                   "GITHUB_REF": "refs/heads/main", "GITHUB_REF_PROTECTED": "true", "GITHUB_ACTOR": publisher.OWNER,
                   "GITHUB_TRIGGERING_ACTOR": publisher.OWNER, "GITHUB_SHA": source, "GITHUB_WORKFLOW_SHA": source,
                   "GITHUB_RUN_ID": str(RUN_ID), "GITHUB_OUTPUT": str(output), "VERSION": VERSION,
                   "GITHUB_WORKFLOW_REF": f"{publisher.REPOSITORY}/{publisher.SOURCE_WORKFLOW}@refs/heads/main"}
            def run(overrides):
                output.write_bytes(b"")
                return subprocess.run(["/bin/bash", "-c", script], cwd=repo, env={**env, **overrides}, text=True, capture_output=True, timeout=15)
            for caller in (publisher.SOURCE_WORKFLOW, publisher.COMBINED_WORKFLOW):
                result = run({"GITHUB_WORKFLOW_REF": f"{publisher.REPOSITORY}/{caller}@refs/heads/main"})
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(dict(line.split("=", 1) for line in output.read_text().splitlines()),
                                 {"sha": source, "tree": git(repo, "rev-parse", "HEAD^{tree}"), "run_id": str(RUN_ID)})
            for key, wrong in (("GITHUB_EVENT_NAME", "push"), ("GITHUB_REF_PROTECTED", "false"), ("GITHUB_ACTOR", "stranger"),
                               ("GITHUB_TRIGGERING_ACTOR", "stranger"), ("GITHUB_WORKFLOW_SHA", DIST),
                               ("GITHUB_WORKFLOW_REF", "other/workflow"), ("VERSION", "0.1.1;bad")):
                with self.subTest(key=key):
                    self.assertNotEqual(run({key: wrong}).returncode, 0)
                    self.assertEqual(output.read_bytes(), b"")
            source_tag = "source/" + VERSION
            git(repo, "tag", source_tag)
            self.assertEqual(run({}).returncode, 0)
            git(repo, "tag", "-d", source_tag)
            git(repo, "tag", "-a", "-m", "Annotated source", source_tag)
            self.assertNotEqual(run({}).returncode, 0)
            self.assertEqual(output.read_bytes(), b"")
            git(repo, "tag", "-d", source_tag)
            git(repo, "commit", "--allow-empty", "-qm", "Different source")
            git(repo, "tag", source_tag)
            git(repo, "checkout", "--detach", source)
            self.assertNotEqual(run({}).returncode, 0)
            self.assertEqual(output.read_bytes(), b"")
            git(repo, "tag", "-d", source_tag)
            git(repo, "tag", VERSION)
            self.assertNotEqual(run({}).returncode, 0)
            self.assertEqual(output.read_bytes(), b"")

    def test_actual_publish_step_handles_no_private_manual_inputs(self):
        script = self.step(self.workflow("publish-release.yml"), "Verify staged kit and publish exactly once")
        # Capture argv instead of invoking the publisher, whose API mutations
        # are intentionally never exercised by the offline CI suite.
        env = {**os.environ, "VERSION": VERSION, "RUN_ID": str(RUN_ID), "SOURCE_SHA": SOURCE}
        env.pop("ARTIFACT_ID", None); env.pop("ARTIFACT_DIGEST", None)
        result = subprocess.run(["/bin/bash", "-c", 'python3() { printf "%s\\0" "$@"; }\n' + script],
                                env=env, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(result.stdout.split(b"\0")[:-1], [b"tools/publish_release.py", b"publish", b"--version", VERSION.encode(),
          b"--run-id", str(RUN_ID).encode(), b"--source", SOURCE.encode(), b"--artifact-id", b"", b"--artifact-digest", b""])


class CompleteKitTests(unittest.TestCase):
    def test_real_packager_verifier_from_reviewed_ancestor_and_tampering(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp); repo = root / "source"; runtime = root / "runtime"
            for path in (repo, runtime):
                path.mkdir(); git(path, "init", "-q")
            (runtime / "fixture").write_text("Runtime fixture")
            git(runtime, "add", "."); git(runtime, "commit", "-qm", "Runtime")
            git(repo, "-c", "protocol.file.allow=always", "submodule", "add", str(runtime), "Sources/RiveRuntimeC/Runtime")
            for rel in (PLUGIN, *LIBRARY_SOURCES, "LICENSE", "LICENSE.Rive", "LICENSE.StaticSDK", "tools/swiftpm_distribution.py", "tools/central_bundle.py", "tools/verify_release_kit.py",
                        "tools/check_docs.py", "tools/ci_change_scope.py", "README.md", "docs/development.md"):
                (repo / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(REPO / rel, repo / rel)
            (repo / ".gitignore").write_text("__pycache__/\n")
            git(repo, "add", "."); git(repo, "commit", "-qm", "Reviewed source")
            source = git(repo, "rev-parse", "HEAD")
            def run(tool, *args, success=True):
                result = subprocess.run([sys.executable, str(repo / "tools" / tool), *map(str, args)], text=True, capture_output=True, timeout=30)
                if success:
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                return result
            hosts = root / "hosts"; kit = root / "kit"
            for host in publisher.HOSTS:
                executable = root / host; executable.write_bytes(binary(host))
                run("swiftpm_distribution.py", "host", "--host", host, "--binary", executable, "--output", hosts)
            run("swiftpm_distribution.py", "build", "--archives", hosts, "--output", kit, "--version", VERSION)
            record = json.loads((kit / "package/RELEASE.json").read_bytes())
            maven = kit / "maven"
            def module(group, artifact, packaging, dependency=""):
                directory = maven / group.replace(".", "/") / artifact / VERSION
                directory.mkdir(parents=True)
                stem = directory / f"{artifact}-{VERSION}"
                stem.with_suffix(stem.suffix + ".pom").write_text(f'''<project xmlns="http://maven.apache.org/POM/4.0.0"><groupId>{group}</groupId><artifactId>{artifact}</artifactId><version>{VERSION}</version><packaging>{packaging}</packaging><name>RiveAssetGenerator</name><description>Fixture</description><url>https://github.com/Alexey-Matjuk/RiveAssetGenerator</url><developers><developer><name>Alexey Matjuk</name></developer></developers><scm><url>https://github.com/Alexey-Matjuk/RiveAssetGenerator</url><tag>source/{VERSION}</tag><connection>scm:git:url</connection><developerConnection>scm:git:url</developerConnection></scm><licenses><license><name>MIT</name></license></licenses><properties><rive.sourceCommit>{source}</rive.sourceCommit><rive.sourceTree>{record['sourceTree']}</rive.sourceTree></properties>{dependency}</project>''')
                return stem
            plugin = module(central.GROUP, central.PLUGIN, "jar")
            for suffix in (".jar", "-sources.jar", "-javadoc.jar"):
                with ZipFile(str(plugin) + suffix, "w") as z:
                    for notice in ("LICENSE", "LICENSE.Rive"):
                        z.writestr("META-INF/" + notice, (repo / notice).read_bytes())
            Path(str(plugin) + ".module").write_text("{}")
            module(central.MARKER_GROUP, central.MARKER, "pom", f"<dependencies><dependency><groupId>{central.GROUP}</groupId><artifactId>{central.PLUGIN}</artifactId><version>{VERSION}</version></dependency></dependencies>")
            cli = module(central.GROUP, central.CLI, "pom")
            for host in publisher.HOSTS:
                shutil.copyfile(hosts / f"rive-catalog-{host}.zip", str(cli) + f"-{host}.zip")
            run("central_bundle.py", "--repository", maven, "--release", kit / "package/RELEASE.json", "--write-manifest", kit / "MAVEN-SHA256SUMS")
            # Publication workflow can advance main after preparation, without
            # running any historical source or requiring another native build.
            (repo / "publish-workflow.txt").write_text("new trusted publishing workflow")
            original_readme = (repo / "README.md").read_text()
            (repo / "README.md").write_text(original_readme.replace("## Quick Start", "## Getting Started"))
            git(repo, "add", "."); git(repo, "commit", "-qm", "Publisher on main")
            archive = root / "kit.zip"
            with ZipFile(archive, "w") as zipped:
                for path in kit.rglob("*"):
                    if path.is_file():
                        zipped.write(path, path.relative_to(kit).as_posix())
            args = ("--kit", archive, "--outer-sha256", hashlib.sha256(archive.read_bytes()).hexdigest(),
                    "--checkout", repo, "--source", source, "--version", VERSION)
            self.assertIn(f"6 release assets, {7 + len(LIBRARY_SOURCES)} thin package files, 9 Maven artifacts", run("verify_release_kit.py", *args).stdout)
            library = kit / "package" / LIBRARY_SOURCES[0]
            original_library = library.read_bytes()
            library.write_bytes(original_library + b"\n// tampered source")
            self.assertIn("App library source mismatch", run("verify_release_kit.py", "--kit", kit, "--checkout", repo,
                          "--source", source, "--version", VERSION, success=False).stderr)
            library.write_bytes(original_library)
            (kit / "package/Package.swift").write_text("tampered manifest")
            self.assertIn("manifest differs", run("verify_release_kit.py", "--kit", kit, "--checkout", repo,
                          "--source", source, "--version", VERSION, success=False).stderr)
            # Different verifier/code at a later main commit cannot verify an
            # older artifact under silently changed release semantics.
            with (repo / "tools/central_bundle.py").open("a") as stream:
                stream.write("\n# Different verifier\n")
            self.assertIn("verification code differs", run("verify_release_kit.py", *args, success=False).stderr)


if __name__ == "__main__":
    unittest.main()

