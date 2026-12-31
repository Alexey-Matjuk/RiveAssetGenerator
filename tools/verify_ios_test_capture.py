#!/usr/bin/env python3
"""Verify Xcode emitted screenshot-only capture for the actual UI test target.

Xcode 27.3's video-stop waiter leaked into the next Swift Testing UI case and
interrupted its automation after 30 seconds. Screenshots retain diagnostics
without this video teardown; never silently fall back to the default format.
"""
import plistlib
import sys
from pathlib import Path


def verify_screenshot_capture(configuration):
    def ui_targets(node):
        if isinstance(node, dict):
            if node.get("IsUITestBundle") is True:
                yield node
            else:
                for value in node.values():
                    yield from ui_targets(value)
        elif isinstance(node, list):
            for value in node:
                yield from ui_targets(value)

    targets = list(ui_targets(configuration))
    if len(targets) != 1:
        raise ValueError(f"Expected one UI test target in the prebuilt xctestrun; got {len(targets)}")
    capture = targets[0].get("PreferredScreenCaptureFormat")
    if capture != "screenshots":
        raise ValueError(f"Expected screenshot capture for UI tests; got {capture!r}")
    return capture


def main():
    try:
        config = plistlib.loads(Path(sys.argv[1]).read_bytes())
        capture = verify_screenshot_capture(config)
    except (OSError, IndexError, ValueError, TypeError, plistlib.InvalidFileException) as error:
        print(f"iOS UI test configuration invalid: {error}", file=sys.stderr)
        return 1
    print(f"UI diagnostic capture: {capture} (no video teardown)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
