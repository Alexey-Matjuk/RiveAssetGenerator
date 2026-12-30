import BindingExampleAssets
import RiveRuntime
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
                    worker: worker,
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
