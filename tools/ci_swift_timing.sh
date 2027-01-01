#!/usr/bin/env bash
# Add the same target-specific timing policy as Package.swift to a disposable
# CI-generated package. Never apply this to a published or remote package.
rive_ci_add_package_timing() {
    cat >> "$1" <<'SWIFT_TIMING'

for target in package.targets where target.name != "RiveRuntimeC" &&
    [.regular, .executable, .test].contains(target.type) {
    let limit = target.type == .test ? 300 : 150
    target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags([
        "-Xfrontend", "-warn-long-function-bodies=\(limit)",
        "-Xfrontend", "-warn-long-expression-type-checking=\(limit)",
    ])]
}
SWIFT_TIMING
}
