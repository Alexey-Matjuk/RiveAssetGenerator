#!/usr/bin/env bash
# Check the binary plugin against a local release kit or a published version.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
ref="${1:?Usage: swiftpm-binary.sh <release-kit|repository-https-url> [version]}"
version="${2:-}"
# The current release must support app deployment at Rive’s macOS floor.
# For explicitly verifying a historical release with a higher floor, override it.
consumer_macos="${RIVE_SWIFTPM_CONSUMER_MACOS_MIN:-13.1}"
[[ "$consumer_macos" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Invalid macOS deployment version"; exit 1; }
mkdir -p "$fixture/Consumer/Sources/Probe/Resources" "$fixture/Consumer/Tests/ProbeTests"
python3 "$repo/gradle-plugin/smoke/fixture.py" "$fixture/Consumer/Sources/Probe/Resources/sample.riv"
args=(--cache-path "$fixture/cache" --disable-dependency-cache --disable-netrc)
if [[ "$(uname -s)" == Darwin ]]; then args+=(--disable-keychain); fi
verify_host() {
    # Check the reviewed manifest before evaluating its host selection. Local
    # smoke then substitutes only the selected URL with the verified archive.
    python3 - "$1" "$2" "${3:-}" "${args[@]}" <<'PYTHON'
import hashlib, json, os, platform, shutil, subprocess, sys
from pathlib import Path
package = Path(sys.argv[1]); version, assets_dir = sys.argv[2:4]
record_bytes = (package / "RELEASE.json").read_bytes()
record = json.loads(record_bytes)
if version:
    assert record["version"] == version
manifest = package / "Package.swift"
original = manifest.read_bytes()
assert hashlib.sha256(original).hexdigest() == record["packageManifestSHA256"]
assert hashlib.sha256((package / "Plugins/RiveCatalogPlugin/plugin.swift").read_bytes()).hexdigest() == record["pluginSHA256"]
for name, checksum in record["librarySourceSHA256"].items():
    assert hashlib.sha256((package / name).read_bytes()).hexdigest() == checksum
host = {("Darwin", "arm64"): "macos-aarch64",
        ("Linux", "x86_64"): "linux-x86_64"}.get((platform.system(), platform.machine()))
if host is None:
    raise SystemExit("Unsupported build host. Use macOS arm64 or Linux x86_64.")
entry = record["hosts"][host]
archive_name = entry["swiftPMArchive"]
assert Path(archive_name).name == archive_name
checksum = entry["swiftPMArchiveSHA256"]
url = f"https://github.com/Alexey-Matjuk/RiveAssetGenerator/releases/download/{record['version']}/{archive_name}"
# Use the actual SwiftPM manifest evaluator, not a Python reimplementation
# of Swift's conditional compilation.
dumped = json.loads(subprocess.check_output(["swift", "package", "--package-path", str(package), *sys.argv[4:], "dump-package"]))
binary = [target for target in dumped["targets"] if target["name"] == "RiveCatalogBinary"]
assert len(binary) == 1 and binary[0]["type"] == "binary"
assert binary[0]["url"] == url and binary[0]["checksum"] == checksum
if assets_dir:
    assets = Path(assets_dir)
    assert (assets / "RELEASE.json").read_bytes() == record_bytes
    archive = assets / archive_name
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == checksum
    shutil.copyfile(archive, package / archive_name)
    remote = f'url: "{url}", checksum: "{checksum}"'.encode()
    assert original.count(remote) == 1
    local_manifest = original.replace(remote, f'path: "{archive_name}"'.encode(), 1)
    # An explicitly supplied checksum-verified SDK fixture avoids downloading
    # the same large Apple XCFramework twice in local/CI smoke. Evaluate and
    # verify the reviewed manifest first; make the substitution only in scratch.
    sdk = os.environ.get("RIVE_APPLE_SDK")
    if sdk and platform.system() == "Darwin":
        sdk_path = Path(sdk).resolve()
        assert (sdk_path / "macos-arm64_x86_64/RiveRuntime.framework").is_dir()
        local_sdk = package.parent / "rive-ios"
        local_sdk.mkdir()
        (local_sdk / "RiveRuntime.xcframework").symlink_to(sdk_path)
        (local_sdk / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "RiveRuntime", platforms: [.iOS(.v14), .macOS("13.1"), .tvOS(.v16), .visionOS(.v1), .macCatalyst(.v14)],
    products: [.library(name: "RiveRuntime", targets: ["RiveRuntime"])],
    targets: [.binaryTarget(name: "RiveRuntime", path: "RiveRuntime.xcframework")])
''')
        remote_sdk = b'.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")'
        assert local_manifest.count(remote_sdk) == 1
        local_manifest = local_manifest.replace(remote_sdk, f'.package(path: {json.dumps(str(local_sdk))})'.encode())
    manifest.write_bytes(local_manifest)
print("Verified SwiftPM host:", host, "source:", record["sourceCommit"])
PYTHON
}
case "$ref" in
  https://*)
    test -n "$version"
    dependency="$(python3 -c 'import json, sys; print(".package(url: " + json.dumps(sys.argv[1]) + ", exact: " + json.dumps(sys.argv[2]) + ")")' "$ref" "$version")"
    ;;
  *)
    cp -R "$ref/package" "$fixture/RiveAssetGenerator"
    verify_host "$fixture/RiveAssetGenerator" "$version" "$ref/assets"
    dependency='.package(path: "../RiveAssetGenerator")'
    ;;
esac
product=RiveAssetCore
if [[ "$(uname -s)" == Darwin ]]; then product=RiveAssetRuntime; fi
cat >"$fixture/Consumer/Package.swift" <<SWIFT
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "BinaryProbe", platforms: [.macOS("$consumer_macos")], dependencies: [
    $dependency
], targets: [
    .executableTarget(name: "Probe", dependencies: [.product(name: "$product", package: "RiveAssetGenerator")], resources: [.process("Resources")], plugins: [.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")]),
    .testTarget(name: "ProbeTests", dependencies: ["Probe", .product(name: "RiveAssetCore", package: "RiveAssetGenerator")])
])
SWIFT
cat >"$fixture/Consumer/Sources/Probe/main.swift" <<'SWIFT'
import Foundation
import RiveAssetCore
#if canImport(RiveAssetRuntime)
import RiveAssetRuntime
@MainActor func native(worker: Worker) async throws {
    _ = try await Rive(.sample.other.otherMachine, worker: worker)
    _ = try await File(source: .local(.sample), worker: worker)
    _ = RiveAssetView(.sample.other, worker: .custom(worker))
}
#endif
print("SwiftPM binary consumer: launched")
SWIFT
cat >"$fixture/Consumer/Tests/ProbeTests/BinaryProbeTests.swift" <<'SWIFT'
import Foundation
import Testing
import Probe
import RiveAssetCore

@Test
func binaryCatalog() {
    #expect(RiveAssets.allCases.map(\.resourceName) == ["sample"])
    let defaultSize: CGSize = RiveAssets.sample.size
    let selectedSize: CGSize = RiveAssets.sample.other.size
    let machineSize: CGSize = RiveAssets.sample.other.otherMachine.size
    #expect(defaultSize.width == 320 && defaultSize.height == 540)
    #expect(selectedSize.width == 640 && selectedSize.height == 360)
    #expect(machineSize.width == selectedSize.width && machineSize.height == selectedSize.height)
}
SWIFT
cd "$fixture/Consumer"
# Only the CI-created release kit is a known, reviewed source graph. A
# historical or external remote consumer remains an ordinary user build.
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 && "$ref" != https://* ]]; then
    args+=(-Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150)
fi
swift run "${args[@]}" Probe
swift test "${args[@]}" --disable-xctest --xunit-output "$fixture/binary-tests.xml"
python3 "$repo/tools/check_swift_test_results.py" "$fixture/binary-tests.xml" binaryCatalog
if [[ "$ref" == https://* ]]; then
    checkout="$(find .build/checkouts -mindepth 1 -maxdepth 1 -type d -iname 'RiveAssetGenerator*' -print -quit)"
    test -n "$checkout"
    test ! -e "$checkout/Sources/RiveRuntimeC"
    test ! -e "$checkout/Sources/RiveCatalogCLI"
    test -d "$checkout/Sources/RiveAssetCore"
    test ! -e "$checkout/.gitmodules"
    verify_host "$checkout" "$version"
fi
