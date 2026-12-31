#!/usr/bin/env bash
# Compile the exact generated source and an independent consumer against every
# Apple SDK slice supported by Rive. No device, simulator runtime or GPU needed.
set -euo pipefail
[[ "$(uname -s):$(uname -m)" == Darwin:arm64 ]] || { echo "Apple SDK checks require an Apple Silicon Mac." >&2; exit 1; }
repo="$(cd "$(dirname "$0")/../.." && pwd)"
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
import RiveAssetRuntime
#if RIVE_EXPECT_UIKIT
import UIKit
#endif

// Each shorthand resolves to the same concrete generated scope.
@MainActor func nativePlayback(worker: Worker) async throws {
    _ = try await Rive(.chest, worker: worker)
    _ = try await Rive(.chest.panel, worker: worker)
    _ = try await Rive(.chest.panel.main, worker: worker)
    _ = try await File(source: .local(.chest), worker: worker)
    _ = RiveAssetView(.chest.panel.main)
    _ = RiveAssetView(RiveAssets.chest.panel.main.viewModel(\.chest, instance: \.closed)
        .onTrigger(\.buttonPressed) {})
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

@MainActor
struct BindingView: View {
    @State private var progress: Float = 0.5
    let worker: Worker
    var body: some View {
        VStack {
            RiveAssetView(RiveAssets.chest.panel.main, worker: .custom(worker))
            RiveAssetView(
                RiveAssets.chest.panel.main
                    .viewModel(\.chest, instance: \.closed)
                    .bind(\.progress, to: $progress)
                    .onTrigger(\.buttonPressed) {}
                    .onTrigger(\.child.childFired) {},
                worker: .custom(worker)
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
                  worker: .custom(worker))
}

#if RIVE_EXPECT_UIKIT
@MainActor func nativeView(worker: Worker) -> UIView {
    let placeholder = RiveAssetUIView(.chest.panel.main)
    placeholder.placeholderView = UIView()
    placeholder.onFailure = { _ in }
    placeholder.onDiagnostic = { _ in }
    placeholder.onLoadStateChange = { _ in }
    placeholder.respectReducedMotion = true
    placeholder.frameRate = .range(minimum: 15, maximum: 60, preferred: nil)
    placeholder.semantics = .automatic
    placeholder.fit = .cover(alignment: .center)
    let _: CGSize = placeholder.intrinsicContentSize
    let _: CGSize = RiveAssets.chest.panel.main.size
    _ = placeholder.becomeKeyboardResponder()
    _ = placeholder.resignKeyboardResponder()
    _ = RiveAssetView(.chest.panel.main).semantics(.automatic)
    _ = RiveAssetUIView(.chest.panel.main, worker: .shared)
    _ = RiveAssetUIView(.chest.panel.main, worker: .custom { try await Worker() })
    let view = RiveAssetUIView(RiveAssets.chest.panel.main, worker: .custom(worker))
    view.isPaused = true
    view.frameRate = .fps(30)
    view.configure(RiveAssets.chest)
    return view
}

@available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
@MainActor func nativeBinding(model: Model, worker: Worker) -> UIView {
    let configuration = RiveAssets.chest.viewModel(\.chest)
        .bind(\.progress, to: model, at: \.progress)
    return RiveAssetUIView(configuration, worker: .custom(worker))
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
    if [[ "${RIVE_CI_SWIFT_WARNINGS_AS_ERRORS:-0}" == 1 ]]; then
        args+=(-warnings-as-errors -Xfrontend -warn-long-function-bodies=150 -Xfrontend -warn-long-expression-type-checking=150)
    fi
    if [[ "$uikit" == yes ]]; then
        args+=(-D RIVE_EXPECT_UIKIT)
    fi
    if [[ "$target" == *macabi ]]; then
        args+=(-F "$sdk_path/System/iOSSupport/System/Library/Frameworks"
              -I "$sdk_path/System/iOSSupport/usr/include")
    fi
    "${args[@]}" -parse-as-library -emit-module -module-name RiveAssetCore \
        -emit-module-path "$out/RiveAssetCore.swiftmodule" "$repo"/Sources/RiveAssetCore/*.swift
    "${args[@]}" -I "$out" -parse-as-library -emit-module -module-name RiveAssetRuntime \
        -emit-module-path "$out/RiveAssetRuntime.swiftmodule" "$repo"/Sources/RiveAssetRuntime/*.swift
    "${args[@]}" -I "$out" -parse-as-library -emit-module -module-name AssetTypes \
        -emit-module-path "$out/AssetTypes.swiftmodule" "$generated"
    "${args[@]}" -I "$out" -typecheck "$work/Caller.swift"
    echo "Apple platform typecheck: $label ($target) PASS"
}

# Device slices and the supported Apple build host are arm64.
probe ios-device iphoneos arm64-apple-ios14.0 ios-arm64 yes
probe tvos-device appletvos arm64-apple-tvos16.0 tvos-arm64 yes
probe vision-device xros arm64-apple-xros1.0 xros-arm64 yes

probe ios-simulator-arm64 iphonesimulator arm64-apple-ios14.0-simulator ios-arm64_x86_64-simulator yes
probe macos-arm64 macosx arm64-apple-macos13.1 macos-arm64_x86_64 no
probe tvos-simulator-arm64 appletvsimulator arm64-apple-tvos16.0-simulator tvos-arm64_x86_64-simulator yes
probe vision-simulator-arm64 xrsimulator arm64-apple-xros1.0-simulator xros-arm64_x86_64-simulator yes
probe catalyst-arm64 macosx arm64-apple-ios14.0-macabi ios-arm64_x86_64-maccatalyst yes
echo "Apple SDK platform coverage: PASS"
