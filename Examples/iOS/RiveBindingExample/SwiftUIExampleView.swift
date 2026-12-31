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
                .aspectRatio(RiveAssets.ratingAnimationAll.simple.size, contentMode: .fit)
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
                .aspectRatio(RiveAssets.ratingAnimationAll.simple.size, contentMode: .fit)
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

