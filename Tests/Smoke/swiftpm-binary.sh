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
mkdir -p "$fixture/Consumer/Sources/Probe/Resources"
python3 "$repo/gradle-plugin/smoke/fixture.py" "$fixture/Consumer/Sources/Probe/Resources/sample.riv"
args=(--cache-path "$fixture/cache" --disable-dependency-cache --disable-netrc)
if [[ "$(uname -s)" == Darwin ]]; then args+=(--disable-keychain); fi
verify_host() {
    # Check the reviewed manifest before evaluating its host selection. Local
    # smoke then substitutes only the selected URL with the verified archive.
    python3 - "$1" "$2" "${3:-}" "${args[@]}" <<'PYTHON'
import hashlib, json, platform, shutil, subprocess, sys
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
host = {("Darwin", "arm64"): "macos-aarch64",
        ("Darwin", "x86_64"): "macos-x86_64",
        ("Linux", "x86_64"): "linux-x86_64"}[(platform.system(), platform.machine())]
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
    manifest.write_bytes(original.replace(remote, f'path: "{archive_name}"'.encode(), 1))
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
cat >"$fixture/Consumer/Package.swift" <<SWIFT
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "BinaryProbe", platforms: [.macOS("$consumer_macos")], dependencies: [
    $dependency
], targets: [
    .executableTarget(name: "Probe", resources: [.process("Resources")], plugins: [.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")])
])
SWIFT
cat >"$fixture/Consumer/Sources/Probe/main.swift" <<'SWIFT'
import Foundation
precondition(RiveAsset.allCases.map(\.rawValue) == ["sample"])
let defaultSize: CGSize = RiveAsset.sample.size
let selectedSize: CGSize = RiveArtboardReference.sample.other.size
let machineSize: CGSize = RiveStateMachineReference.sample.other.otherMachine.size
precondition(defaultSize.width == 320 && defaultSize.height == 540)
precondition(selectedSize.width == 640 && selectedSize.height == 360)
precondition(machineSize.width == selectedSize.width && machineSize.height == selectedSize.height)
print("Binary SwiftPM catalog: PASS")
SWIFT
cd "$fixture/Consumer"
swift run "${args[@]}" Probe
if [[ "$ref" == https://* ]]; then
    checkout="$(find .build/checkouts -mindepth 1 -maxdepth 1 -type d -iname 'RiveAssetGenerator*' -print -quit)"
    test -n "$checkout"
    test ! -e "$checkout/Sources"
    test ! -e "$checkout/.gitmodules"
    verify_host "$checkout" "$version"
fi
