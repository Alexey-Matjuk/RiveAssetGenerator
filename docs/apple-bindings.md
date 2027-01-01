# Apple typed bindings

See the [shared comparison setup](bindings.md) for the asset, binding semantics, supported types and code counts. TypeRive uses one active binding per property; see [repeated bindings and developer warnings](bindings.md#repeated-bindings).

Plain playback and SwiftUI's `Binding` adapter support iOS 14+. The paired Apple snippets below use iOS 17 for their view lifecycle/Observation APIs, but the generated SwiftUI adapter does not require raising the target to iOS 17. Binding directly to an `@Observable` model via a writable reference key path requires iOS 17+. The UIKit adapter uses manual Observation tracking, so that binding does not require UIKit's automatic observation Info.plist opt-in. See [Apple platform support](apple-platform-support.md) for the verified deployment floors on iPadOS, macOS, tvOS, visionOS and Mac Catalyst, and the corresponding Observation floors. These are compile/deployment checks, not rendered-device tests.

## SwiftUI

Generated version (uses an ordinary `@State` binding):
```swift
import SwiftUI
import RiveAssetRuntime

@available(iOS 17, *)
struct GeneratedRating: View {
    let worker: Worker
    @State private var rating: Float = 2.5

    var body: some View {
        VStack {
            RiveAssetView(
                RiveAssets.ratingAnimationAll.simple.stateMachine1
                    .viewModel(\.ratingAnimation)
                    .bind(\.numberStar, to: $rating),
                worker: .custom(worker)
            ).resizable().aspectRatio(2, contentMode: .fit)
            Slider(value: $rating, in: 0...5)
            Text(rating.formatted())
        }
    }
}
```

### Native SDK equivalent

```swift
import Foundation
import SwiftUI
import RiveRuntime

@available(iOS 17, *)
struct NativeRating: View {
    let worker: Worker
    @State private var rating: Float = 2.5
    @State private var instance: ViewModelInstance?
    @State private var rive: Rive?
    @State private var lastValue: Float?
    @State private var revision = 0
    @State private var generation = UUID()
    private let property = NumberProperty(path: "Number_Star")

    var body: some View {
        VStack {
            RiveUIViewRepresentable(rive: rive).aspectRatio(2, contentMode: .fit)
            Slider(value: $rating, in: 0...5)
            Text(rating.formatted())
        }
        .task(id: ObjectIdentifier(worker)) {
            let token = UUID()
            generation = token
            instance = nil
            rive = nil
            do {
                let file = try await RiveRuntime.File(source: .local("rating_animation_all", .main), worker: worker)
                let board = try await file.createArtboard("Simple")
                let vm = try await file.createViewModelInstance(.viewModelDefault(from: .name("Rating Animation")))
                guard current(token) else { return }
                lastValue = nil
                push(to: vm)
                _ = try await vm.value(of: property)
                let machine = try await board.createStateMachine("State Machine 1", binding: vm)
                let prepared = try await Rive(file: file, artboard: board, stateMachine: machine)
                guard current(token) else { return }
                instance = vm
                push(to: vm)
                _ = try await vm.value(of: property)
                guard current(token) else { return }
                push(to: vm)
                let updates = vm.valueStream(of: property)
                rive = prepared
                for try await _ in updates {
                    guard current(token) else { return }
                    let pending = revision
                    push(to: vm)
                    guard pending == revision else { continue }
                    let value = try await vm.value(of: property)
                    guard current(token) else { return }
                    push(to: vm)
                    guard pending == revision else { continue }
                    lastValue = value
                    if rating != value { rating = value }
                }
            } catch {
                if current(token) { print(error) }
            }
        }
        .onChange(of: rating) { _, _ in
            if let instance { push(to: instance) }
        }
        .onDisappear {
            generation = UUID()
            instance = nil
            rive = nil
        }
    }

    private func current(_ token: UUID) -> Bool {
        generation == token && !Task.isCancelled
    }

    private func push(to vm: ViewModelInstance) {
        guard rating != lastValue else { return }
        lastValue = rating
        revision += 1
        vm.setValue(of: property, to: rating)
    }
}
```

The native declaration owns the asynchronous load and stream, keeps the exact instance used for rendering, pushes changes from the SwiftUI state, rereads the current runtime value instead of replaying notification payloads, and invalidates old work when the view disappears or a new worker is selected. The generated path delegates that work to the shared `RiveAssetView`.

### SwiftUI with an Observation model (iOS 17+)

Direct model binding is an alternative to the ordinary SwiftUI Binding shown above, not a requirement for two-way updates. On iOS 17+, use the same `@Observable` `RatingModel` declared in the UIKit shared-controls section below:

```swift
import Observation
import SwiftUI
import RiveAssetRuntime

@available(iOS 17, *)
struct ObservableRating: View {
    let worker: Worker
    @State private var model = RatingModel()

    var body: some View {
        @Bindable var model = model

        VStack {
            RiveAssetView(
                RiveAssets.ratingAnimationAll.simple.stateMachine1
                    .viewModel(\.ratingAnimation)
                    .bind(\.numberStar, to: model, at: \.rating),
                worker: .custom(worker)
            ).resizable().aspectRatio(2, contentMode: .fit)
            Slider(value: $model.rating, in: 0...5)
            Text(model.rating.formatted())
        }
    }
}
```

Here `@State` retains the app-owned observable model. `@Bindable` supplies the native slider's SwiftUI Binding; the generated Rive view receives the model and a writable reference key path directly. Both variants synchronize in both directions, and the default initial source remains the app value. Use the ordinary Binding API when a single SwiftUI value is sufficient (also available on iOS 14+).

A model owned by a parent can instead be injected into both SwiftUI and UIKit views so they observe the same app state. Each Rive view still owns its own runtime binding session and instance unless the app explicitly uses a native SDK sharing arrangement. The direct-model alternative is shown for interoperability, not as a claim of extra bidirectionality or additional line savings in this simple example; the measured SwiftUI pair above is unchanged.

## UIKit

Both alternatives receive the same `@Observable` model instance. A controller can expose a `UISlider` and `UILabel` by updating and observing that model; that ordinary UI wiring is not part of the Rive-specific line count.

### Shared model and native controls (both alternatives)

```swift
import Foundation
import UIKit
import Observation
import RiveAssetRuntime

@available(iOS 17, *)
@Observable final class RatingModel {
    var rating: Float = 3
}

@available(iOS 17, *)
@MainActor final class RatingControls: NSObject {
    let model: RatingModel
    let slider = UISlider()
    let label = UILabel()
    let stack = UIStackView()

    init(model: RatingModel, animation: UIView) {
        self.model = model
        super.init()
        slider.minimumValue = 0
        slider.maximumValue = 5
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        stack.axis = .vertical
        stack.addArrangedSubview(animation)
        stack.addArrangedSubview(slider)
        stack.addArrangedSubview(label)
        animation.heightAnchor.constraint(equalToConstant: 200).isActive = true
        observeRating()
    }

    @objc private func sliderChanged() {
        model.rating = slider.value
    }

    private func observeRating() {
        withObservationTracking {
            let value = model.rating
            slider.value = value
            label.text = String(format: "%.1f / 5", value)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeRating() }
        }
    }
}
```

### Shared screen host (both alternatives)

The controller retains the controls and places their stack. Replace only `makeRatingView` with `makeNativeRatingView` on the animation factory line to use the native adapter instead. Everything else is identical, including the injected Worker.

```swift
@available(iOS 17, *)
@MainActor final class RatingViewController: UIViewController {
    private let worker: Worker
    private let model = RatingModel()
    private var controls: RatingControls?

    init(worker: Worker) {
        self.worker = worker
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(worker:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let controls = RatingControls(model: model, animation: makeRatingView(model: model, worker: worker))
        self.controls = controls
        let stack = controls.stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
    }
}
```

The model/control declarations plus either adapter/factory pair were compile-checked against the SDK; the common host above illustrates ordinary UIKit controller/layout wiring and is counted identically in both. The controls explicitly track the app model on iOS 17 rather than relying on automatic UIKit view observation.

### Generated API

```swift
@available(iOS 17, *)
@MainActor func makeRatingView(model: RatingModel, worker: Worker) -> RiveAssetUIView {
    RiveAssetUIView(
        RiveAssets.ratingAnimationAll.simple.stateMachine1
            .viewModel(\.ratingAnimation)
            .bind(\.numberStar, to: model, at: \.rating),
        worker: .custom(worker),
        onError: { print($0) }
    )
}
```

### Native SDK equivalent

```swift
@available(iOS 17, *)
@MainActor final class NativeRatingView: UIView {
    private let model: RatingModel
    private let worker: Worker
    private let property = NumberProperty(path: "Number_Star")
    private var task: Task<Void, Never>?
    private var renderer: RiveUIView?
    private var instance: ViewModelInstance?
    private var generation = 0
    private var revision = 0
    private var lastExternal: Float?

    init(model: RatingModel, worker: Worker) {
        self.model = model
        self.worker = worker
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(model:worker:)") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else { return }
        let token = generation
        task = Task { [weak self, worker, model, property] in
            do {
                let file = try await RiveRuntime.File(
                    source: .local("rating_animation_all", .main), worker: worker)
                let artboard = try await file.createArtboard("Simple")
                let vm = try await file.createViewModelInstance(
                    .viewModelDefault(from: .name("Rating Animation")))
                let machine = try await artboard.createStateMachine("State Machine 1", binding: vm)
                let rive = try await Rive(file: file, artboard: artboard, stateMachine: machine)
                guard self?.isCurrent(token) == true else { return }

                // Set the latest application value before presenting the view.
                vm.setValue(of: property, to: model.rating)
                _ = try await vm.value(of: property)
                guard self?.isCurrent(token) == true else { return }
                vm.setValue(of: property, to: model.rating)
                self?.instance = vm
                self?.lastExternal = model.rating
                self?.install(rive)
                self?.observe(token)

                for try await _ in vm.valueStream(of: property) {
                    guard self?.isCurrent(token) == true else { return }
                    self?.sendIfChanged()
                    let request = self?.revision
                    let value = try await vm.value(of: property)
                    guard let self, self.isCurrent(token) else { return }
                    guard request == revision, lastExternal == model.rating else {
                        self.sendIfChanged()
                        continue
                    }
                    lastExternal = value
                    if model.rating != value { model.rating = value }
                }
            } catch is CancellationError {
            } catch {
                guard self?.isCurrent(token) == true else { return }
                print(error)
            }
        }
    }

    private func observe(_ token: Int) {
        withObservationTracking { _ = model.rating } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isCurrent(token) else { return }
                self.sendIfChanged()
                self.observe(token)
            }
        }
    }

    private func sendIfChanged() {
        guard let instance, lastExternal != model.rating else { return }
        lastExternal = model.rating
        revision += 1
        instance.setValue(of: property, to: model.rating)
    }

    private func isCurrent(_ token: Int) -> Bool {
        generation == token && !Task.isCancelled && window != nil
    }

    private func install(_ rive: Rive) {
        let renderer = RiveUIView(rive: rive)
        self.renderer = renderer
        renderer.frame = bounds
        renderer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(renderer)
    }

    private func stop() {
        generation += 1
        task?.cancel()
        task = nil
        instance = nil
        lastExternal = nil
        renderer?.rive = nil
        renderer?.removeFromSuperview()
        renderer = nil
    }

    deinit { task?.cancel() }
}

@available(iOS 17, *)
@MainActor func makeNativeRatingView(model: RatingModel, worker: Worker) -> NativeRatingView {
    NativeRatingView(model: model, worker: worker)
}
```

The native adapter handles attachment and detachment, stores the SDK view and its actual ViewModelInstance, registers an Observation callback after each change, and reads back SDK updates while protecting against stale loads and echoes. `RiveAssetUIView` owns those responsibilities. Neither needs a caller-supplied session or synchronization modifier.

## Initial values

To use the authored Rive value rather than external application state:

```swift
// SwiftUI
.bind(\.numberStar, to: $rating, initialValue: .rive)

// UIKit (Observation)
.bind(\.numberStar, to: model, at: \.rating, initialValue: .rive)
```

[Apple Advanced](apple-advanced.md) · [Apple view API](apple-view-api.md) · [Trigger listeners](apple-triggers.md)
