from copy import deepcopy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import discard_failed_0_1_1 as cleanup


class FakeAPI:
    def __init__(self):
        self.refs = {
            cleanup.BRANCH: {
                "ref": "refs/" + cleanup.BRANCH,
                "object": {"sha": cleanup.DISTRIBUTION, "type": "commit"},
            },
        }
        self.draft = {
            "id": cleanup.RELEASE_ID, "tag_name": cleanup.VERSION,
            "draft": True, "prerelease": False, "immutable": False,
            "author": {"login": "github-actions[bot]"},
            "target_commitish": cleanup.DISTRIBUTION,
            "assets": [
                dict(zip(("id", "name", "size", "digest", "state"), asset))
                for asset in cleanup.ASSETS
            ],
        }
        self.other_releases = [{"id": 123, "tag_name": "0.1.0", "draft": False}]
        self.writes = []

    def json(self, path, method="GET", *, missing=False):
        if method == "DELETE":
            self.writes.append(path)
            if path == cleanup.RELEASE_PATH:
                self.draft = None
            elif path == "/git/refs/" + cleanup.BRANCH:
                del self.refs[cleanup.BRANCH]
            else:
                raise AssertionError(path)
            return None
        if path == cleanup.RELEASE_PATH:
            return deepcopy(self.draft)
        if path.startswith("/releases?"):
            return deepcopy(self.other_releases + ([self.draft] if self.draft else []))
        if path.startswith("/git/ref/"):
            return deepcopy(self.refs.get(path.removeprefix("/git/ref/")))
        raise AssertionError(path)


class CleanupTests(unittest.TestCase):
    def setUp(self):
        self.api = FakeAPI()
        self.source = "1" * 40
        self.protection = patch.object(cleanup, "check_protection")
        self.protection.start()
        self.addCleanup(self.protection.stop)

    def discard(self, version=cleanup.VERSION):
        return cleanup.discard(self.api, version, self.source)

    def reject(self, version=cleanup.VERSION):
        with self.assertRaises(ValueError):
            self.discard(version)
        self.assertEqual(self.api.writes, [])

    def test_exact_cleanup(self):
        self.discard()
        self.assertEqual(self.api.writes, [cleanup.RELEASE_PATH, "/git/refs/" + cleanup.BRANCH])
        self.assertEqual(self.api.other_releases, [{"id": 123, "tag_name": "0.1.0", "draft": False}])
        self.assertIsNone(self.api.draft)
        self.assertEqual(self.api.refs, {})

    def test_already_removed(self):
        self.api.draft = None
        self.api.refs = {}
        self.discard()
        self.assertEqual(self.api.writes, [])

    def test_partial_cleanup(self):
        self.api.draft = None
        self.discard()
        self.assertEqual(self.api.writes, ["/git/refs/" + cleanup.BRANCH])

    def test_branch_already_removed(self):
        self.api.refs = {}
        self.discard()
        self.assertEqual(self.api.writes, [cleanup.RELEASE_PATH])

    def test_wrong_version(self):
        self.reject("0.1.0")

    def test_published_or_immutable(self):
        for key, value in (("draft", False), ("immutable", True), ("prerelease", True)):
            with self.subTest(key=key):
                original = deepcopy(self.api.draft)
                self.api.draft[key] = value
                self.reject()
                self.api.draft = original

    def test_wrong_target(self):
        self.api.draft["target_commitish"] = self.source
        self.reject()

    def test_changed_asset(self):
        self.api.draft["assets"][0]["digest"] = "sha256:" + "0" * 64
        self.reject()

    def test_wrong_branch(self):
        self.api.refs[cleanup.BRANCH]["object"]["sha"] = self.source
        self.reject()

    def test_other_release_same_version(self):
        self.api.other_releases.append({"id": 456, "tag_name": "0.1.1", "draft": True})
        self.reject()

    def test_existing_tag(self):
        for ref in ("tags/0.1.1", "tags/source/0.1.1"):
            with self.subTest(ref=ref):
                self.api.refs[ref] = {"ref": "refs/" + ref, "object": {"sha": self.source, "type": "commit"}}
                self.reject()
                del self.api.refs[ref]


if __name__ == "__main__":
    unittest.main()
