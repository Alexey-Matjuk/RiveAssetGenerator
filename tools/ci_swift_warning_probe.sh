#!/usr/bin/env bash
# Exercise the actual toolchain, not just the workflow's declared flag.
# Expected diagnostics remain captured so they cannot masquerade as CI failures.
set -euo pipefail
[[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]] || { echo "Swift warning policy not enabled in CI" >&2; exit 1; }
repo="$(cd "$(dirname "$0")/.." && pwd)"
source "$repo/tools/ci_swift_timing.sh"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p Sources/WarningProbe Tests/WarningProbeTests
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "WarningProbe", targets: [
    .target(name: "WarningProbe"), .testTarget(name: "WarningProbeTests", dependencies: ["WarningProbe"])
])
SWIFT
cat > Tests/WarningProbeTests/WarningProbeTests.swift <<'SWIFT'
import Testing
import WarningProbe
@Test func warningPolicyProbe() { #expect(value == 42) }
SWIFT
source=Sources/WarningProbe/WarningProbe.swift
printf '%s\n' '#warning("RIVE_CI_SWIFT_WARNING_PROBE")' 'public let value = 42' > "$source"
contains_diagnostic() {
    # SwiftBuild colors severity and text independently, including when its
    # output is redirected in hosted CI. Xcode's SwiftBuild also puts the
    # severity before the source location; the native frontend puts it after.
    # Match the full diagnostic line for this fixture, not its command/source.
    local location='(/[^[:cntrl:]]*/)?Sources/WarningProbe/WarningProbe\.swift:1:[0-9]+'
    local marker='RIVE_CI_SWIFT_WARNING_PROBE'
    local diagnostic="^[[:space:]]*(${location}: $1: ${marker}|$1: ${location} ${marker})[[:space:]]*$"
    sed -E $'s/\033\\[[0-9;]*m//g' "$2" | grep -E "$diagnostic" >/dev/null
}
check_warning_policy() {
    local label="$1"; shift
    local normal="$fixture/$label-normal.log"
    if ! "$@" >"$normal" 2>&1; then cat "$normal"; exit 1; fi
    if ! contains_diagnostic warning "$normal"; then cat "$normal"; exit 1; fi
}
check_warning_policy swiftc swiftc -typecheck "$source"
if swiftc -warnings-as-errors -Xfrontend -warn-long-function-bodies=150 -Xfrontend -warn-long-expression-type-checking=150 -typecheck "$source" >swiftc-strict.log 2>&1; then
    echo "Swift compiler accepted a project-owned warning under strict policy" >&2; exit 1
fi
contains_diagnostic error swiftc-strict.log || { cat swiftc-strict.log; exit 1; }
check_warning_policy swiftpm swift build --scratch-path "$fixture/normal-build"
if swift build --scratch-path "$fixture/strict-build" -Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150 >swiftpm-strict.log 2>&1; then
    echo "SwiftPM accepted a project-owned warning under strict policy" >&2; exit 1
fi
contains_diagnostic error swiftpm-strict.log || { cat swiftpm-strict.log; exit 1; }
# Clean project-owned code must still build with the same strict flag.
printf '%s\n' 'public let value = 42' > "$source"
swiftc -warnings-as-errors -Xfrontend -warn-long-function-bodies=150 -Xfrontend -warn-long-expression-type-checking=150 -typecheck "$source"
# Confirm the target policy is present only when CI enables it, including the
# actual source package and the same helper used by disposable consumers.
rive_ci_add_package_timing Package.swift
RIVE_CI_SWIFT_WARNINGS_AS_ERRORS=0 swift package --package-path "$repo" dump-package > root-normal.json
RIVE_CI_SWIFT_WARNINGS_AS_ERRORS=1 swift package --package-path "$repo" dump-package > root-strict.json
swift package dump-package > fixture-strict.json
python3 - <<'PYTHON'
import json

for name, strict in (("root-normal", False), ("root-strict", True), ("fixture-strict", True)):
    with open(name + ".json") as stream:
        targets = json.load(stream)["targets"]
    for target in targets:
        flags = [flag for setting in target.get("settings", []) if setting.get("tool") == "swift"
                 for flag in setting.get("kind", {}).get("unsafeFlags", {}).get("_0", [])
                 if flag.startswith(("-warn-long-function-bodies", "-warn-long-expression-type-checking"))]
        expected = []
        if strict and target["name"] != "RiveRuntimeC" and target["type"] in ("regular", "executable", "test"):
            limit = 300 if target["type"] == "test" else 150
            expected = [f"-warn-long-function-bodies={limit}", f"-warn-long-expression-type-checking={limit}"]
        assert flags == expected, (name, target["name"], expected, flags)
    assert any(target["type"] == "test" for target in targets), name
PYTHON

# Exercise the real compiler command line for both the regular and test module
# without global timing flags, so a future flag-order regression fails CI.
if ! swift test --disable-xctest --scratch-path "$fixture/target-timing-build" -v -Xswiftc -warnings-as-errors > timing.log 2>&1; then
    cat timing.log; exit 1
fi
python3 - <<'PYTHON'
import re

with open("timing.log", errors="replace") as stream:
    lines = stream.read().replace("\\=", "=").splitlines()
for module, limit in (("WarningProbe", "150"), ("WarningProbeTests", "300")):
    commands = [line for line in lines if re.search(rf"-module-name {module}(?:\s|$)", line)
                and "-warn-long-function-bodies" in line and "-warn-long-expression-type-checking" in line
                and ("swiftc" in line or "swift-frontend" in line)]
    assert commands, f"Missing compiler command for {module}"
    for command in commands:
        for flag in ("-warn-long-function-bodies", "-warn-long-expression-type-checking"):
            values = re.findall(re.escape(flag) + r"(?:=|\s+)(\d+)", command)
            assert values and set(values) == {limit}, (module, flag, values)
        assert "-warnings-as-errors" in command, module
PYTHON
echo "Swift warning enforcement: PASS (warnings-as-errors, source 150 ms, tests 300 ms; normal consumers unchanged)"
