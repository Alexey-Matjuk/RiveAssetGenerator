# Typed two-way data binding

Bind application state to Rive ViewModel properties without assembling a renderer, session, or subscription yourself. The shared runtime views use the official native SDK and keep the same bound runtime instance for rendering and synchronization.

## Enable bindings

1. Add your `.riv` file to the consuming target's normal resources. Full metadata is included automatically; no configuration is required (see [configuration](configuration.md)).
2. For Apple playback/bindings, attach `RiveCatalogPlugin`, link and import `RiveAssetRuntime`; its shared module provides the official Rive SDK.
3. For Android, enable `riveAssets { androidCompose.set(true) }` and import `io.github.alexeymatjuk.riveassets.runtime` APIs. The plugin resolves the matching runtime and SDK dependency (see [Android setup](android.md)).

Plain playback and SwiftUI's `Binding` adapter support iOS 14+. The paired Apple snippets below use iOS 17 for their view lifecycle/Observation APIs, but the generated SwiftUI adapter does not require raising the target to iOS 17. Binding directly to an `@Observable` model via a writable reference key path requires iOS 17+. The UIKit adapter uses manual Observation tracking, so that binding does not require UIKit's automatic observation Info.plist opt-in. See [Apple platform support](apple-platform-support.md) for the verified deployment floors on iPadOS, macOS, tvOS, visionOS and Mac Catalyst, and the corresponding Observation floors. These are compile/deployment checks, not rendered-device tests.

## An equivalent example on all three UI systems

