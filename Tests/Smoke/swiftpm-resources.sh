#!/usr/bin/env bash
# Exercise the actual build plugin, not a separate inventory implementation.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -n "${RIVE_CI_SMOKE_FIXTURE:-}" ]]; then
    # Keep CI fixture paths deterministic. Fail rather than reuse a tree.
    fixture="$RIVE_CI_SMOKE_FIXTURE"
    mkdir -- "$fixture"
else
    fixture="$(mktemp -d)"
fi
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
dependency="$repo"
# Normal source mode remains available. CI can use the freshly compiled
# executable to test the exact same plugin through the default build system
# (including Apple's compiled asset-catalog handling), without compiling C++ again.
if [[ -n "${RIVE_CI_SMOKE_EXECUTABLE:-}" ]]; then
    dependency="$fixture/LocalGenerator"
    python3 - "$repo" "$dependency" "$RIVE_CI_SMOKE_EXECUTABLE" <<'PYTHON'
import json, platform, shutil, sys
from pathlib import Path
repo, package, executable = map(Path, sys.argv[1:])
sys.path.insert(0, str(repo / "tools"))
from swiftpm_distribution import HOSTS
host = {("Darwin", "arm64"): "macos-aarch64",
        ("Linux", "x86_64"): "linux-x86_64"}.get((platform.system(), platform.machine()))
if host is None:
    raise SystemExit("Unsupported build host. Use macOS arm64 or Linux x86_64.")
root = package / "RiveCatalog.artifactbundle"
binary = root / host / "bin/rive-catalog"
binary.parent.mkdir(parents=True)
shutil.copy2(executable, binary)
assert binary.is_file() and binary.stat().st_size > 0
(root / "info.json").write_text(json.dumps({"schemaVersion": "1.0", "artifacts": {
    "rive-catalog": {"type": "executable", "version": "0.0.0",
                     "variants": [{"path": f"{host}/bin/rive-catalog", "supportedTriples": HOSTS[host]}]}}}))
