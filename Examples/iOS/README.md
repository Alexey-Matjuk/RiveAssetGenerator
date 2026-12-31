# iOS binding example

A small Xcode application showing the same Rive artboard in three screens: SwiftUI with `@State`/`Binding`, SwiftUI with `@Observable`/`@Bindable`, and UIKit with an `@Observable` model.

## Run

1. From a source checkout of this repository, initialize the pinned runtime: `git submodule update --init --depth 1`.
2. Open `Examples/iOS/RiveBindingExample.xcodeproj` in Xcode with Swift 6.2 or later. Select the shared **RiveBindingExample** scheme and an iPhone simulator running iOS 17 or later.
3. Allow the local SwiftPM build-tool plugin if Xcode asks, then run.

This example builds the generator from the local repository and resolves the official Rive Apple SDK through SwiftPM. It does not need Maven, a separate Rive editor project, or any credentials. The example's iOS 17 minimum is for its Observation demonstrations. Ordinary SwiftUI `Binding` and plain playback do not require Observation (the Rive SDK supports iOS 14+).

## Try the bindings

- On each tab, the animation starts at a rating of 2, using the app's initial bound value.
- Move the native slider to a different rating. The animation should change and the native value label should update.
- Tap a star in the Rive animation. The native slider and value label should follow the animation's change.
- Tap **Reset to 2** to update the same binding from application code.
- Switch between all three tabs. Each has its own binding session and app state, while all reuse one Rive worker.

This sample has a single unnamed default ViewModel instance; the generated `.viewModel(\.ratingAnimation)` selection uses that authored preset without an instance name. The external rating of 2 then takes precedence before the animation is shown.

The **Observation** screen keeps an `@Observable` model in `@State` and uses `@Bindable` for the native slider. Its Rive-side binding instead references the model directly:

```swift
RiveAssets.ratingAnimationAll.simple.stateMachine1
    .viewModel(\.ratingAnimation)
    .bind(\.numberStar, to: model, at: \.rating)
```

This overload requires iOS 17+ and is also used by the **UIKit** screen.

The **SwiftUI** screen is the ordinary two-way Binding API, with `@State private var rating: Float = 2`:

```swift
RiveAssets.ratingAnimationAll.simple.stateMachine1
    .viewModel(\.ratingAnimation)
    .bind(\.numberStar, to: $rating)
```

Both APIs have the same typed selection and two-way behavior. No session, property-name strings, custom renderer or binding modifier appear in application code.

The asset catalog is generated into a separate Swift package target, `BindingExampleAssets`, to demonstrate that Rive resources resolve in their owning package bundle. Complete metadata is generated automatically; no configuration file is required. The target links the shared `RiveAssetRuntime` product.

## UI tests

The shared Xcode scheme includes separate UI test cases covering all three tabs: the native slider changes the animation and the value label, and a tap on the authored Rive star updates the app state, native slider, and label. The SwiftUI Observation screen also tests a direct programmatic model edit via Reset. Use **Product > Test** on a compatible iPhone simulator. The CI smoke builds the example and tests once using the current generator executable and the same checksum-verified SDK, then runs the cases without rebuilding when a preinstalled iPhone simulator is available. Only an explicit SDK missing-Metal-device error skips a render-dependent test; binding or rendering failures still fail, and the independent sizing test does not require Metal. A failed CI test retains its XCTest result bundle for seven days.

## Sample asset

`rating_animation_all.riv` is unchanged from the official [Rive Android SDK example](https://github.com/rive-app/rive-android/blob/aa2ba2051899ceb03ec25b7d27341913fe7eab28/app/src/main/res/raw/rating_animation_all.riv) (tag 11.17.2, commit `aa2ba2051899ceb03ec25b7d27341913fe7eab28`). The upstream example uses the numeric `Number_Star` property of the `Rating Animation` ViewModel for two-way binding. This app selects the `Simple` artboard, avoiding the external font used by the number-text artboard. SHA-256: `9328c5e94bb640f883220e79fc36f1d6d00defb84b37788a1be49f3eef21fc35`.

The asset is distributed with the upstream [MIT license](BindingExampleAssets/Sources/BindingExampleAssets/Resources/LICENSE.RiveExample), included alongside the asset in the application's resource bundle.


The example intentionally creates a ready worker once at app startup so initialization
errors (including a simulator with no Metal device) can be surfaced explicitly.
Most apps can omit the worker parameter to use the runtime-wide lazy shared worker.
For a dedicated worker use `worker: .custom { try await Worker() }`.

The UI tests additionally exercise authored natural sizing and flexible width/height
proposals using a dedicated layout probe that does not require a Metal device.
