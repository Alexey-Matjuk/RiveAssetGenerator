#!/usr/bin/env bash
# Exercise the actual toolchain, not just the workflow's declared flag.
# Expected diagnostics remain captured so they cannot masquerade as CI failures.
set -euo pipefail
[[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]] || { echo "Swift warning policy not enabled in CI" >&2; exit 1; }
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p Sources/WarningProbe
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "WarningProbe", targets: [.target(name: "WarningProbe")])
SWIFT
source=Sources/WarningProbe/WarningProbe.swift
printf '%s\n' '#warning("RIVE_CI_SWIFT_WARNING_PROBE")' 'public let value = 42' > "$source"
check_warning_policy() {
    local label="$1"; shift
    local normal="$fixture/$label-normal.log"
    if ! "$@" >"$normal" 2>&1; then cat "$normal"; exit 1; fi
    if ! grep -Fq 'warning: RIVE_CI_SWIFT_WARNING_PROBE' "$normal"; then cat "$normal"; exit 1; fi
}
check_warning_policy swiftc swiftc -typecheck "$source"
if swiftc -warnings-as-errors -typecheck "$source" >swiftc-strict.log 2>&1; then
    echo "Swift compiler accepted a project-owned warning under strict policy" >&2; exit 1
fi
grep -Fq 'error: RIVE_CI_SWIFT_WARNING_PROBE' swiftc-strict.log || { cat swiftc-strict.log; exit 1; }
check_warning_policy swiftpm swift build --scratch-path "$fixture/normal-build"
if swift build --scratch-path "$fixture/strict-build" -Xswiftc -warnings-as-errors >swiftpm-strict.log 2>&1; then
    echo "SwiftPM accepted a project-owned warning under strict policy" >&2; exit 1
fi
grep -Fq 'error: RIVE_CI_SWIFT_WARNING_PROBE' swiftpm-strict.log || { cat swiftpm-strict.log; exit 1; }
# Clean project-owned code must still build with the same strict flag.
printf '%s\n' 'public let value = 42' > "$source"
swiftc -warnings-as-errors -typecheck "$source"
swift build --scratch-path "$fixture/strict-build" -Xswiftc -warnings-as-errors
echo "Swift warning enforcement: PASS (swiftc and SwiftPM reject warnings only with strict policy)"
