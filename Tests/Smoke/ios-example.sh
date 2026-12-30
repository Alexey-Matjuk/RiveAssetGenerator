#!/usr/bin/env bash
# Build the actual example Xcode project without rebuilding the native generator
# or downloading RiveRuntime again. CI supplies the freshly built executable
# and the checksum-verified official SDK used by apple-bindings.sh.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
: "${RIVE_CI_SMOKE_EXECUTABLE:?Supply the freshly built rive-catalog executable}"
: "${RIVE_APPLE_SDK:?Supply the verified official RiveRuntime.xcframework directory}"
test -x "$RIVE_CI_SMOKE_EXECUTABLE"
test -d "$RIVE_APPLE_SDK"
fixture="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/rive-ios-example.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT

python3 - "$repo" "$fixture" "$RIVE_CI_SMOKE_EXECUTABLE" "$RIVE_APPLE_SDK" <<'PYTHON'
import json
from pathlib import Path
import platform
import shutil
import sys

repo, fixture, executable, sdk = map(Path, sys.argv[1:])
host = {"arm64": "macos-aarch64", "x86_64": "macos-x86_64"}[platform.machine()]
triple = {"macos-aarch64": "arm64-apple-macosx", "macos-x86_64": "x86_64-apple-macosx"}[host]

# Use the exact same plugin source and executable as the main CI job, packaged
# the way the released SwiftPM binary distribution is packaged.
artifact = fixture / "RiveCatalog.artifactbundle"
binary = artifact / host / "bin/rive-catalog"
binary.parent.mkdir(parents=True)
shutil.copy2(executable, binary)
(artifact / "info.json").write_text(json.dumps({
    "schemaVersion": "1.0",
    "artifacts": {
        "rive-catalog": {"type": "executable", "version": "0.0.0", "variants": [
            {"path": f"{host}/bin/rive-catalog", "supportedTriples": [triple]}
        ]}
    }
}))
shutil.copytree(repo / "Plugins/RiveCatalogPlugin", fixture / "Plugins/RiveCatalogPlugin")
(fixture / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "RiveAssetGenerator", platforms: [.macOS(.v14)],
    products: [.plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"])],
    targets: [.binaryTarget(name: "RiveCatalogBinary", path: "RiveCatalog.artifactbundle"),
              .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"])])
""")

# The pinned SDK was already verified by apple-bindings.sh. Mirror its
# binary-only package locally to avoid downloading the same release again.
sdk_package = fixture / "rive-ios"
sdk_package.mkdir()
(sdk_package / "RiveRuntime.xcframework").symlink_to(sdk.resolve(), target_is_directory=True)
(sdk_package / "Package.swift").write_text("""// swift-tools-version:5.10
import PackageDescription
let package = Package(name: "RiveRuntime",
    platforms: [.iOS("14.0"), .visionOS("1.0"), .tvOS("16.0"), .macOS("13.1"), .macCatalyst("14.0")],
    products: [.library(name: "RiveRuntime", targets: ["RiveRuntime"])],
    targets: [.binaryTarget(name: "RiveRuntime", path: "RiveRuntime.xcframework")])
""")

example = fixture / "Examples/iOS"
shutil.copytree(repo / "Examples/iOS", example,
                ignore=shutil.ignore_patterns(".build", ".swiftpm", "DerivedData", "xcuserdata", "*.xcuserstate"))
manifest = example / "BindingExampleAssets/Package.swift"
original = '.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")'
contents = manifest.read_text()
assert contents.count(original) == 1
manifest.write_text(contents.replace(original, '.package(name: "rive-ios", path: "../../../rive-ios")'))
project = example / "RiveBindingExample.xcodeproj/project.pbxproj"
contents = project.read_text()
original = '''isa = XCRemoteSwiftPackageReference;
            repositoryURL = "https://github.com/rive-app/rive-ios.git";
            requirement = { kind = exactVersion; version = 6.32.1; };'''
assert contents.count(original) == 1
project.write_text(contents.replace(original, '''isa = XCLocalSwiftPackageReference;
            relativePath = "../../rive-ios";'''))
PYTHON

# CI may use an already-installed iPhone simulator. No simulator is created or
# erased; local runs default to compiling app and UI tests only.
action=build-for-testing
destination='generic/platform=iOS Simulator'
test_args=(-parallel-testing-enabled NO)
if [[ "${RIVE_IOS_EXAMPLE_UI_TEST:-0}" == 1 ]]; then
    device="$(python3 - <<'PYTHON'
import json
import re
import subprocess
try:
    data = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "-j"], timeout=30))
except (subprocess.SubprocessError, OSError, ValueError):
    raise SystemExit(0)
for runtime, devices in sorted(data["devices"].items(),
        key=lambda entry: tuple(map(int, re.findall(r"\d+", entry[0]))), reverse=True):
    if ".iOS-" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and device["name"].startswith("iPhone"):
            print(device["udid"])
            raise SystemExit(0)
PYTHON
)"
    if [[ -n "$device" ]]; then
        action=test
        destination="platform=iOS Simulator,id=$device"
        echo "Running iOS example UI tests on a preinstalled simulator."
    else
        echo "No available iPhone simulator; compiling the UI tests without launching them."
    fi
fi

# Work in isolated DerivedData; don't need a development team.
xcodebuild \
    -project "$fixture/Examples/iOS/RiveBindingExample.xcodeproj" \
    -scheme RiveBindingExample \
    -configuration Debug \
    -destination "$destination" \
    -derivedDataPath "$fixture/DerivedData" \
    -clonedSourcePackagesDirPath "$fixture/SourcePackages" \
    -skipPackagePluginValidation \
    ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
    "${test_args[@]}" "$action"

app="$fixture/DerivedData/Build/Products/Debug-iphonesimulator/RiveBindingExample.app"
resource="$app/BindingExampleAssets_BindingExampleAssets.bundle/rating_animation_all.riv"
test -d "$app"
test -f "$resource"
cmp "$resource" "$repo/Examples/iOS/BindingExampleAssets/Sources/BindingExampleAssets/Resources/rating_animation_all.riv"
test ! -f "$app/rating_animation_all.riv"
notice="$(dirname "$resource")/LICENSE.RiveExample"
test -f "$notice"
cmp "$notice" "$repo/Examples/iOS/BindingExampleAssets/Sources/BindingExampleAssets/Resources/LICENSE.RiveExample"
echo "iOS example app and isolated asset package: PASS"

