#!/usr/bin/env bash
# Test emitted source against the actual pinned Apple SDK, not a hand-written
# fake SDK. No Metal device is needed for the channel/resource tests.
set -euo pipefail
[[ "$(uname -s):$(uname -m)" == Darwin:arm64 ]] || { echo "Apple SDK checks require an Apple Silicon Mac." >&2; exit 1; }
repo="$(cd "$(dirname "$0")/../.." && pwd)"
cli="${RIVE_CI_SMOKE_EXECUTABLE:?Supply the built rive-catalog executable}"
test -x "$cli"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
sdk="${RIVE_APPLE_SDK:-}"
if [[ -z "$sdk" ]]; then
    sdk_root="${RIVE_APPLE_SDK_DOWNLOAD_DIR:-$fixture/sdk}"
    mkdir -p "$sdk_root"
    zip="$sdk_root/sdk.zip"
    version=6.32.1
    checksum=bd51b039e8376f8398e1e86eb4ac1dbfe640e481132fef62013af9862c72e9e3
    curl --fail --location --silent --show-error --retry 2 --output "$zip" \
        "https://github.com/rive-app/rive-ios/releases/download/$version/RiveRuntime.xcframework.zip"
    printf '%s  %s\n' "$checksum" "$zip" | shasum -a 256 -c -
    ditto -x -k "$zip" "$sdk_root"
    sdk="$sdk_root/RiveRuntime.xcframework"
fi
test -d "$sdk/ios-arm64_x86_64-simulator/RiveRuntime.framework"
test -d "$sdk/macos-arm64_x86_64/RiveRuntime.framework"

cd "$fixture"
# Derive a test-only fixture where two artboards in one file have different
# authored primary models. Keep the metadata fixture's original shape intact.
python3 - "$repo/gradle-plugin/smoke/fixture.py" <<'PYTHON'
import runpy, sys
from pathlib import Path
script = sys.argv[1]
sys.argv = [script, "chest.riv", "--bindings"]
functions = runpy.run_path(script)
artboard = functions["artboard"]
row = functions["row"]; string = functions["string"]
path = Path("chest.riv")
data = path.read_bytes()
old = artboard("Other", 640, 360)
new = artboard("Other", 640, 360, model=1)
assert data.count(old) == 1
data = data.replace(old, new)
for kind, property_name, trigger_name in [(431, "Progress", "Button Pressed"), (443, "Label", "Child Fired")]:
    property_row = row(kind, [(557, string(property_name))])
    assert data.count(property_row) == 1
    data = data.replace(property_row, property_row + row(502, [(557, string(trigger_name))]))
path.write_bytes(data)
PYTHON
cp chest.riv second.riv
python3 "$repo/gradle-plugin/smoke/fixture.py" unbound.riv
"$cli" --format swift --output Generated.swift chest.riv second.riv unbound.riv

# Compile the native SDK integration at its existing iOS 14 floor, then
# compile a second application module using the public iOS 17 observation API.
sim_sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
target="$(uname -m)-apple-ios14.0-simulator"
sim_frameworks="$sdk/ios-arm64_x86_64-simulator"
swiftc_sim=(xcrun swiftc -swift-version 6 -target "$target" -sdk "$sim_sdk"
           -F "$sim_frameworks" -module-cache-path "$fixture/modulecache-sim")
# Positive builds must be clean; do not promote warnings in expected compiler
# rejection fixtures, which must still fail for their original diagnostic.
swiftc_positive=("${swiftc_sim[@]}")
if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
    swiftc_positive+=(-warnings-as-errors -Xfrontend -warn-long-function-bodies=150 -Xfrontend -warn-long-expression-type-checking=150)
