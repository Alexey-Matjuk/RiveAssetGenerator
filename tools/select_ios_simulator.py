#!/usr/bin/env python3
"""Select and boot an ordinary preinstalled iPhone for Xcode 27.3 UI tests."""
import json
import re
import subprocess
import sys


def select_simulator(runtimes, devices):
    candidates = []
    for runtime in runtimes:
        identifier = runtime["identifier"]
        # Specialized device-specific runtime IDs are not interchangeable with
        # the standard simulator (e.g. iOS-27-2-iPhone19-4 had an invalid build
        # number in Xcode). Prefer standard 27.3; standard 27.2 is preinstalled
        # on the current hosted image and is the explicitly supported fallback.
        version = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-27-(3|2)(?:-(\d+))?", identifier)
        if not version or not runtime.get("isAvailable"):
            continue
        for device in devices.get(identifier, []):
            model = re.fullmatch(r"iPhone (\d+)(?: (Pro|Pro Max|Plus))?", device["name"])
            if not model or not device.get("isAvailable"):
                continue
            # Prefer an ordinary Pro model, then the ordinary base model. A
            # stable name/UDID order prevents simctl listing order deciding.
            rank = {"Pro": 3, None: 2, "Pro Max": 1, "Plus": 0}[model.group(2)]
            priority = (int(version.group(1)), int(version.group(2) or 0),
                        int(model.group(1)), rank, device["name"], device["udid"])
            candidates.append((priority, runtime, device))
    if not candidates:
        raise ValueError("No available ordinary iPhone on standard iOS 27.3 or 27.2 simulator runtime")
    _, runtime, device = max(candidates, key=lambda candidate: candidate[0])
    return runtime, device


def main():
    try:
        runtimes = json.loads(subprocess.check_output(
            ["xcrun", "simctl", "list", "runtimes", "available", "-j"], timeout=30))["runtimes"]
        devices = json.loads(subprocess.check_output(
            ["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=30))["devices"]
        runtime, device = select_simulator(runtimes, devices)
        print(f"Selected {device['name']} ({device['udid']}) on {runtime['identifier']} "
              f"build {runtime.get('buildversion', 'unknown')}; waiting for simulator boot readiness", file=sys.stderr)
        subprocess.run(["xcrun", "simctl", "bootstatus", device["udid"], "-b"],
                       check=True, timeout=240, stdout=sys.stderr)
        print(device["udid"])
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        print(f"iOS simulator setup failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
