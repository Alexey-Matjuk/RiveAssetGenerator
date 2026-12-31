import BindingExampleAssets
import Observation
import RiveAssetRuntime
import SwiftUI

struct SwiftUIExampleView: View {
    let worker: Worker
    @State private var rating: Float = 2
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("SwiftUI binding")
                    .font(.title2.bold())

                Text("Tap a star in the animation or move the slider below. Both controls update the same value.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                RiveAssetView(
                    RiveAssets.ratingAnimationAll.simple.stateMachine1
                        .viewModel(\.ratingAnimation)
                        .bind(\.numberStar, to: $rating),
                    worker: .custom(worker),
                    onError: { error = $0.localizedDescription }
                )
                .resizable()
                .scaledToFit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Interactive Rive rating")
                .accessibilityIdentifier("swiftui.rive")

                Text("Rating: \(rating, specifier: "%.0f") / 5")
                    .font(.title3.monospacedDigit())
                    .accessibilityIdentifier("swiftui.rating")

                Slider(value: $rating, in: 0...5, step: 1) {
                    Text("Rating")
                }
                .accessibilityIdentifier("swiftui.slider")

                Button("Reset to 2") { rating = 2 }

                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .padding(24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
    }
}

@MainActor
@Observable
private final class ObservableRatingModel {
    var rating: Float = 2
}

struct SwiftUIObservationExampleView: View {
    let worker: Worker
    @State private var model = ObservableRatingModel()
    @State private var error: String?

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 24) {
                Text("SwiftUI + Observation")
                    .font(.title2.bold())

                Text("Tap a star in the animation or move the slider below. Both controls update the same observable model.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                RiveAssetView(
                    RiveAssets.ratingAnimationAll.simple.stateMachine1
                        .viewModel(\.ratingAnimation)
                        .bind(\.numberStar, to: model, at: \.rating),
                    worker: .custom(worker),
                    onError: { error = $0.localizedDescription }
                )
                .resizable()
                .scaledToFit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Interactive Rive rating")
                .accessibilityIdentifier("observation.rive")

                Text("Rating: \(model.rating, specifier: "%.0f") / 5")
                    .font(.title3.monospacedDigit())
                    .accessibilityIdentifier("observation.rating")

                Slider(value: $model.rating, in: 0...5, step: 1) {
                    Text("Rating")
                }
                .accessibilityIdentifier("observation.slider")

                Button("Reset to 2") { model.rating = 2 }

                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .padding(24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
    }
}



/// UI-test-only probe for the public image-like layout API. A deliberately
/// failing Worker verifies sizing and placeholder state without needing Metal.
private enum LayoutProbeError: Error { case expected }
private struct LayoutMeasurement<Content: View>: View {
    let name: String
    let content: Content
    @State private var measured: CGSize = .zero

    init(_ name: String, @ViewBuilder content: () -> Content) {
        self.name = name; self.content = content()
    }

    var body: some View {
        VStack(spacing: 4) {
            content
                .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0 }
                // Accessibility measures the clipped viewport, not an
                // overflowing scaled-to-fill child.
                .overlay {
                    Rectangle().strokeBorder(SwiftUI.Color.secondary, lineWidth: 1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Layout viewport \(name)")
                        .accessibilityIdentifier("layout.\(name).view")
                }
            Text("\(Int(measured.width.rounded()))x\(Int(measured.height.rounded()))")
                .accessibilityIdentifier("layout.\(name)")
        }
    }
}

struct LayoutProbeView: View {
    private var animation: RiveAssetView {
        RiveAssetView(RiveAssets.ratingAnimationAll.simple,
                      worker: .custom { throw LayoutProbeError.expected })
            .placeholder { Color.gray }
            .onFailure { _ in }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                LayoutMeasurement("plain") { SwiftUI.Color.gray.frame(width: 120, height: 60) }
                LayoutMeasurement("natural") { animation }
                LayoutMeasurement("width") {
                    animation.resizable().scaledToFit().frame(width: 120)
                }
                LayoutMeasurement("height") {
                    animation.resizable().scaledToFit().frame(height: 60)
                }
                LayoutMeasurement("both") {
                    animation.resizable().frame(width: 120, height: 90)
                }
                LayoutMeasurement("fill") {
                    animation.resizable().scaledToFill().frame(width: 120, height: 90).clipped()
                }
                UIKitIntrinsicSizeProbe()
            }
        }
    }
}

/// Exercise the native UIKit binding view without a renderer, in the layout-only screen.
@MainActor
private struct UIKitIntrinsicSizeProbe: View {
    var body: some View {
        let animation = RiveAssetUIView(
            RiveAssets.ratingAnimationAll.simple.stateMachine1
                .viewModel(\.ratingAnimation)
                .bind(\.numberStar, to: Binding.constant(Float(2))),
            worker: .custom { throw LayoutProbeError.expected }
        )
        let size = animation.intrinsicContentSize
        Text(verbatim: "\(size.width)x\(size.height)")
            .accessibilityIdentifier("layout.uikitIntrinsic")
    }
}
