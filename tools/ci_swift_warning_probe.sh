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
swift build --scratch-path "$fixture/strict-build" -Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150
echo "Swift warning enforcement: PASS (swiftc and SwiftPM reject warnings only with strict policy)"
