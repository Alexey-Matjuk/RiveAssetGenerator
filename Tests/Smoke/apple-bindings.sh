#!/usr/bin/env bash
# Test emitted source against the actual pinned Apple SDK, not a hand-written
# fake SDK. No Metal device is needed for the channel/resource tests.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
test "$(uname -s)" = Darwin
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
printf '{"includeMetadata":true}\n' > RiveCatalog.json
# Derive a test-only fixture where two artboards in one file have different
# authored primary models. Keep the metadata fixture's original shape intact.
python3 - "$repo/gradle-plugin/smoke/fixture.py" <<'PYTHON'
import runpy, sys
from pathlib import Path
script = sys.argv[1]
sys.argv = [script, "chest.riv", "--bindings"]
functions = runpy.run_path(script)
artboard = functions["artboard"]
path = Path("chest.riv")
data = path.read_bytes()
old = artboard("Other", 640, 360)
new = artboard("Other", 640, 360, model=1)
assert data.count(old) == 1
path.write_bytes(data.replace(old, new))
PYTHON
cp chest.riv second.riv
python3 "$repo/gradle-plugin/smoke/fixture.py" unbound.riv
"$cli" --format swift --config RiveCatalog.json --output Generated.swift chest.riv second.riv unbound.riv

# Compile the native SDK integration at its existing iOS 14 floor, then
# compile a second application module using the public iOS 17 observation API.
sim_sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
target="$(uname -m)-apple-ios14.0-simulator"
sim_frameworks="$sdk/ios-arm64_x86_64-simulator"
swiftc_sim=(xcrun swiftc -swift-version 6 -target "$target" -sdk "$sim_sdk"
           -F "$sim_frameworks" -module-cache-path "$fixture/modulecache-sim")
"${swiftc_sim[@]}" -emit-module -parse-as-library -module-name AssetTypes \
    -emit-module-path "$fixture/AssetTypes.swiftmodule" Generated.swift
cat > Caller.swift <<'SWIFT'
import Foundation
import Observation
import SwiftUI
import RiveRuntime
import AssetTypes
import UIKit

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
                    .bind(\.mode, to: Binding.constant(.dark)),
                worker: worker
            )
            RiveAssetView(
                RiveAssets.chest.other.otherMachine
                    .viewModel(\.details)
                    .bind(\.label, to: Binding.constant("Other")),
                worker: worker
            )
            RiveAssetView(RiveAssets.unbound.panel, worker: worker)
            Slider(value: $progress, in: 0...1)
        }
    }
}

@available(iOS 17, *)
@MainActor
func observableDemo(model: AppModel, worker: Worker) -> some View {
    RiveAssetView(
        RiveAssets.chest.viewModel(\.chest).bind(\.progress, to: model, at: \.progress),
        worker: worker
    )
}

// A UIKit caller does not need a session or automatic UIKit observation tracking.
// Plain playback must still compile at iOS 14.
@MainActor
func uiKitPlayback(worker: Worker) -> UIView {
    let view = RiveAssetUIView(RiveAssets.chest.panel.main, worker: worker)
    view.isPaused = true
    view.frameRate = .fps(30)
    view.configure(RiveAssets.second, worker: worker)
    return view
}

@available(iOS 17, *)
@MainActor
func uiKitBinding(model: AppModel, worker: Worker) -> UIView {
    let configuration = RiveAssets.chest.panel.main
        .viewModel(\.chest, instance: \.closed)
        .bind(\.progress, to: model, at: \.progress)
    let view = RiveAssetUIView(configuration, worker: worker)
    model.progress = 0.75
    view.configure(configuration, worker: worker)
    return view
}
SWIFT
"${swiftc_sim[@]}" -disable-sandbox -I "$fixture" -typecheck Caller.swift

