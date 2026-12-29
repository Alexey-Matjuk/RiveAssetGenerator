#!/usr/bin/env bash
# Exercise the actual build plugin, not a separate inventory implementation.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -n "${RIVE_CI_SMOKE_FIXTURE:-}" ]]; then
    # A fixed fresh CI directory lets identical debug compilation commands
    # reuse object files across workflow runs. Fail rather than reuse a tree.
    fixture="$RIVE_CI_SMOKE_FIXTURE"
    mkdir -- "$fixture"
else
    fixture="$(mktemp -d)"
fi
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p Sources/{Probe,OtherTarget,Empty}/
asset_catalog=""
if [[ "$(uname -s)" == Darwin ]]; then
    asset_catalog=', .process("Assets.xcassets")'
    mkdir -p Sources/Probe/Assets.xcassets/example.dataset
    echo '{"info":{"author":"xcode","version":1}}' >Sources/Probe/Assets.xcassets/Contents.json
    echo '{"data":[{"filename":"compiled.riv","idiom":"universal"}],"info":{"author":"xcode","version":1}}' >Sources/Probe/Assets.xcassets/example.dataset/Contents.json
    echo invalid >Sources/Probe/Assets.xcassets/example.dataset/compiled.riv
fi
cat >Package.swift <<SWIFT
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "ResourceProbe", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "$repo")], targets: [
    .executableTarget(name: "Probe", exclude: ["Excluded"], resources: [.copy("Copied"), .process("Processed")$asset_catalog],
        plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$repo")")]),
    .target(name: "OtherTarget", resources: [.copy("other.riv")],
        plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$repo")")]),
    .target(name: "Empty", plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$repo")")])
])
SWIFT
cat >Sources/Probe/main.swift <<'SWIFT'
import Foundation
let names = RiveAsset.allCases.map(\.rawValue).sorted()
precondition(names == ["copied", "processed"])
let defaultSize: CGSize = RiveAsset.copied.size
let otherSize: CGSize = RiveArtboardReference.copied.other.size
let otherMachineSize: CGSize = RiveStateMachineReference.copied.other.otherMachine.size
precondition(defaultSize.width == 320 && defaultSize.height == 540)
precondition(otherSize.width == 640 && otherSize.height == 360)
precondition(otherMachineSize.width == otherSize.width && otherMachineSize.height == otherSize.height)
let folder = Bundle.module.resourceURL!
let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
let packaged = files.compactMap { item -> String? in
    guard let url = item as? URL, url.pathExtension == "riv" else { return nil }
    return url.deletingPathExtension().lastPathComponent
}.sorted()
precondition(names == packaged)
SWIFT
echo 'public let ready = true' >Sources/OtherTarget/Other.swift
echo 'public let ready = true' >Sources/Empty/Empty.swift
mkdir -p Sources/Probe/Excluded Outside
echo invalid >Sources/Probe/Excluded/excluded.riv
echo invalid >Sources/Probe/unhandled.riv
echo invalid >Sources/Empty/stray.riv
echo invalid >Outside/escape.riv
make_rive() { python3 "$repo/gradle-plugin/smoke/fixture.py" "$@"; }
make_rive Sources/Probe/Copied/nested/copied.riv
make_rive Sources/Probe/Processed/nested/processed.riv
make_rive Sources/OtherTarget/other.riv
swift build "$@"
swift run "$@" --skip-build Probe
source="$(find .build -path '*/Probe/destination/*/RiveAsset.generated.swift' -print -quit)"
other="$(find .build -path '*/OtherTarget/destination/*/RiveAsset.generated.swift' -print -quit)"
empty="$(find .build -path '*/Empty/destination/*/RiveAsset.generated.swift' -print -quit)"
test -n "$source"; test -n "$other"; test -n "$empty"
grep -F 'case `other` = "other"' "$other"
grep -F 'No Rive resources.' "$empty"
! grep -E 'unhandled|excluded|compiled|case `other`' "$source"
ln -s "$fixture/Outside" Sources/Probe/Copied/escaped-directory
ln -s "$fixture/Outside/escape.riv" Sources/Probe/Copied/escaped.riv
make_rive Sources/Probe/Copied/nested/added.riv 401
swift build "$@"
grep -F 'case `added` = "added"' "$source"
grep -F 'case `copied` = "copied"' "$source"
! grep -F 'case `escaped`' "$source"
make_rive Sources/Probe/Copied/nested/added.riv 402
swift build "$@"
grep -F 'width: 402.0' "$source"
rm Sources/Probe/Copied/nested/added.riv
swift build "$@"
! grep -F 'case `added`' "$source"
echo "SwiftPM target resources: PASS"
