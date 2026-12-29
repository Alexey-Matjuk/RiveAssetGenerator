"""Offline Maven signing-key expiration and reminder tests."""
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import check_maven_signing_key as reminder
import configure_maven_signing as configure

FINGERPRINT = "A" * 40
EXPIRY = 1900000000
RECORD = {"fingerprint": FINGERPRINT, "expires_at": EXPIRY}
RAW = json.dumps(RECORD)


class TestSigningKeyReminder(unittest.TestCase):
    def test_public_key_metadata_from_actual_expiration(self):
        listing = f"pub:u:3072:1:0123456789ABCDEF:1836928000:{EXPIRY}::u:::scSC:\nfpr:::::::::{FINGERPRINT}:\nuid:u::::::::Fixture:"
        self.assertEqual(reminder.public_metadata(listing), RECORD)
        with self.assertRaises(ValueError):
            reminder.public_metadata(listing.replace(str(EXPIRY), ""))
        with self.assertRaises(ValueError):
            reminder.public_metadata(listing + "\nfpr:::::::::" + "B" * 40 + ":")

    def test_before_threshold_does_not_access_issues(self):
        existing, create = Mock(), Mock()
        self.assertIn("no reminder", reminder.check(RAW, EXPIRY - reminder.WINDOW - 1, existing=existing, create=create))
        existing.assert_not_called()
        create.assert_not_called()

    def test_at_threshold_or_after_expiry_creates_one_issue(self):
        for now in (EXPIRY - reminder.WINDOW, EXPIRY + 1):
            create = Mock(return_value="https://example.invalid/issue")
            self.assertIn("Created reminder", reminder.check(RAW, now, existing=lambda: [], create=create))
            create.assert_called_once()
            title, body = create.call_args.args
            self.assertIn("Maven signing key", title)
            self.assertIn(f"<!-- maven-signing-key:{FINGERPRINT}:{EXPIRY} -->", body)
            self.assertIn("rotate", body)

    def test_existing_closed_issue_deduplicates_but_new_key_does_not(self):
        existing = lambda: [{"state": "closed", "user": {"login": "github-actions[bot]"}, "body": f"<!-- maven-signing-key:{FINGERPRINT}:{EXPIRY} -->"}]
        create = Mock()
        self.assertIn("already exists", reminder.check(RAW, EXPIRY, existing=existing, create=create))
        create.assert_not_called()
        rotated = json.dumps({**RECORD, "fingerprint": "B" * 40})
        reminder.check(rotated, EXPIRY, existing=existing, create=create)
        create.assert_called_once()

    def test_untrusted_issue_cannot_suppress_reminder(self):
        marker = f"<!-- maven-signing-key:{FINGERPRINT}:{EXPIRY} -->"
        create = Mock()
        reminder.check(RAW, EXPIRY, existing=lambda: [{"user": {"login": "someone-else"}, "body": marker}], create=create)
        create.assert_called_once()
        create.reset_mock()
        reminder.check(RAW, EXPIRY, existing=lambda: [{"user": {"login": reminder.OWNER}, "body": marker}], create=create)
        create.assert_not_called()

    def test_invalid_metadata_fails_without_creating_issue(self):
        for record in ("", "not JSON", "[]", json.dumps({**RECORD, "fingerprint": "bad"}),
                       json.dumps({**RECORD, "expires_at": True}), json.dumps({**RECORD, "expires_at": 0})):
            create = Mock()
            with self.assertRaises(ValueError):
                reminder.check(record, EXPIRY, existing=lambda: [], create=create)
            create.assert_not_called()

    @patch.object(reminder, "gh")
    def test_issue_pagination_and_owner_assignment(self, gh):
        gh.return_value = json.dumps([[{"body": "one"}, {"body": "PR", "pull_request": {}}], [{"body": "two"}]])
        self.assertEqual(reminder.list_issues(), [{"body": "one"}, {"body": "two"}])
        self.assertIn("--paginate", gh.call_args.args)
        self.assertIn("state=all", gh.call_args.args[-1])
        gh.return_value = "https://example.invalid/issue\n"
        self.assertEqual(reminder.create_issue("title", "body"), "https://example.invalid/issue")
        self.assertEqual(gh.call_args.args[-2:], ("--assignee", reminder.OWNER))

    def test_reminder_workflow_uses_only_public_metadata(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/check-maven-signing-key.yml").read_text()
        self.assertIn("schedule:", workflow)
        self.assertIn("issues: write", workflow)
        self.assertIn("environment: maven-central", workflow)
        self.assertIn("vars.MAVEN_SIGNING_KEY_METADATA", workflow)
        self.assertNotIn("secrets.", workflow)
        self.assertNotIn("pull_request:", workflow)
        self.assertNotIn("contents: write", workflow)
        setup = (root / "tools/configure_maven_signing.py").read_text()
        self.assertLess(setup.index('["gh", "variable", "set", METADATA'), setup.index('["gh", "secret", "delete", SETUP'))
        self.assertEqual(configure.METADATA, reminder.METADATA)


if __name__ == "__main__":
    unittest.main()