The examples below use the same unmodified, [official Rive rating asset](https://github.com/rive-app/rive-android/blob/aa2ba2051899ceb03ec25b7d27341913fe7eab28/app/src/main/res/raw/rating_animation_all.riv):

- File: `rating_animation_all.riv`
- Artboard: `Simple` (400 × 200); State Machine: `State Machine 1`
- ViewModel: `Rating Animation`; number property: `Number_Star` (application slider range `0…5`)
- One unnamed authored default instance. Select the ViewModel without a named preset; do not confuse a timeline name with an instance name.

Both variants on each platform use the same app state as their initial source, write that value before displaying the prepared animation, propagate later app edits to the SDK, and read changes from the runtime back into app state. The SwiftUI pair initializes at 2.5 and the UIKit and Compose pairs at 3, independently of the authored default. A stale asynchronous result must not update a superseded view or destination. The native versions include the corresponding lifecycle and readback/echo handling; they are not deliberately shortened to a one-way setter.

For this comparison the asset is bundled in the app's own resources, so the native Apple snippets use `.main` and Android uses the app's `R.raw`. Create a Worker/CommandQueue once for the screen and supply it to the selected view; the Compose common screen below shows this explicitly, and the Apple snippets receive an already-created Worker. The shared views can also provision a Worker automatically, reducing setup further; explicit workers here keep the comparison equivalent. If your asset belongs to a separate SwiftPM target, generated selections resolve their own resource bundle, as shown by the [iOS example](../Examples/iOS/README.md).

### App-side source size

| UI system | Adapter / view declarations (native → generated) | Including shared screen code shown (native → generated) |
| --- | ---: | ---: |
| SwiftUI | 74 → 17 (57 fewer, 77%) | **74 → 17 (57 fewer, 77%)** |
| UIKit | 102 → 10 (92 fewer, 90%) | **163 → 71 (92 fewer, 56%)** |
| Jetpack Compose | 41 → 9 (32 fewer, 78%) | **55 → 23 (32 fewer, 58%)** |

Counts are nonempty, noncomment lines, excluding imports. Every comparison uses the same boundary for its native and generated variant:

- **SwiftUI:** the 74 and 17 include the full rating view, its own app state, animation, slider and value label. The Worker is injected, so its external owner, resource provisioning and enclosing app are excluded in both.
- **UIKit:** the 102 and 10 include the native adapter plus a matching factory, versus the generated factory. Adding the 36 identical shared model/control lines gives 138 and 46. Adding the same 25-line `RatingViewController` host below, which retains and lays out the controls, gives the complete shown screen: **163 lines native vs 71 generated** (92 fewer, 56%; the native version has 2.30× as many lines). As with SwiftUI, the Worker is injected; the external owner, provisioning and app entry point are outside both counts.
- **Jetpack Compose:** the 41 and 9 include each Rive-specific composable (and the native Result helper). Adding the exact 14-line shared `RatingScreen` below includes the remembered Worker, app state, animation layout, Slider and Text. Thus the complete shown screen is **55 lines native vs 23 generated**, a difference of 32 lines (58% fewer; the native version has 2.39× as many lines). Imports, Gradle/resource setup and the host Activity are excluded equally.

These compare handwritten application code for this one example. They do not measure total generated/library source, binary size, or runtime performance, and formatting affects line counts.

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

## Jetpack Compose

### Shared app state and native controls (both alternatives)

```kotlin
import androidx.compose.runtime.*
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.Modifier
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import app.rive.rememberRiveWorker

@Composable
fun RatingScreen() {
    val worker = rememberRiveWorker()
    val rating = remember { mutableFloatStateOf(3f) }
    Column {
        Box(Modifier.fillMaxWidth().aspectRatio(2f), propagateMinConstraints = true) {
            GeneratedRating(worker, rating) // Or NativeRating(worker, rating)
        }
        Slider(value = rating.floatValue,
            onValueChange = { rating.floatValue = it },
            valueRange = 0f..5f)
        Text(rating.floatValue.toString())
    }
}
```

### Generated API

```kotlin
import androidx.compose.runtime.*
import app.rive.core.CommandQueue

import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationProperties
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationViewModels
import io.github.alexeymatjuk.riveassets.runtime.viewModel

@Composable
fun GeneratedRating(worker: CommandQueue, rating: MutableState<Float>) {
    RiveAssetView(
        RiveAssets.RatingAnimationAll.Simple.StateMachine1
            .viewModel(RatingAnimationViewModels::ratingAnimation)
            .bind(RatingAnimationProperties::numberStar, to = rating),
        worker
    )
}
```

### Native SDK equivalent

```kotlin
import androidx.compose.runtime.*
import app.rive.core.CommandQueue

import app.rive.Rive
import app.rive.RiveFileSource
import app.rive.Result
import app.rive.ViewModelSource
import app.rive.rememberRiveFile
import app.rive.rememberArtboardResult
import app.rive.rememberStateMachineResult
import app.rive.rememberViewModelInstanceResult
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.*
import example.riveassets.demo.R // replace with the app's Android namespace

@Composable
fun NativeRating(worker: CommandQueue, rating: MutableState<Float>) {
    val file = ready(rememberRiveFile(RiveFileSource.RawRes.from(R.raw.rating_animation_all), worker)) ?: return
    val board = ready(rememberArtboardResult(file, "Simple")) ?: return
    val machine = ready(rememberStateMachineResult(board, "State Machine 1")) ?: return
    val instance = ready(rememberViewModelInstanceResult(file, ViewModelSource.Named("Rating Animation").defaultInstance())) ?: return
    val latest = rememberUpdatedState(rating)
    var initialized by remember(instance) { mutableStateOf(false) }
    LaunchedEffect(instance) {
        var lastTarget: MutableState<Float>? = null
        var lastValue: Float? = null
        suspend fun reconcile(initial: Boolean = false) {
            while (true) {
                val target = latest.value
                val before = target.value
                if (initial || target !== lastTarget || before != lastValue) {
                    instance.setNumber("Number_Star", before)
                }
                val current = worker.getNumberProperty(instance.instanceHandle, "Number_Star")
                currentCoroutineContext().ensureActive()
                if (latest.value !== target || target.value != before) continue
                lastTarget = target
                lastValue = current
                if (target.value != current) target.value = current
                return
            }
        }
        reconcile(initial = true)
        initialized = true
        merge(
            snapshotFlow { latest.value.let { it to it.value } }.map { Unit },
            instance.getNumberFlow("Number_Star").map { Unit }
        ).conflate().collect { reconcile() }
    }
    if (initialized) Rive(file, artboard = board, stateMachine = machine, viewModelInstance = instance)
}

private fun <T> ready(result: Result<T>): T? = when (result) {
    is Result.Loading -> null
    is Result.Error -> throw result.throwable
    is Result.Success -> result.value
}
```

The native SDK's `remember*` functions manage resource lifetimes. The additional coroutine observes Compose state and the native property, reads after writes through the worker's command queue, checks the current destination, and presents only the initialized instance. The shared `RiveAssetView` handles that synchronization for the generated property key and uses the same native `Rive` composable. This comparison supplies the same caller-owned Worker to both variants; the default needs no explicit Worker.

## Initial values and named presets

By default the external binding wins at startup, including when its value changes during asynchronous loading. To take the authored Rive value instead, opt in for that individual binding (import `io.github.alexeymatjuk.riveassets.runtime.RiveBindingInitialSource` in the Compose caller):

```swift
// SwiftUI
.bind(\.numberStar, to: $rating, initialValue: .rive)

// UIKit (Observation)
.bind(\.numberStar, to: model, at: \.rating, initialValue: .rive)
```

```kotlin
// Jetpack Compose
.bind(RatingAnimationProperties::numberStar, to = rating,
    initialSource = RiveBindingInitialSource.Rive)
```

The adapters wait for the selected instance and prepared startup values before displaying the animation. They keep the exact instance driving the SDK view. Selection changes replace the mounting session, while ordinary value edits synchronize the current instance without restarting playback. The session owns its native subscriptions, cancels old asynchronous work, and uses current reads to avoid feeding delayed notifications back into the app. No separate renderer or app-level session is needed.

If a model has a uniquely named preset, the generated model-specific `instance:` (Swift) or `instance =` (Kotlin) parameter lets you select it by typed reference. If omitted, an authored default instance is used when present; otherwise a blank instance is created. The rating sample has an unnamed default, so the calls above omit the preset parameter.

## Property and selection support

| Rive property | SwiftUI / UIKit | Compose |
| --- | --- | --- |
| Number | `Float` (also `Double` binding/model convenience) | `Float` |
| String | `String` | `String` |
| Boolean | `Bool` | `Boolean` |
| Color | `RiveRuntime.Color` | Packed `Int` (AARRGGBB) |
| Custom enum | Generated value type with SDK string keys | Generated value type with SDK string keys |
| Nested ViewModel | Typed paths to supported properties | Typed paths to supported properties |
| Trigger | One-shot typed `onTrigger` callback (not a value binding) | One-shot typed `onTrigger` callback (not a value binding) |

Each file/artboard/state-machine path exposes the primary ViewModel associated with the selected artboard (the first/default artboard for a file selection). Unsupported, empty, ambiguous, or unresolved names do not become usable typed selectors. The generator does not infer binding graph semantics, slider bounds, or step size; those are application/editor choices. The convenience layer supports finite nested property paths, not recursively expanding a cyclic model tree.

Use the [native Rive Apple SDK](https://rive.app/docs/runtimes/apple/migrating-from-legacy) or [native Android SDK](https://rive.app/docs/runtimes/android/data-binding) directly for explicitly firing Trigger properties, legacy events/inputs, lists, images, fonts, artboard values, system enums, global-model bindings, alternate models, and more complex operations. The shared runtime observes authored one-shot Trigger properties via typed `.onTrigger(...)` callbacks (see [Apple](apple-triggers.md) and [Android](android.md#typed-trigger-listeners)). Plain playback and native SDK file-loading APIs do not require any binding. All catalog metadata is always generated.

## Run the examples

- [iOS example (SwiftUI Binding, SwiftUI Observation, and UIKit)](../Examples/iOS/README.md) — Xcode application with a separate asset package and native controls; compare ordinary SwiftUI state with the iOS 17+ direct-model binding.
- [Android example (Jetpack Compose)](../Examples/Android/README.md) — Android Studio application with the same official asset and an independent playback view sharing its worker.

The paired integration snippets are based on compile-checked native/generated examples against Rive Apple SDK 6.32.1 and Rive Android SDK 11.17.2, updated for the shared runtime module imports and Worker API. The runnable example apps and CI provide repeatable build/smoke checks. The line-count comparison is not a physical-device rendering verification, first-frame benchmark, or performance claim.
