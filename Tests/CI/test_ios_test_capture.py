"""Ensure the actual Xcode test target can't silently use video capture."""
import importlib.util
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("capture", ROOT / "tools/verify_ios_test_capture.py")
capture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(capture)


class ScreenCaptureTests(unittest.TestCase):
    def test_shared_scheme_uses_screenshots(self):
        path = ROOT / "Examples/iOS/RiveBindingExample.xcodeproj/xcshareddata/xcschemes/RiveBindingExample.xcscheme"
        action = ET.parse(path).getroot().find("TestAction")
        self.assertEqual(action.attrib["preferredScreenCaptureFormat"], "screenshots")
        self.assertEqual(action.attrib["systemAttachmentLifetime"], "deleteOnSuccess")

    def test_accepts_actual_xctestrun_target_in_v1_or_v2(self):
        target = {"IsUITestBundle": True, "PreferredScreenCaptureFormat": "screenshots"}
        self.assertEqual(capture.verify_screenshot_capture({"UITests": target}), "screenshots")
        self.assertEqual(capture.verify_screenshot_capture({"TestConfigurations": [
            {"TestTargets": [{"IsUITestBundle": False}, target]}]}), "screenshots")

    def test_rejects_video_implicit_default_or_wrong_target_count(self):
        screenshots = {"IsUITestBundle": True, "PreferredScreenCaptureFormat": "screenshots"}
        for config in ({}, {"UITests": {"IsUITestBundle": True}},
                       {"UITests": {"IsUITestBundle": True, "PreferredScreenCaptureFormat": "screenRecording"}},
                       {"First": screenshots, "Second": screenshots}):
            with self.subTest(config=config), self.assertRaises(ValueError):
                capture.verify_screenshot_capture(config)


if __name__ == "__main__":
    unittest.main()
