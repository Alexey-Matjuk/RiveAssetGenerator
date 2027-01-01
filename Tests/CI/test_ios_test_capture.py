"""Require automatic system capture off and explicitly retained failure attachments."""
import importlib.util
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("capture", ROOT / "tools/verify_ios_test_capture.py")
capture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(capture)


class ScreenCaptureTests(unittest.TestCase):
    def test_shared_scheme_disables_system_capture_but_keeps_failure_attachments(self):
        path = ROOT / "Examples/iOS/RiveBindingExample.xcodeproj/xcshareddata/xcschemes/RiveBindingExample.xcscheme"
        action = ET.parse(path).getroot().find("TestAction")
        self.assertEqual(action.attrib["preferredScreenCaptureFormat"], "screenshots")
        self.assertEqual(action.attrib["systemAttachmentLifetime"], "keepNever")
        self.assertEqual(action.attrib["userAttachmentLifetime"], "deleteOnSuccess")

    def test_accepts_actual_xctestrun_target_in_v1_or_v2(self):
        settings = {
            "SystemAttachmentLifetime": "keepNever",
            "UserAttachmentLifetime": "deleteOnSuccess",
            "PreferredScreenCaptureFormat": "screenshots",
        }
        target = {"IsUITestBundle": True, **settings}
        self.assertEqual(capture.verify_capture_configuration({"UITests": target}), settings)
        self.assertEqual(capture.verify_capture_configuration({"TestConfigurations": [
            {"TestTargets": [{"IsUITestBundle": False}, target]}]}), settings)

    def test_rejects_automatic_capture_or_lost_user_failure_attachments(self):
        target = {"IsUITestBundle": True, "SystemAttachmentLifetime": "keepNever",
                  "UserAttachmentLifetime": "deleteOnSuccess",
                  "PreferredScreenCaptureFormat": "screenshots"}
        for key, wrong_values in {
            "SystemAttachmentLifetime": ("deleteOnSuccess", "keepAlways", None),
            "UserAttachmentLifetime": ("keepNever", "keepAlways", None),
            "PreferredScreenCaptureFormat": ("screenRecording", None),
        }.items():
            for value in wrong_values:
                invalid = dict(target)
                if value is None:
                    del invalid[key]
                else:
                    invalid[key] = value
                with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, key):
                    capture.verify_capture_configuration({"UITests": invalid})

    def test_rejects_wrong_target_count(self):
        target = {"IsUITestBundle": True, "SystemAttachmentLifetime": "keepNever",
                  "UserAttachmentLifetime": "deleteOnSuccess",
                  "PreferredScreenCaptureFormat": "screenshots"}
        for config in ({}, {"First": target, "Second": target}):
            with self.subTest(config=config), self.assertRaises(ValueError):
                capture.verify_capture_configuration(config)


if __name__ == "__main__":
    unittest.main()