# Explicit wrong-owner property paths and incorrect value types must fail
# typechecking, rather than silently writing a string-named property.
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
@MainActor func wrongOwner() {
    let first = \RiveAssets.ChestAsset.Model0Properties.progress
    _ = RiveAssets.second.viewModel(\.chest).bind(first, to: Binding.constant(Float(0.5)))
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-owner.log 2>&1; then
    echo "Incorrect owner compiled"; exit 1
fi
grep -E 'cannot convert|conflicting arguments|requires the types' wrong-owner.log
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
@MainActor func wrongBoardModel() {
    _ = RiveAssets.chest.other.otherMachine.viewModel(\.chest)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-board-model.log 2>&1; then
    echo "Wrong same-file board/model pair compiled"; exit 1
fi
grep -E 'has no member|could not be inferred|cannot convert|requires the types' wrong-board-model.log
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
@MainActor func noAuthoredModel() {
    _ = RiveAssets.unbound.panel.viewModel(\.chest)
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > no-model.log 2>&1; then
    echo "Unbound artboard falsely offered a typed model"; exit 1
fi
grep 'has no member' no-model.log
cat > Incorrect.swift <<'SWIFT'
import SwiftUI
import AssetTypes
@MainActor func wrongType() {
    _ = RiveAssets.chest.viewModel(\.chest).bind(\.progress, to: Binding.constant("bad"))
}
SWIFT
if "${swiftc_sim[@]}" -I "$fixture" -typecheck Incorrect.swift > wrong-value.log 2>&1; then
    echo "Incorrect binding value type compiled"; exit 1
fi
grep -E 'cannot convert|conflicting arguments|requires the types|no exact matches' wrong-value.log

# Run deterministic fake-port synchronization tests using the emitted
# implementation linked with the real SDK. They need no actual GPU.
mac_frameworks="$sdk/macos-arm64_x86_64"
xcrun swiftc -disable-sandbox -swift-version 6 -parse-as-library \
    -target "$(uname -m)-apple-macos14.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -F "$mac_frameworks" -framework RiveRuntime -Xlinker -rpath -Xlinker "$mac_frameworks" \
    -module-cache-path "$fixture/modulecache-mac" Generated.swift \
    "$repo/Tests/Smoke/apple-binding-channel.swift" -o binding-tests
./binding-tests

# Two independent SwiftPM resource targets export the same generated symbol
# and each resolves its own bundle even if the application has a same-named file.
mkdir -p Package/Sources/{ChestAssets,OtherAssets,Host}
ln -s "$sdk" Package/RiveRuntime.xcframework
cp chest.riv Package/Sources/ChestAssets/chest.riv
python3 "$repo/gradle-plugin/smoke/fixture.py" Package/Sources/OtherAssets/chest.riv 401
cp chest.riv Package/Sources/Host/chest.riv
for module in ChestAssets OtherAssets; do
    "$cli" --format swift --swift-bundle module --config RiveCatalog.json \
        --output "Package/Sources/$module/Generated.swift" "Package/Sources/$module/chest.riv"
    cat > "Package/Sources/$module/BundleProbe.swift" <<'SWIFT'
import Foundation
import RiveRuntime
public func generatedResourceURL() throws -> URL {
    let source = try RiveAssets.chest.selection.source()
    guard case .local(let name, let bundle) = source,
          let url = bundle?.url(forResource: name, withExtension: "riv") else { fatalError("not local") }
    return url
}
SWIFT
done
cat > Package/Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AppleBindingProbe", platforms: [.macOS("13.1")], targets: [
    .binaryTarget(name: "RiveRuntime", path: "RiveRuntime.xcframework"),
    .target(name: "ChestAssets", dependencies: ["RiveRuntime"], resources: [.copy("chest.riv")]),
    .target(name: "OtherAssets", dependencies: ["RiveRuntime"], resources: [.copy("chest.riv")]),
    .executableTarget(name: "Host", dependencies: ["ChestAssets", "OtherAssets", "RiveRuntime"], resources: [.copy("chest.riv")])
])
SWIFT
cat > Package/Sources/Host/main.swift <<'SWIFT'
import Foundation
import SwiftUI
import RiveRuntime
import ChestAssets
import OtherAssets

@MainActor
func views(worker: Worker) -> some View {
    VStack {
        ChestAssets.RiveAssetView(
            ChestAssets.RiveAssets.chest.panel.main
                .viewModel(\.chest, instance: \.closed)
                .bind(\.progress, to: Binding.constant(Float(0.5)))
                .bind(\.child.label, to: Binding.constant("Hi"))
                .bind(\.mode, to: Binding.constant(.light)),
            worker: worker
        )
        OtherAssets.RiveAssetView(OtherAssets.RiveAssets.chest, worker: worker)
    }
}

let first = try ChestAssets.generatedResourceURL()
let second = try OtherAssets.generatedResourceURL()
let host = Bundle.module.url(forResource: "chest", withExtension: "riv")!
precondition(first != second && first != host && second != host)
precondition(ChestAssets.RiveAssets.chest.size.width == 320)
precondition(OtherAssets.RiveAssets.chest.size.width == 401)
print("Apple typed module resource isolation: PASS")
SWIFT
(
    cd Package
    swift build --disable-sandbox --product Host
    swift run --disable-sandbox --skip-build Host
)
"$repo/Tests/Smoke/apple-platforms.sh" "$sdk" "$fixture/Generated.swift" "$fixture/platforms"
echo "Apple generated binding smoke: PASS"
