#!/usr/bin/env bash
# Build the actual example Xcode project without rebuilding the native generator
# or downloading RiveRuntime again. CI supplies the freshly built executable
# and the checksum-verified official SDK used by apple-bindings.sh.
set -euo pipefail
[[ "$(uname -s):$(uname -m)" == Darwin:arm64 ]] || { echo "Apple SDK checks require an Apple Silicon Mac." >&2; exit 1; }
repo="$(cd "$(dirname "$0")/../.." && pwd)"
: "${RIVE_CI_SMOKE_EXECUTABLE:?Supply the freshly built rive-catalog executable}"
: "${RIVE_APPLE_SDK:?Supply the verified official RiveRuntime.xcframework directory}"
test -x "$RIVE_CI_SMOKE_EXECUTABLE"
test -d "$RIVE_APPLE_SDK"
phase="${RIVE_IOS_EXAMPLE_PHASE:-all}"
case "$phase" in all|build|test) ;; *) echo "Invalid iOS example phase: $phase" >&2; exit 1 ;; esac
if [[ "$phase" == all ]]; then
    fixture="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/rive-ios-example.XXXXXX")"
    trap 'rm -rf "$fixture"' EXIT
else
    fixture="${RIVE_IOS_EXAMPLE_FIXTURE:?Set a dedicated fixture path for split build/test phases}"
fi
if [[ "$phase" != test ]]; then
    if [[ "$phase" == build ]]; then mkdir -- "$fixture"; fi
python3 - "$repo" "$fixture" "$RIVE_CI_SMOKE_EXECUTABLE" "$RIVE_APPLE_SDK" <<'PYTHON'
import json
from pathlib import Path
import platform
import shutil
import sys

repo, fixture, executable, sdk = map(Path, sys.argv[1:])
if (platform.system(), platform.machine()) != ("Darwin", "arm64"):
    raise SystemExit("The iOS example requires an Apple Silicon Mac.")
host = "macos-aarch64"
triple = "arm64-apple-macosx"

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
for module in ("RiveAssetCore", "RiveAssetRuntime"):
    shutil.copytree(repo / "Sources" / module, fixture / "Sources" / module)
(fixture / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "TypeRive", platforms: [.iOS(.v14), .macOS("13.1"), .tvOS(.v16), .visionOS(.v1), .macCatalyst(.v14)],
    products: [.plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
               .library(name: "RiveAssetCore", targets: ["RiveAssetCore"]),
               .library(name: "RiveAssetRuntime", targets: ["RiveAssetRuntime"])],
    dependencies: [.package(path: "./rive-ios")],
    targets: [.binaryTarget(name: "RiveCatalogBinary", path: "RiveCatalog.artifactbundle"),
              .target(name: "RiveAssetCore"),
              .target(name: "RiveAssetRuntime", dependencies: ["RiveAssetCore", .product(name: "RiveRuntime", package: "rive-ios")]),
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
# Only the disposable example package has this intentionally unknown key.
# Check that Xcode surfaces the generator diagnostic without failing the build.
(example / "BindingExampleAssets/RiveCatalog.json").write_text('{"configurationProbe":true}\n')

PYTHON

# Build once, including the UI test bundle, against the simulator SDK.
# Do not start a simulator or run tests in this phase.
xcode_settings=(ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO)
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    source "$repo/tools/ci_swift_timing.sh"
    rive_ci_add_package_timing "$fixture/Package.swift"
    rive_ci_add_package_timing "$fixture/Examples/iOS/BindingExampleAssets/Package.swift"
    project="$fixture/Examples/iOS/RiveBindingExample.xcodeproj"
    xcrun xcodeproj setting set --project "$project" OTHER_SWIFT_FLAGS \
        '$(inherited) -Xfrontend -warn-long-function-bodies=150 -Xfrontend -warn-long-expression-type-checking=150' \
        --target RiveBindingExample
    xcrun xcodeproj setting set --project "$project" OTHER_SWIFT_FLAGS \
        '$(inherited) -Xfrontend -warn-long-function-bodies=300 -Xfrontend -warn-long-expression-type-checking=300' \
        --target RiveBindingExampleUITests
    xcode_settings+=(SWIFT_TREAT_WARNINGS_AS_ERRORS=YES)
fi
xcodebuild \
    -project "$fixture/Examples/iOS/RiveBindingExample.xcodeproj" \
    -scheme RiveBindingExample \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$fixture/DerivedData" \
    -clonedSourcePackagesDirPath "$fixture/SourcePackages" \
    -skipPackagePluginValidation \
    "${xcode_settings[@]}" \
    -parallel-testing-enabled NO build-for-testing 2>&1 | tee "$fixture/xcode-build.log"
if ! sed -E $'s/\033\\[[0-9;]*m//g' "$fixture/xcode-build.log" | grep -F 'warning: Unknown catalog configuration keys: "configurationProbe"'; then
    echo "Missing configuration warning in Xcode build output" >&2; exit 1
fi
echo "Xcode configuration warning: PASS"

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
fi # build or all

if [[ "$phase" == test || ( "$phase" == all && "${RIVE_IOS_EXAMPLE_UI_TEST:-0}" == 1 ) ]]; then
    # Test only the already-built .xctestrun. A CI run asking for UI tests
    # must not silently substitute a compile-only pass.
    runs="$(find "$fixture/DerivedData/Build/Products" -maxdepth 1 -name '*.xctestrun' -type f)"
    [[ -n "$runs" && "$runs" != *$'\n'* ]] || { echo "Expected exactly one built .xctestrun" >&2; exit 1; }
    python3 "$repo/tools/verify_ios_test_capture.py" "$runs"
    device="$(python3 "$repo/tools/select_ios_simulator.py")"
    result="${RIVE_IOS_EXAMPLE_RESULT_BUNDLE:-$fixture/BindingExample.xcresult}"
    [[ ! -e "$result" ]] || { echo "Result bundle already exists: $result" >&2; exit 1; }
    echo "Running iOS example UI tests from prebuilt test bundle."
    status=0
    xcodebuild -xctestrun "$runs" -destination "platform=iOS Simulator,id=$device" \
        -resultBundlePath "$result" -parallel-testing-enabled NO test-without-building || status=$?
    # Preserve the actual result tree even when a UI test fails; the original
    # xcodebuild failure stays fatal and successful runs must pass the gate.
    if [[ -d "$result" ]]; then
        xcrun xcresulttool get test-results tests --path "$result" > "$fixture/ui-test-results.json" || {
            echo "Could not extract the UI test result tree" >&2
            [[ "$status" != 0 ]] || exit 1
        }
    fi
    [[ "$status" == 0 ]] || exit "$status"
    python3 "$repo/tools/check_swift_test_results.py" --xcresult "$fixture/ui-test-results.json" \
        testSwiftUIBinding testSwiftUIObservationBinding testUIKitObservationBinding testImageLikeSizingWithoutMetal
    echo "iOS example UI cases: PASS"
fi
