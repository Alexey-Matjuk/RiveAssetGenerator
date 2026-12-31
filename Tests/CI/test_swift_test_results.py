"""Fail-closed validation for Swift Testing smoke and UI result reports."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("results", ROOT / "tools/check_swift_test_results.py")
results = importlib.util.module_from_spec(spec)
spec.loader.exec_module(results)


class SwiftTestResultsTests(unittest.TestCase):
    def test_requires_exact_named_cases(self):
        results.check_cases([("Suite/alpha()", True), ("beta", True)], ["alpha", "beta"])
        for bad in ([], [("alpha", True)], [("alpha", True), ("beta", False)],
                    [("alpha", True), ("beta", True), ("beta", True)],
                    [("alpha", True), ("unexpected", True)]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                results.check_cases(bad, ["alpha", "beta"])

    def test_swiftpm_xml_reports_each_case(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "tests.xml"
            report = path.with_name("tests-swift-testing.xml")
            report.write_text('<testsuites><testsuite><testcase name="alpha"/><testcase name="beta"><skipped/></testcase></testsuite></testsuites>')
            self.assertEqual(list(results.swiftpm_cases(path)), [("alpha", True), ("beta", False)])
            report.unlink()
            path.write_text('<testsuite><testcase name="alpha"><failure/></testcase><testcase name="beta"/></testsuite>')
            self.assertEqual(list(results.swiftpm_cases(path)), [("alpha", False), ("beta", True)])
            path.unlink()
            with self.assertRaises(FileNotFoundError):
                list(results.swiftpm_cases(path))

    def test_ui_result_tree_rejects_nonpassing_and_missing(self):
        def report(status):
            return {"testNodes": [{"nodeType": "Test Plan", "children": [
                {"nodeType": "Test Suite", "children": [
                    {"nodeType": "Test Case", "nodeIdentifier": "BindingExampleUITests/testExample()", "result": status}
                ]}
            ]}]}
        results.check_cases(results.xcresult_cases(report("Passed")), ["testExample"])
        for status in ("Failed", "Skipped", "Expected Failure", None):
            with self.subTest(status=status), self.assertRaises(ValueError):
                results.check_cases(results.xcresult_cases(report(status)), ["testExample"])
        with self.assertRaises(ValueError):
            results.check_cases(results.xcresult_cases({"testNodes": []}), ["testExample"])


if __name__ == "__main__":
    unittest.main()