fi
"${swiftc_positive[@]}" -emit-module -parse-as-library -module-name RiveAssetCore \
    -emit-module-path "$fixture/RiveAssetCore.swiftmodule" "$repo"/Sources/RiveAssetCore/*.swift
"${swiftc_positive[@]}" -I "$fixture" -emit-module -parse-as-library -module-name RiveAssetRuntime \
    -emit-module-path "$fixture/RiveAssetRuntime.swiftmodule" "$repo"/Sources/RiveAssetRuntime/*.swift
"${swiftc_positive[@]}" -I "$fixture" -emit-module -parse-as-library -module-name AssetTypes \
    -emit-module-path "$fixture/AssetTypes.swiftmodule" Generated.swift
cat > Caller.swift <<'SWIFT'
import Foundation
import Observation
import SwiftUI
import RiveRuntime
import AssetTypes
import RiveAssetRuntime
import UIKit

// Each shorthand resolves to the same concrete generated scope.
@MainActor func nativePlayback(worker: Worker) async throws {
    _ = try await Rive(.chest, worker: worker)
    _ = try await Rive(.chest.panel, worker: worker)
    _ = try await Rive(.chest.panel.main, worker: worker)
    _ = try await File(source: .local(.chest), worker: worker)
    _ = RiveAssetView(.chest.panel.main)
    _ = RiveAssetView(RiveAssets.chest.panel.main.viewModel(\.chest, instance: \.closed)
        .onTrigger(\.buttonPressed) {}.onTrigger(\.child.childFired) {})
    _ = RiveAssetView(.chest.panel.main, worker: .shared)
    _ = RiveAssetView(.chest.panel.main, worker: .custom(worker))
    _ = RiveAssetView(.chest.panel.main, worker: .custom { try await Worker() })
    _ = RiveAssetView(.chest.panel.main)
        .resizable().fit(.cover(alignment: .center))
        .backgroundColor(.init(red: 0, green: 0, blue: 0, alpha: 0))
        .frameRate(.range(minimum: 15, maximum: 60, preferred: nil))
        .paused(false).respectReducedMotion()
        .keyboardFocused(true, onResult: { _, _ in })
        .placeholder { ProgressView() }
        .onFailure { _ in }.onDiagnostic { _ in }.onLoadStateChange { _ in }
        .scaledToFit().frame(width: 150)
        .riveFrameRate(.fps(24)).rivePaused().riveRespectReducedMotion()

    let path = RiveAssets.chest.panel.main
    let _: String? = path.artboardName
    let _: String? = path.stateMachineName
    let _: String = path.resourceName
    let _: CGFloat = path.size.width
}

@available(iOS 17, *)
@Observable
final class AppModel { var progress = 0.5 }

@MainActor
struct Demo: View {
    @State private var progress = 0.5
    let worker: Worker

    var body: some View {
        VStack {
            RiveAssetView(
                RiveAssets.chest.panel.main
                    .viewModel(\.chest, instance: \.closed)
                    .bind(\.progress, to: $progress)
                    .bind(\.child.label, to: Binding.constant("Label"))
                    .bind(\.mode, to: Binding.constant(.dark))
                    .onTrigger(\.buttonPressed) { print("pressed") }
                    .onTrigger(\.child.childFired) { print("child") },
                worker: .custom(worker)
            )
            RiveAssetView(
                RiveAssets.chest.other.otherMachine
                    .viewModel(\.details)
                    .bind(\.label, to: Binding.constant("Other")),
                worker: .custom(worker)
            )
            RiveAssetView(RiveAssets.unbound.panel, worker: .custom(worker))
            Slider(value: $progress, in: 0...1)
        }
    }
}

@available(iOS 17, *)
@MainActor
func observableDemo(model: AppModel, worker: Worker) -> some View {
    RiveAssetView(
        RiveAssets.chest.viewModel(\.chest).bind(\.progress, to: model, at: \.progress),
        worker: .custom(worker)
    )
}

// A UIKit caller does not need a session or automatic UIKit observation tracking.
// Plain playback must still compile at iOS 14.
@MainActor
func uiKitPlayback(worker: Worker) -> UIView {
    _ = RiveAssetUIView(.chest.panel.main)
    _ = RiveAssetUIView(.chest.panel.main, worker: .shared)
    _ = RiveAssetUIView(.chest.panel.main, worker: .custom { try await Worker() })
    let view = RiveAssetUIView(RiveAssets.chest.panel.main, worker: .custom(worker))
    view.isPaused = true
    view.frameRate = .fps(30)
    view.configure(RiveAssets.second)
    return view
}

@available(iOS 17, *)
@MainActor
func uiKitBinding(model: AppModel, worker: Worker) -> UIView {
    let configuration = RiveAssets.chest.panel.main
        .viewModel(\.chest, instance: \.closed)
        .bind(\.progress, to: model, at: \.progress)
    let view = RiveAssetUIView(configuration, worker: .custom(worker))
    model.progress = 0.75
    view.configure(configuration)
    return view
}
SWIFT
echo "Checking valid generated selections, SwiftUI bindings, UIKit playback and Observation API"
"${swiftc_positive[@]}" -disable-sandbox -I "$fixture" -typecheck Caller.swift
echo "Positive compiler checks PASS - valid generated selections and Apple API usage typecheck"

# Explicit wrong-owner property paths and incorrect value types must fail
# typechecking, rather than silently writing a string-named property.
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsPropertyKeyFromDifferentAsset() {
    let first = \RiveAssets.ChestAsset.Model0Properties.progress
    _ = RiveAssets.second.viewModel(\.chest).bind(first, to: Binding.constant(Float(0.5)))
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-owner.log 2>&1; then
    echo "FAIL [wrong-owner]: Binding a property key owned by another asset unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|conflicting arguments|requires the types' wrong-owner.log; then
    cat wrong-owner.log; echo "FAIL [wrong-owner]: Binding a property key owned by another asset was rejected for an unexpected reason (see wrong-owner.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-owner PASS - Binding a property key owned by another asset"
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsViewModelFromDifferentArtboard() {
    _ = RiveAssets.chest.other.otherMachine.viewModel(\.chest)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-board-model.log 2>&1; then
    echo "FAIL [wrong-board-model]: Selecting a ViewModel owned by another artboard in the same file unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'has no member|could not be inferred|cannot convert|requires the types' wrong-board-model.log; then
    cat wrong-board-model.log; echo "FAIL [wrong-board-model]: Selecting a ViewModel owned by another artboard in the same file was rejected for an unexpected reason (see wrong-board-model.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-board-model PASS - Selecting a ViewModel owned by another artboard in the same file"
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsViewModelOnUnboundArtboard() {
    _ = RiveAssets.unbound.panel.viewModel(\.chest)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > no-model.log 2>&1; then
    echo "FAIL [no-model]: Selecting a ViewModel on an artboard without an authored model unexpectedly compiled" >&2; exit 1
fi
if ! grep -q 'has no member' no-model.log; then
    cat no-model.log; echo "FAIL [no-model]: Selecting a ViewModel on an artboard without an authored model was rejected for an unexpected reason (see no-model.log)" >&2; exit 1
fi
echo "Expected compiler rejection: no-model PASS - Selecting a ViewModel on an artboard without an authored model"
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsBindingStringToFloatProperty() {
    _ = RiveAssets.chest.viewModel(\.chest).bind(\.progress, to: Binding.constant("bad"))
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-value.log 2>&1; then
    echo "FAIL [wrong-value]: Binding a String to a Float property unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|conflicting arguments|requires the types|no exact matches' wrong-value.log; then
    cat wrong-value.log; echo "FAIL [wrong-value]: Binding a String to a Float property was rejected for an unexpected reason (see wrong-value.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-value PASS - Binding a String to a Float property"

# The iOS 17 Observation overload used by UIKit must enforce the same value
# and asset-owner contracts as the SwiftUI Binding overload.
cat > Incorrect.swift <<'SWIFT'
import Observation
import UIKit
import AssetTypes
import RiveAssetRuntime
@available(iOS 17, *)
@Observable
final class InvalidProgressModel { var progress = "bad" }

@available(iOS 17, *)
@MainActor func rejectsObservationStringToFloatProperty(model: InvalidProgressModel) -> UIView {
    let configuration = RiveAssets.chest.viewModel(\.chest)
        .bind(\.progress, to: model, at: \.progress)
    return RiveAssetUIView(configuration)
}
SWIFT
if "${swiftc_sim[@]}" -disable-sandbox -I "$fixture" -typecheck Incorrect.swift > observation-wrong-value.log 2>&1; then
    echo "FAIL [observation-wrong-value]: Binding an observable String to a Float property unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|conflicting arguments|requires the types|no exact matches' observation-wrong-value.log; then
    cat observation-wrong-value.log; echo "FAIL [observation-wrong-value]: Binding an observable String to a Float property was rejected for an unexpected reason (see observation-wrong-value.log)" >&2; exit 1
fi
echo "Expected compiler rejection: observation-wrong-value PASS - Binding an observable String to a Float property"
cat > Incorrect.swift <<'SWIFT'
import Observation
import UIKit
import AssetTypes
import RiveAssetRuntime
@available(iOS 17, *)
@Observable
final class ValidProgressModel { var progress: Float = 0.5 }

@available(iOS 17, *)
@MainActor func rejectsObservationPropertyKeyFromDifferentAsset(model: ValidProgressModel) -> UIView {
    let first = \RiveAssets.ChestAsset.Model0Properties.progress
    let configuration = RiveAssets.second.viewModel(\.chest)
        .bind(first, to: model, at: \.progress)
    return RiveAssetUIView(configuration)
}
SWIFT
if "${swiftc_sim[@]}" -disable-sandbox -I "$fixture" -typecheck Incorrect.swift > observation-wrong-owner.log 2>&1; then
    echo "FAIL [observation-wrong-owner]: Binding an observable model through a property key owned by another asset unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|conflicting arguments|requires the types|no exact matches' observation-wrong-owner.log; then
    cat observation-wrong-owner.log; echo "FAIL [observation-wrong-owner]: Binding an observable model through a property key owned by another asset was rejected for an unexpected reason (see observation-wrong-owner.log)" >&2; exit 1
fi
echo "Expected compiler rejection: observation-wrong-owner PASS - Binding an observable model through a property key owned by another asset"

# A selected machine must belong to that exact board, and explicit file
# loading accepts only file paths, not artboards or machines.
cat > Incorrect.swift <<'SWIFT'
import RiveRuntime
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsStateMachineFromDifferentArtboard(worker: Worker) async throws {
    _ = try await Rive(.chest.panel.otherMachine, worker: worker)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-machine.log 2>&1; then
    echo "FAIL [wrong-machine]: Selecting a state machine owned by another artboard unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'no member|cannot infer|could not be inferred|no exact matches' wrong-machine.log; then
    cat wrong-machine.log; echo "FAIL [wrong-machine]: Selecting a state machine owned by another artboard was rejected for an unexpected reason (see wrong-machine.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-machine PASS - Selecting a state machine owned by another artboard"
cat > Incorrect.swift <<'SWIFT'
import RiveRuntime
import AssetTypes
import RiveAssetRuntime
@MainActor func rejectsArtboardAsFileSource(worker: Worker) async throws {
    _ = try await File(source: .local(.chest.panel), worker: worker)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-file.log 2>&1; then
    echo "FAIL [wrong-file]: Using an artboard selection as a file source unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'requires that|conform|cannot infer|could not be inferred|no exact matches' wrong-file.log; then
    cat wrong-file.log; echo "FAIL [wrong-file]: Using an artboard selection as a file source was rejected for an unexpected reason (see wrong-file.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-file PASS - Using an artboard selection as a file source"

cat > Incorrect.swift <<'SWIFT'
import RiveAssetRuntime
import AssetTypes
@MainActor func rejectsValuePropertyAsTrigger() {
    _ = RiveAssets.chest.viewModel(\.chest).onTrigger(\.progress) {}
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-trigger.log 2>&1; then
    echo "FAIL [wrong-trigger]: Registering a Trigger observer for a value property unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|no exact matches|cannot infer' wrong-trigger.log; then
    cat wrong-trigger.log; echo "FAIL [wrong-trigger]: Registering a Trigger observer for a value property was rejected for an unexpected reason (see wrong-trigger.log)" >&2; exit 1
fi
echo "Expected compiler rejection: wrong-trigger PASS - Registering a Trigger observer for a value property"
cat > Incorrect.swift <<'SWIFT'
import RiveAssetRuntime
import AssetTypes
import SwiftUI
@MainActor func rejectsPersistentBindingToTrigger() {
    _ = RiveAssets.chest.viewModel(\.chest).bind(\.buttonPressed, to: Binding.constant(true))
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > trigger-binding.log 2>&1; then
    echo "FAIL [trigger-binding]: Binding a persistent value to a Trigger property unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|no exact matches|cannot infer' trigger-binding.log; then
    cat trigger-binding.log; echo "FAIL [trigger-binding]: Binding a persistent value to a Trigger property was rejected for an unexpected reason (see trigger-binding.log)" >&2; exit 1
fi
echo "Expected compiler rejection: trigger-binding PASS - Binding a persistent value to a Trigger property"
cat > Incorrect.swift <<'SWIFT'
import RiveAssetRuntime
import AssetTypes
@MainActor func rejectsTriggerKeyFromDifferentAsset() {
    let key = \RiveAssets.ChestAsset.Model0Properties.buttonPressed
    _ = RiveAssets.second.viewModel(\.chest).onTrigger(key) {}
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > trigger-owner.log 2>&1; then
    echo "FAIL [trigger-owner]: Registering a Trigger key owned by another asset unexpectedly compiled" >&2; exit 1
fi
if ! grep -q -E 'cannot convert|no exact matches|cannot infer' trigger-owner.log; then
    cat trigger-owner.log; echo "FAIL [trigger-owner]: Registering a Trigger key owned by another asset was rejected for an unexpected reason (see trigger-owner.log)" >&2; exit 1
fi
echo "Expected compiler rejection: trigger-owner PASS - Registering a Trigger key owned by another asset"

# Compile the real Apple runtime source and generated consumer modules together
# with the verified SDK. Run the behavior assertions as Swift Testing cases:
# deterministic binding channels, real authored Trigger, and bundle isolation.
# The independent compiler probes above still test the iOS 14 API floor.
mkdir -p Package/Sources/{ChestAssets,OtherAssets,Host}
mkdir -p Package/Tests/{BindingChannelTests,BundleIsolationTests}
ln -s "$sdk" Package/RiveRuntime.xcframework
# The source-backed validation has the pinned runtime fixture; require it for
# native Trigger coverage instead of silently passing without running that case.
trigger_fixture="${RIVE_APPLE_TRIGGER_FIXTURE:-$repo/Sources/RiveRuntimeC/Runtime/tests/unit_tests/assets/data_binding_test_triggers.riv}"
test -f "$trigger_fixture"
cp "$trigger_fixture" Package/Tests/BindingChannelTests/data_binding_test_triggers.riv
cp "$repo/Tests/Smoke/apple-binding-channel.swift" Package/Tests/BindingChannelTests/BindingChannelTests.swift
cp "$repo/Tests/Smoke/apple-trigger-native.swift" Package/Tests/BindingChannelTests/NativeTriggerTests.swift
cp -R "$repo/Sources/RiveAssetCore" "$repo/Sources/RiveAssetRuntime" Package/Sources/
cp chest.riv Package/Sources/ChestAssets/chest.riv
python3 "$repo/gradle-plugin/smoke/fixture.py" Package/Sources/OtherAssets/chest.riv 401
cp chest.riv Package/Sources/Host/chest.riv
for module in ChestAssets OtherAssets; do
    "$cli" --format swift --swift-bundle module \
        --output "Package/Sources/$module/Generated.swift" "Package/Sources/$module/chest.riv"
    cat > "Package/Sources/$module/BundleProbe.swift" <<'SWIFT'
import Foundation
import RiveAssetRuntime
private enum ResourceProbeError: Error { case notLocal }
public func generatedResourceURL() throws -> URL {
    let source = try RiveAssets.chest.selection.source()
    guard case .local(let name, let bundle) = source,
          let url = bundle?.url(forResource: name, withExtension: "riv") else { throw ResourceProbeError.notLocal }
    return url
}
SWIFT
done
cat > Package/Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
// This disposable behavior-test package uses Observation (macOS 14+).
// The library's actual macOS 13.1 API floor is independently typechecked
// by apple-platforms.sh and exercised by the release binary consumer.
let package = Package(name: "AppleBindingProbe", platforms: [.macOS(.v14)], targets: [
    .binaryTarget(name: "RiveRuntime", path: "RiveRuntime.xcframework"),
    .target(name: "RiveAssetCore"),
    .target(name: "RiveAssetRuntime", dependencies: ["RiveAssetCore", "RiveRuntime"]),
    .target(name: "ChestAssets", dependencies: ["RiveAssetRuntime"], resources: [.copy("chest.riv")]),
    .target(name: "OtherAssets", dependencies: ["RiveAssetRuntime"], resources: [.copy("chest.riv")]),
    .executableTarget(name: "Host", dependencies: ["ChestAssets", "OtherAssets", "RiveAssetRuntime"], resources: [.copy("chest.riv")]),
    .testTarget(name: "BindingChannelTests", dependencies: ["RiveAssetCore", "RiveAssetRuntime", "RiveRuntime"],
        resources: [.copy("data_binding_test_triggers.riv")]),
    .testTarget(name: "BundleIsolationTests", dependencies: ["Host", "ChestAssets", "OtherAssets", "RiveAssetRuntime"])
])
SWIFT
cat > Package/Sources/Host/main.swift <<'SWIFT'
import Foundation
import SwiftUI
import RiveRuntime
import ChestAssets
import OtherAssets
import RiveAssetRuntime

@MainActor
func views(worker: Worker) -> some View {
    VStack {
        RiveAssetView(
            ChestAssets.RiveAssets.chest.panel.main
                .viewModel(\.chest, instance: \.closed)
                .bind(\.progress, to: Binding.constant(Float(0.5)))
                .bind(\.child.label, to: Binding.constant("Hi"))
                .bind(\.mode, to: Binding.constant(.light)),
            worker: .custom(worker)
        )
        RiveAssetView(OtherAssets.RiveAssets.chest, worker: .custom(worker))
    }
}

public func hostResourceURL() -> URL? {
    Bundle.module.url(forResource: "chest", withExtension: "riv")
}
print("Apple typed module consumer: launched")

@MainActor func nativeRenderers(worker: Worker) async throws {
    _ = try await Rive(ChestAssets.RiveAssets.chest.panel.main, worker: worker)
    _ = try await Rive(OtherAssets.RiveAssets.chest, worker: worker)
    _ = try await File(source: .local(ChestAssets.RiveAssets.chest), worker: worker)
    _ = try await File(source: .local(OtherAssets.RiveAssets.chest), worker: worker)
}

SWIFT
cat > Package/Tests/BundleIsolationTests/BundleIsolationTests.swift <<'SWIFT'
import Foundation
import Testing
import ChestAssets
import OtherAssets
import Host

@Test
func generatedResourceIsolation() throws {
    try expectSeparateResourceURLs()
    expectSeparateAssetMetadata()
    expectGeneratedPath()
}

private func expectSeparateResourceURLs() throws {
    let first: URL = try ChestAssets.generatedResourceURL()
    let second: URL = try OtherAssets.generatedResourceURL()
    let host: URL = try #require(hostResourceURL())
    #expect(first != second)
    #expect(first != host)
    #expect(second != host)
}

private func expectSeparateAssetMetadata() {
    let firstIdentity = ChestAssets.RiveAssets.chest.selection.identity
    let secondIdentity = OtherAssets.RiveAssets.chest.selection.identity
    let firstWidth: CGFloat = ChestAssets.RiveAssets.chest.size.width
    let secondWidth: CGFloat = OtherAssets.RiveAssets.chest.size.width
    #expect(firstIdentity != secondIdentity)
    #expect(firstWidth == 320)
    #expect(secondWidth == 401)
}

private func expectGeneratedPath() {
    let path = ChestAssets.RiveAssets.chest.panel.main
    let width: CGFloat = path.size.width
    #expect(path.artboardName == "Panel")
    #expect(path.stateMachineName == "Main")
    #expect(path.resourceName == "chest")
    #expect(width == 320)
}
SWIFT
(
    cd Package
    swift_args=(--disable-sandbox)
    if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
        swift_args+=(-Xswiftc -warnings-as-errors -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=150 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=150)
    fi
    swift build "${swift_args[@]}" --product Host
    swift run "${swift_args[@]}" --skip-build Host
    swift test "${swift_args[@]}" --disable-xctest --no-parallel --xunit-output "$fixture/apple-binding-tests.xml"
    python3 "$repo/tools/check_swift_test_results.py" "$fixture/apple-binding-tests.xml" \
        sharedWorkerLifecycle playbackPolicy mountOwnershipAndLoadFailure actualSwiftUILayout \
        typedTriggerSubscriptionLifecycle mountGateInvalidatesABA repeatedBindingRetainsOnlyLatestDestination \
        bindingDestinationAndStaleNativeEvents \
        externalEditWinsInitialization authoredPresetAndDestinationReplacement canceledMountDoesNotPublishPreset \
        observationRearms authoredTriggerAndCallbackLifecycle generatedResourceIsolation
)
"$repo/Tests/Smoke/apple-platforms.sh" "$sdk" "$fixture/Generated.swift" "$fixture/platforms"
echo "Apple generated binding smoke: PASS"
