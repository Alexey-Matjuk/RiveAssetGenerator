#!/usr/bin/env python3
"""Require every named Swift Testing smoke/UI case to actually pass."""
import argparse
import json
from pathlib import Path
import xml.etree.ElementTree as ET


def case_name(identifier):
    return identifier.rsplit("/", 1)[-1].removesuffix("()")


def check_cases(cases, expected):
    actual = {}
    for identifier, passed in cases:
        name = case_name(identifier)
        if name in actual:
            raise ValueError(f"Repeated test case: {name}")
        actual[name] = passed
    if set(actual) != set(expected):
        raise ValueError(f"Missing tests: {sorted(set(expected) - set(actual))}; "
                         f"unexpected tests: {sorted(set(actual) - set(expected))}")
    failed = sorted(name for name, passed in actual.items() if not passed)
    if failed:
        raise ValueError(f"Non-passing tests: {failed}")


def swiftpm_cases(path):
    # SwiftPM versions can suffix the Swift Testing report when reserving the
    # unsuffixed path for XCTest. We explicitly disable the XCTest runner.
    suffixed = path.with_name(f"{path.stem}-swift-testing{path.suffix}")
    report = suffixed if suffixed.is_file() else path
    for case in ET.parse(report).iter("testcase"):
        nonpassing = any(case.find(kind) is not None for kind in ("failure", "error", "skipped"))
        yield case.attrib["name"], not nonpassing and case.attrib.get("status") not in ("notrun", "skipped")


def xcresult_cases(data):
    # xcrun xcresulttool get test-results tests yields the test tree. No
    # summary/status alone counts: require the actual leaf test cases.
    def walk(node):
        if node.get("nodeType") == "Test Case":
            yield node["nodeIdentifier"], node.get("result") == "Passed"
        for child in node.get("children", []):
            yield from walk(child)
    for node in data["testNodes"]:
        yield from walk(node)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xcresult", action="store_true", help="read xcresulttool test-results JSON rather than SwiftPM JUnit XML")
    parser.add_argument("result", type=Path)
    parser.add_argument("expected", nargs="+")
    args = parser.parse_args()
    try:
        cases = xcresult_cases(json.loads(args.result.read_text())) if args.xcresult else swiftpm_cases(args.result)
        check_cases(cases, args.expected)
    except (OSError, KeyError, TypeError, ValueError, ET.ParseError) as error:
        parser.exit(1, f"Swift Testing validation failed: {error}\n")
    print(f"Verified all {len(args.expected)} required Swift Testing cases passed.")


if __name__ == "__main__":
    main()
