import BindingExampleAssets
import Observation
import RiveAssetRuntime
import SwiftUI
import UIKit

/// SwiftUI only hosts the UIKit screen in the example tab bar. The screen itself
/// uses a native RiveAssetUIView, UISlider and UILabel.
struct UIKitExampleScreen: UIViewControllerRepresentable {
    let worker: Worker

    func makeUIViewController(context: Context) -> RatingViewController {
        RatingViewController(worker: worker)
    }

    func updateUIViewController(_ controller: RatingViewController, context: Context) {}
}

@MainActor
@Observable
private final class RatingModel {
    var rating: Float = 2
}

@MainActor
final class RatingViewController: UIViewController {
    private let worker: Worker
    private let model = RatingModel()

    private let ratingLabel = UILabel()
    private let slider = UISlider()
    private let errorLabel = UILabel()

    init(worker: Worker) {
        self.worker = worker
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(worker:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let title = UILabel()
        title.text = "UIKit binding"
        title.font = .preferredFont(forTextStyle: .title2)
        title.textAlignment = .center

        let instructions = UILabel()
        instructions.text = "Tap a star in the animation or move the slider below. Both controls update the same model."
        instructions.textColor = .secondaryLabel
        instructions.font = .preferredFont(forTextStyle: .subheadline)
        instructions.numberOfLines = 0
        instructions.textAlignment = .center

        let animation = RiveAssetUIView(
            RiveAssets.ratingAnimationAll.simple.stateMachine1
                .viewModel(\.ratingAnimation)
                .bind(\.numberStar, to: model, at: \.rating),
            worker: .custom(worker),
            onError: { [weak self] error in self?.errorLabel.text = error.localizedDescription }
        )
        precondition(animation.intrinsicContentSize == RiveAssets.ratingAnimationAll.simple.size)
        animation.isAccessibilityElement = true
        animation.accessibilityLabel = "Interactive Rive rating"
        animation.accessibilityIdentifier = "uikit.rive"

        ratingLabel.font = .monospacedDigitSystemFont(ofSize: 20, weight: .medium)
        ratingLabel.textAlignment = .center
        ratingLabel.accessibilityIdentifier = "uikit.rating"

        slider.minimumValue = 0
        slider.maximumValue = 5
        slider.accessibilityLabel = "Rating"
        slider.accessibilityIdentifier = "uikit.slider"
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        let reset = UIButton(type: .system)
        reset.setTitle("Reset to 2", for: .normal)
        reset.addTarget(self, action: #selector(resetRating), for: .touchUpInside)

        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [
            title, instructions, animation, ratingLabel, slider, reset, errorLabel
        ])
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)

        let artboardSize = RiveAssets.ratingAnimationAll.simple.size
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            animation.heightAnchor.constraint(equalTo: animation.widthAnchor, multiplier: artboardSize.height / artboardSize.width)
        ])

        observeRating()
    }

    @objc private func sliderChanged() {
        model.rating = slider.value.rounded()
        slider.value = model.rating
    }

    @objc private func resetRating() {
        model.rating = 2
    }

    /// Observe the app-owned model to refresh the *native* controls. This is
    /// only presentation code; the Rive adapter owns binding synchronization.
    /// Manual Observation tracking works on iOS 17 without a UIKit Info.plist flag.
    private func observeRating() {
        withObservationTracking {
            let rating = model.rating
            slider.value = rating
            ratingLabel.text = String(format: "Rating: %.0f / 5", rating)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeRating()
            }
        }
    }
}

