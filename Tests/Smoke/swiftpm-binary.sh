#!/usr/bin/env bash
# Check the binary plugin against a local release kit or a published version.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
ref="${1:?Usage: swiftpm-binary.sh <release-kit|repository-https-url> [version]}"
version="${2:-}"
mkdir -p "$fixture/Consumer/Sources/Probe/Resources"
python3 "$repo/gradle-plugin/smoke/fixture.py" "$fixture/Consumer/Sources/Probe/Resources/sample.riv"
case "$ref" in
  https://*)
    test -n "$version"
    dependency="$(python3 -c 'import json, sys; print(".package(url: " + json.dumps(sys.argv[1]) + ", exact: " + json.dumps(sys.argv[2]) + ")")' "$ref" "$version")"
    ;;
  *)
    cp -R "$ref/package" "$fixture/RiveAssetGenerator"
    # Exercise identical plugin and host bytes locally. The real HTTPS archive
    # index selection is checked in remote mode after publication.
    python3 - "$ref/assets" "$fixture/RiveAssetGenerator" <<'PY'
import hashlib, json, platform, re, shutil, sys
from pathlib import Path
assets, package = map(Path, sys.argv[1:])
record_bytes = (package / "RELEASE.json").read_bytes()
assert (assets / "RELEASE.json").read_bytes() == record_bytes
record = json.loads(record_bytes)
assert hashlib.sha256((package / "Plugins/RiveCatalogPlugin/plugin.swift").read_bytes()).hexdigest() == record["pluginSHA256"]
index_name = record["swiftPMIndex"]
assert Path(index_name).name == index_name
index_bytes = (assets / index_name).read_bytes()
assert hashlib.sha256(index_bytes).hexdigest() == record["swiftPMIndexSHA256"]
index = json.loads(index_bytes)
host = {("Darwin", "arm64"): "macos-aarch64",
        ("Darwin", "x86_64"): "macos-x86_64",
        ("Linux", "x86_64"): "linux-x86_64"}[(platform.system(), platform.machine())]
entry = record["hosts"][host]
archive_name = entry["swiftPMArchive"]
assert Path(archive_name).name == archive_name
assert {"fileName": archive_name, "checksum": entry["swiftPMArchiveSHA256"],
        "supportedTriples": entry["supportedTriples"]} in index["archives"]
archive = assets / archive_name
assert hashlib.sha256(archive.read_bytes()).hexdigest() == entry["swiftPMArchiveSHA256"]
manifest = package / "Package.swift"
original = manifest.read_text()
assert hashlib.sha256(original.encode()).hexdigest() == record["packageManifestSHA256"]
shutil.copyfile(archive, package / archive.name)
local, count = re.subn(r'url: "[^"]+", checksum: "[^"]+"', f'path: "{archive.name}"', original)
assert count == 1
manifest.write_text(local)
PY
    dependency='.package(path: "../RiveAssetGenerator")'
    ;;
esac
cat >"$fixture/Consumer/Package.swift" <<SWIFT
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "BinaryProbe", platforms: [.macOS(.v14)], dependencies: [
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
args=(--cache-path "$fixture/cache" --disable-dependency-cache --disable-netrc)
if [[ "$(uname -s)" == Darwin ]]; then args+=(--disable-keychain); fi
swift run "${args[@]}" Probe
if [[ "$ref" == https://* ]]; then
    checkout="$(find .build/checkouts -mindepth 1 -maxdepth 1 -type d -iname 'RiveAssetGenerator*' -print -quit)"
    test -n "$checkout"
    test ! -e "$checkout/Sources"
    test ! -e "$checkout/.gitmodules"
    python3 - "$checkout" "$version" <<'PY'
import hashlib, json, sys
from pathlib import Path
p = Path(sys.argv[1]); record = json.loads((p / "RELEASE.json").read_text())
assert record["version"] == sys.argv[2]
assert hashlib.sha256((p / "Package.swift").read_bytes()).hexdigest() == record["packageManifestSHA256"]
assert hashlib.sha256((p / "Plugins/RiveCatalogPlugin/plugin.swift").read_bytes()).hexdigest() == record["pluginSHA256"]
print("Source commit:", record["sourceCommit"])
PY
fi
