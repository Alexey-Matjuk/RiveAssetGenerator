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
    expectSelectionSizes()
    try expectBindingMetadata()
    try expectPackagedResources(names)
}

private func expectSelectionSizes() {
    let defaultSize: CGSize = RiveAssets.copied.size
    let otherSize: CGSize = RiveAssets.copied.other.size
    let otherMachineSize: CGSize = RiveAssets.copied.other.otherMachine.size
    func width<S: RiveAssetSelection>(_ path: S) -> Double { path.size.width }
    let selectedWidth = width(.copied.other.otherMachine)
    #expect(selectedWidth == 640)
    #expect(defaultSize.width == 320 && defaultSize.height == 540)
    #expect(otherSize.width == 640 && otherSize.height == 360)
    #expect(otherMachineSize.width == otherSize.width && otherMachineSize.height == otherSize.height)
}

private func expectBindingMetadata() throws {
    let metadata = RiveAssets.copied.metadata
    try #require(!metadata.artboards.isEmpty)
    #expect(metadata.artboards[0].viewModelIndex == 0)
    expectValues(metadata.viewModels, \.name, equalTo: ["Chest", "Details", "Theme"])
    try #require(metadata.viewModels.count == 3)
    try expectModelProperties(metadata.viewModels[0])
    #expect(metadata.viewModels[1].instances.isEmpty && metadata.viewModels[2].isGlobal)
    try #require(metadata.enums.count > 1)
    #expect(metadata.enums[1].cases == ["Light", "Dark"])
}

private func expectModelProperties(_ model: RiveCatalogMetadata.ViewModel) throws {
    expectValues(model.instances, \.name, equalTo: ["Closed", "Open"])
    expectValues(model.instances, \.index, equalTo: [0, 1])
    expectValues(model.instances, \.isDefault, equalTo: [true, false])
    expectValues(model.properties, \.name, equalTo: ["Progress", "Child", "Mode"])
    try #require(model.properties.count == 3)
    #expect(model.properties[1].viewModelIndex == 1 && model.properties[2].enumIndex == 1)
}

private func expectValues<Element, Value: Equatable>(
    _ elements: [Element],
    _ keyPath: KeyPath<Element, Value>,
    equalTo expected: [Value],
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let actual = elements.map { $0[keyPath: keyPath] }
    #expect(actual == expected, sourceLocation: sourceLocation)
}

