#!/usr/bin/env bash
# Compile the exact generated source and an independent consumer against every
# Apple SDK slice supported by Rive. No device, simulator runtime or GPU needed.
set -euo pipefail
sdk="${1:?RiveRuntime.xcframework directory}"
generated="${2:?Generated Swift file}"
work="${3:?Isolated working directory}"
test -d "$sdk"
test -f "$generated"
mkdir -p "$work"

cat > "$work/Caller.swift" <<'SWIFT'
import Foundation
import SwiftUI
import Observation
import RiveRuntime
import AssetTypes
#if RIVE_EXPECT_UIKIT
import UIKit
#endif

@MainActor
struct BindingView: View {
    @State private var progress: Float = 0.5
    let worker: Worker
    var body: some View {
        VStack {
            RiveAssetView(RiveAssets.chest.panel.main, worker: worker)
            RiveAssetView(
                RiveAssets.chest.panel.main
                    .viewModel(\.chest, instance: \.closed)
                    .bind(\.progress, to: $progress),
                worker: worker
            )
            Text(String(progress))
        }
    }
}

@available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
@Observable final class Model {
    var progress: Float = 0.5
}

@available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
@MainActor func observableView(model: Model, worker: Worker) -> some View {
    RiveAssetView(RiveAssets.chest.viewModel(\.chest).bind(\.progress, to: model, at: \.progress),
                  worker: worker)
}

#if RIVE_EXPECT_UIKIT
@MainActor func nativeView(worker: Worker) -> UIView {
    let view = RiveAssetUIView(RiveAssets.chest.panel.main, worker: worker)
    view.isPaused = true
    view.frameRate = .fps(30)
    view.configure(RiveAssets.chest, worker: worker)
    return view
}

@available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
@MainActor func nativeBinding(model: Model, worker: Worker) -> UIView {
    let configuration = RiveAssets.chest.viewModel(\.chest)
        .bind(\.progress, to: model, at: \.progress)
    return RiveAssetUIView(configuration, worker: worker)
}
#endif
SWIFT

probe() {
    local label="$1" sdk_name="$2" target="$3" slice="$4" uikit="$5"
    local out="$work/$label"
    mkdir -p "$out"
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
    test -d "$sdk/$slice/RiveRuntime.framework"
    local args=(xcrun swiftc -disable-sandbox -swift-version 6 -target "$target" -sdk "$sdk_path"
                -F "$sdk/$slice" -module-cache-path "$work/modulecache")
    if [[ "$uikit" == yes ]]; then
        args+=(-D RIVE_EXPECT_UIKIT)
    fi
    if [[ "$target" == *macabi ]]; then
        args+=(-F "$sdk_path/System/iOSSupport/System/Library/Frameworks"
              -I "$sdk_path/System/iOSSupport/usr/include")
    fi
    "${args[@]}" -parse-as-library -emit-module -module-name AssetTypes \
        -emit-module-path "$out/AssetTypes.swiftmodule" "$generated"
    "${args[@]}" -I "$out" -typecheck "$work/Caller.swift"
    echo "Apple platform typecheck: $label ($target) PASS"
}

# Device slices are arm64; universal slices use the runner architecture.
# The full manual CI runs on Apple Silicon and Intel, covering both arches.
# To exercise both universal architectures locally, set RIVE_APPLE_ALL_ARCHES=1.
probe ios-device iphoneos arm64-apple-ios14.0 ios-arm64 yes
probe tvos-device appletvos arm64-apple-tvos16.0 tvos-arm64 yes
probe vision-device xros arm64-apple-xros1.0 xros-arm64 yes

arches=("$(uname -m)")
if [[ "${RIVE_APPLE_ALL_ARCHES:-0}" == 1 ]]; then arches=(arm64 x86_64); fi
for arch in "${arches[@]}"; do
    probe "ios-simulator-$arch" iphonesimulator "$arch-apple-ios14.0-simulator" ios-arm64_x86_64-simulator yes
    probe "macos-$arch" macosx "$arch-apple-macos13.1" macos-arm64_x86_64 no
    probe "tvos-simulator-$arch" appletvsimulator "$arch-apple-tvos16.0-simulator" tvos-arm64_x86_64-simulator yes
    probe "vision-simulator-$arch" xrsimulator "$arch-apple-xros1.0-simulator" xros-arm64_x86_64-simulator yes
    probe "catalyst-$arch" macosx "$arch-apple-ios14.0-macabi" ios-arm64_x86_64-maccatalyst yes
done
echo "Apple SDK platform coverage: PASS"
