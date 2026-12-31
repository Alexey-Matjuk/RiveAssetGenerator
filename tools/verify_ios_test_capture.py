#!/usr/bin/env python3
"""Verify the actual UI test target disables automatic system capture.

Xcode's automatic screen-capture waiters can overlap Swift Testing UI cases
and interrupt automation. Keep explicit screenshots/attachments on failure
and require the screenshot fallback format rather than the default video.
"""
import plistlib
import sys
from pathlib import Path


def verify_capture_configuration(configuration):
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
    required = {
        "SystemAttachmentLifetime": "keepNever",
        "UserAttachmentLifetime": "deleteOnSuccess",
        "PreferredScreenCaptureFormat": "screenshots",
    }
    for key, expected in required.items():
        actual = targets[0].get(key)
        if actual != expected:
            raise ValueError(f"Expected {key}={expected}; got {actual!r}")
    return required


def main():
    try:
        config = plistlib.loads(Path(sys.argv[1]).read_bytes())
        capture = verify_capture_configuration(config)
    except (OSError, IndexError, ValueError, TypeError, plistlib.InvalidFileException) as error:
        print(f"iOS UI test configuration invalid: {error}", file=sys.stderr)
        return 1
    print("UI diagnostic capture configuration: " + ", ".join(f"{key}={value}" for key, value in capture.items()))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