private func expectPackagedResources(_ names: [String]) throws {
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
# Verify the real plugin output in both the unhandled and strict builds.
verify_generated_catalogs() {
    local build_root="$1" other empty
    source="$(find "$build_root" -path '*/Probe/destination/*/RiveAsset.generated.swift' -print -quit)"
    other="$(find "$build_root" -path '*/OtherTarget/destination/*/RiveAsset.generated.swift' -print -quit)"
    empty="$(find "$build_root" -path '*/Empty/destination/*/RiveAsset.generated.swift' -print -quit)"
    test -n "$source" && test -n "$other" && test -n "$empty" || return 1
    grep -F 'public static let `copied` = CopiedAsset()' "$source" || return 1
    grep -F 'public static let `processed` = ProcessedAsset()' "$source" || return 1
    grep -F 'public static let `other` = OtherAsset()' "$other" || return 1
    grep -F 'No Rive resources.' "$empty" || return 1
    if grep -E 'unhandled|excluded|compiled|public static let `other`' "$source"; then
        echo "Unexpected asset in the declared resource catalog" >&2; return 1
    fi
}

# In CI prove that the two deliberately unhandled invalid files are ignored by
# the actual plugin before promoting Swift compiler warnings. SwiftPM 6.4 also
# promotes package-level warnings when passed -warnings-as-errors, so this
# intentional diagnostic uses a separate, ordinary scratch build.
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    unhandled_build="$fixture/unhandled-build"
    if ! swift build "$@" --scratch-path "$unhandled_build" >"$fixture/unhandled.log" 2>&1; then
        cat "$fixture/unhandled.log"; exit 1
    fi
    if ! verify_generated_catalogs "$unhandled_build"; then
        cat "$fixture/unhandled.log"; exit 1
    fi
    if ! python3 - "$fixture" <<'PYTHON_UNHANDLED'
import re
import sys
from pathlib import Path

fixture = Path(sys.argv[1])
log = re.sub(r"\x1b\[[0-9;]*m", "", (fixture / "unhandled.log").read_text(errors="replace"))
expected = {fixture / "Sources/Probe/unhandled.riv", fixture / "Sources/Empty/stray.riv"}
expected = {path.resolve() for path in expected}
assert all(path.is_file() for path in expected), "Missing intentional unhandled resource"
heading = r"^warning: '[^']+': found "
message = r" file\(s\) which are unhandled; explicitly declare them as resources or exclude from the target[ \t]*"
paths = re.findall(heading + "1" + message + r"\n[ \t]+([^\n]+\.riv)[ \t]*$", log, re.M)
assert len(paths) == len(re.findall(heading + r"[0-9]+" + message + "$", log, re.M)), "Unexpected unhandled resource diagnostic format"
assert {Path(path).resolve() for path in paths} == expected, "Unexpected or missing unhandled resource warning"

# The original build has now tested genuine undeclared files. Keep both files
# physically present, but explicitly exclude exactly those two in this scratch
# manifest so the fresh strict build can enforce actual compiler warnings.
manifest = fixture / "Package.swift"
text = manifest.read_text()
for old, new in (
    ('exclude: ["Excluded"]', 'exclude: ["Excluded", "unhandled.riv"]'),
    ('.target(name: "Empty", plugins:', '.target(name: "Empty", exclude: ["stray.riv"], plugins:'),
):
    assert text.count(old) == 1, f"Unexpected fixture manifest: {old}"
    text = text.replace(old, new, 1)
manifest.write_text(text)
PYTHON_UNHANDLED
    then
        cat "$fixture/unhandled.log"; exit 1
    fi
    echo "Expected SwiftPM unhandled-resource diagnostics and plugin isolation: PASS"
fi

# In CI the source targets are ours. The staged dependency also contains only
# our manifests/plugin, so compile build-time Swift (including the actual
# plugin) strictly there, without affecting a remote SDK manifest.
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    source "$repo/tools/ci_swift_timing.sh"
    rive_ci_add_package_timing Package.swift
    set -- -Xswiftc -warnings-as-errors "$@"
    if [[ -n "${RIVE_CI_SMOKE_EXECUTABLE:-}" ]]; then
        rive_ci_add_package_timing "$dependency/Package.swift"
        set -- -Xbuild-tools-swiftc -warnings-as-errors -Xbuild-tools-swiftc -Xfrontend -Xbuild-tools-swiftc -warn-long-function-bodies=150 -Xbuild-tools-swiftc -Xfrontend -Xbuild-tools-swiftc -warn-long-expression-type-checking=150 "$@"
    fi
fi
# No configuration file is needed for the complete metadata inventory.
swift build "$@"
swift run "$@" --skip-build Probe
swift test "$@" --disable-xctest --xunit-output "$fixture/resources-tests.xml"
python3 "$repo/tools/check_swift_test_results.py" "$fixture/resources-tests.xml" catalogMetadataAndResourceOwnership
verify_generated_catalogs .build
ln -s "$fixture/Outside" Sources/Probe/Copied/escaped-directory
ln -s "$fixture/Outside/escape.riv" Sources/Probe/Copied/escaped.riv
make_rive Sources/Probe/Copied/nested/added.riv 401
swift build "$@"
grep -F 'public static let `added` = AddedAsset()' "$source"
grep -F 'public static let `copied` = CopiedAsset()' "$source"
if grep -F 'public static let `escaped`' "$source"; then
    echo "Unexpected escaped resource in catalog" >&2; exit 1
fi
make_rive Sources/Probe/Copied/nested/added.riv 402
swift build "$@"
grep -F 'width: 402.0' "$source"
rm Sources/Probe/Copied/nested/added.riv
swift build "$@"
if grep -F 'public static let `added`' "$source"; then
    echo "Removed resource is still in catalog" >&2; exit 1
fi
echo "SwiftPM target resources: PASS"

# The shared CLI reports unknown keys as warnings without altering either
# output format. Prove that the actual build plugin forwards the diagnostic
# on a successful command and the generated catalog is byte-identical.
cp "$source" before-configuration.swift
printf '{"zUnexpected":false,"aUnexpected":null}\n' >RiveCatalog.json
if ! swift build "$@" >warning-config.log 2>&1; then
    cat warning-config.log; exit 1
fi
if ! sed -E $'s/\033\\[[0-9;]*m//g' warning-config.log | grep -F 'warning: Unknown catalog configuration keys: "aUnexpected", "zUnexpected"'; then
    cat warning-config.log; echo "Missing configuration warning" >&2; exit 1
fi
cmp before-configuration.swift "$source"
printf '{"configurationWarningsAsErrors":true,"zUnexpected":false,"aUnexpected":null}\n' >RiveCatalog.json
if swift build "$@" >invalid-config.log 2>&1; then
    cat invalid-config.log
    echo "Expected strict configuration to fail" >&2; exit 1
fi
if ! sed -E $'s/\033\\[[0-9;]*m//g' invalid-config.log | grep -F 'error: Unknown catalog configuration keys: "aUnexpected", "zUnexpected"'; then
    cat invalid-config.log; echo "Unexpected configuration rejection" >&2; exit 1
fi
cmp before-configuration.swift "$source"
echo "Configuration warnings and strict rejection through SwiftPM: PASS"

# In hosted CI exercise the actual CLI independently of the plugins. A warning
# belongs on stderr only; both output formats must remain identical, and strict
# or genuinely invalid configurations must never produce an output file.
if [[ -n "${RIVE_CI_SMOKE_EXECUTABLE:-}" ]]; then
    cli="$RIVE_CI_SMOKE_EXECUTABLE"
    sample=Sources/Probe/Copied/nested/copied.riv
    mkdir cli-configuration
    printf '{}\n' >cli-configuration/valid.json
    printf '{"configurationWarningsAsErrors":false,"unexpected":null}\n' >cli-configuration/warning.json
    printf '{"configurationWarningsAsErrors":true,"unexpected":null}\n' >cli-configuration/strict.json
    printf '{"configurationWarningsAsErrors":true}\n' >cli-configuration/strict-valid.json
    printf '{"aliases":null}\n' >cli-configuration/invalid-aliases.json
    printf '{"configurationWarningsAsErrors":"true"}\n' >cli-configuration/invalid-policy.json
    printf '{' >cli-configuration/invalid-json.json
    for format in swift json; do
        for config in valid warning strict-valid; do
            "$cli" --format "$format" --output "cli-configuration/$config.generated.$format" --config "cli-configuration/$config.json" "$sample" \
                >"cli-configuration/$config-$format.stdout" 2>"cli-configuration/$config-$format.stderr"
            test ! -s "cli-configuration/$config-$format.stdout"
        done
        cmp "cli-configuration/valid.generated.$format" "cli-configuration/warning.generated.$format"
        cmp "cli-configuration/valid.generated.$format" "cli-configuration/strict-valid.generated.$format"
        test ! -s "cli-configuration/valid-$format.stderr"
        test ! -s "cli-configuration/strict-valid-$format.stderr"
        grep -F 'warning: Unknown catalog configuration keys: "unexpected"' "cli-configuration/warning-$format.stderr"
        for config in strict invalid-aliases invalid-policy invalid-json; do
            rejected="cli-configuration/rejected-$config.$format"
            if "$cli" --format "$format" --output "$rejected" --config "cli-configuration/$config.json" "$sample" \
                >"cli-configuration/rejected-$config-$format.stdout" 2>"cli-configuration/rejected-$config-$format.stderr"; then
                echo "Unexpected success for $config ($format)" >&2; exit 1
            fi
            test ! -e "$rejected"
            test ! -s "cli-configuration/rejected-$config-$format.stdout"
            grep -F 'error: ' "cli-configuration/rejected-$config-$format.stderr"
        done
        grep -F 'error: Unknown catalog configuration keys: "unexpected"' "cli-configuration/rejected-strict-$format.stderr"
        grep -F 'error: Invalid catalog configuration' "cli-configuration/rejected-invalid-json-$format.stderr"
        grep -F 'at "aliases":' "cli-configuration/rejected-invalid-aliases-$format.stderr"
        grep -F 'at "configurationWarningsAsErrors":' "cli-configuration/rejected-invalid-policy-$format.stderr"
    done
    echo "Standalone CLI configuration diagnostics (Swift and JSON): PASS"
fi