shutil.copytree(repo / "Plugins/RiveCatalogPlugin", package / "Plugins/RiveCatalogPlugin")
shutil.copytree(repo / "Sources/RiveAssetCore", package / "Sources/RiveAssetCore")
(package / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "LocalGenerator", platforms: [.macOS("13.1")],
    products: [.library(name: "RiveAssetCore", targets: ["RiveAssetCore"]), .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"])],
    targets: [.target(name: "RiveAssetCore"), .binaryTarget(name: "RiveCatalogBinary", path: "RiveCatalog.artifactbundle"),
              .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"])])
""")
PYTHON
fi
mkdir -p Sources/{Probe,OtherTarget,Empty}/ Tests/ProbeTests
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
let package = Package(name: "ResourceProbe", platforms: [.macOS("13.1")],
    dependencies: [.package(path: "$dependency")], targets: [
    .executableTarget(name: "Probe", dependencies: [.product(name: "RiveAssetCore", package: "$(basename "$dependency")")], exclude: ["Excluded"], resources: [.copy("Copied"), .process("Processed")$asset_catalog],
        plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$dependency")")]),
    .target(name: "OtherTarget", dependencies: [.product(name: "RiveAssetCore", package: "$(basename "$dependency")")], resources: [.copy("other.riv")],
        plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$dependency")")]),
    .target(name: "Empty", plugins: [.plugin(name: "RiveCatalogPlugin", package: "$(basename "$dependency")")]),
    .testTarget(name: "ProbeTests", dependencies: ["Probe", .product(name: "RiveAssetCore", package: "$(basename "$dependency")")])
])
SWIFT
cat >Sources/Probe/main.swift <<'SWIFT'
import Foundation
public func probeResourceURL() -> URL? { Bundle.module.resourceURL }
print("SwiftPM resource consumer: launched")
SWIFT
cat >Tests/ProbeTests/ResourceProbeTests.swift <<'SWIFT'
import Foundation
import Testing
import RiveAssetCore
import Probe

@Test
func catalogMetadataAndResourceOwnership() throws {
    let names = RiveAssets.allCases.map(\.resourceName).sorted()
    #expect(names == ["copied", "processed"])
    let defaultSize: CGSize = RiveAssets.copied.size
    let otherSize: CGSize = RiveAssets.copied.other.size
    let otherMachineSize: CGSize = RiveAssets.copied.other.otherMachine.size
    func width<S: RiveAssetSelection>(_ path: S) -> Double { path.size.width }
    let selectedWidth = width(.copied.other.otherMachine)
    #expect(selectedWidth == 640)
    #expect(defaultSize.width == 320 && defaultSize.height == 540)
    #expect(otherSize.width == 640 && otherSize.height == 360)
    #expect(otherMachineSize.width == otherSize.width && otherMachineSize.height == otherSize.height)
    let metadata = RiveAssets.copied.metadata
    try #require(!metadata.artboards.isEmpty)
    #expect(metadata.artboards[0].viewModelIndex == 0)
    #expect(metadata.viewModels.map(\.name) == ["Chest", "Details", "Theme"])
    try #require(metadata.viewModels.count == 3)
    let model = metadata.viewModels[0]
    #expect(model.instances.map(\.name) == ["Closed", "Open"])
    #expect(model.instances.map(\.index) == [0, 1])
    #expect(model.instances.map(\.isDefault) == [true, false])
    #expect(model.properties.map(\.name) == ["Progress", "Child", "Mode"])
    try #require(model.properties.count == 3)
    #expect(model.properties[1].viewModelIndex == 1 && model.properties[2].enumIndex == 1)
    #expect(metadata.viewModels[1].instances.isEmpty && metadata.viewModels[2].isGlobal)
    try #require(metadata.enums.count > 1)
    #expect(metadata.enums[1].cases == ["Light", "Dark"])
    let folder = try #require(probeResourceURL())
    let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
    let packaged = files.compactMap { item -> String? in
        guard let url = item as? URL, url.pathExtension == "riv" else { return nil }
        return url.deletingPathExtension().lastPathComponent
    }.sorted()
    #expect(names == packaged)
}
SWIFT
echo 'public let ready = true' >Sources/OtherTarget/Other.swift
echo 'public let ready = true' >Sources/Empty/Empty.swift
mkdir -p Sources/Probe/Excluded Outside
echo invalid >Sources/Probe/Excluded/excluded.riv
echo invalid >Sources/Probe/unhandled.riv
echo invalid >Sources/Empty/stray.riv
echo invalid >Outside/escape.riv
make_rive() { python3 "$repo/gradle-plugin/smoke/fixture.py" "$@"; }
make_rive Sources/Probe/Copied/nested/copied.riv --bindings
make_rive Sources/Probe/Processed/nested/processed.riv
make_rive Sources/OtherTarget/other.riv
# In CI the source targets are ours. The staged dependency also contains only
# our manifests/plugin, so compile build-time Swift (including the actual
# plugin) strictly there, without affecting a remote SDK manifest.
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    set -- -Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150 "$@"
    if [[ -n "${RIVE_CI_SMOKE_EXECUTABLE:-}" ]]; then
        set -- -Xbuild-tools-swiftc -warnings-as-errors -Xbuild-tools-swiftc -Xfrontend -Xbuild-tools-swiftc -warn-long-function-bodies=150 -Xbuild-tools-swiftc -Xfrontend -Xbuild-tools-swiftc -warn-long-expression-type-checking=150 "$@"
    fi
fi
# No configuration file is needed for the complete metadata inventory.
swift build "$@"
swift run "$@" --skip-build Probe
swift test "$@" --disable-xctest --xunit-output "$fixture/resources-tests.xml"
python3 "$repo/tools/check_swift_test_results.py" "$fixture/resources-tests.xml" catalogMetadataAndResourceOwnership
source="$(find .build -path '*/Probe/destination/*/RiveAsset.generated.swift' -print -quit)"
other="$(find .build -path '*/OtherTarget/destination/*/RiveAsset.generated.swift' -print -quit)"
empty="$(find .build -path '*/Empty/destination/*/RiveAsset.generated.swift' -print -quit)"
test -n "$source"; test -n "$other"; test -n "$empty"
grep -F 'public static let `other` = OtherAsset()' "$other"
grep -F 'No Rive resources.' "$empty"
! grep -E 'unhandled|excluded|compiled|public static let `other`' "$source"
ln -s "$fixture/Outside" Sources/Probe/Copied/escaped-directory
ln -s "$fixture/Outside/escape.riv" Sources/Probe/Copied/escaped.riv
make_rive Sources/Probe/Copied/nested/added.riv 401
swift build "$@"
grep -F 'public static let `added` = AddedAsset()' "$source"
grep -F 'public static let `copied` = CopiedAsset()' "$source"
! grep -F 'public static let `escaped`' "$source"
make_rive Sources/Probe/Copied/nested/added.riv 402
swift build "$@"
grep -F 'width: 402.0' "$source"
rm Sources/Probe/Copied/nested/added.riv
swift build "$@"
! grep -F 'public static let `added`' "$source"
echo "SwiftPM target resources: PASS"

# Unknown configuration keys must fail a real plugin build.
printf '{"unexpected":false}\n' >RiveCatalog.json
if swift build "$@" >invalid-config.log 2>&1; then
    cat invalid-config.log
    echo "Expected invalid configuration to fail" >&2; exit 1
fi
if ! grep -Fq 'Unknown catalog configuration keys: unexpected' invalid-config.log; then
    cat invalid-config.log; echo "Unexpected configuration rejection" >&2; exit 1
fi
echo "Expected configuration rejection: unknown key PASS"
