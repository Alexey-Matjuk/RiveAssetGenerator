# Typed two-way data binding

Bind application state to Rive ViewModel properties without assembling a renderer, session, or subscription yourself. The shared runtime views use the official native SDK and keep the same bound runtime instance for rendering and synchronization.

## Setup

Add the asset to the consuming target and use the [Apple installation/advanced guide](apple-advanced.md) or [Android installation guide](android.md).

## An equivalent example on all three UI systems

The platform examples use the same unmodified, [official Rive rating asset](https://github.com/rive-app/rive-android/blob/aa2ba2051899ceb03ec25b7d27341913fe7eab28/app/src/main/res/raw/rating_animation_all.riv):

- File: `rating_animation_all.riv`
- Artboard: `Simple` (400 × 200); State Machine: `State Machine 1`
- ViewModel: `Rating Animation`; number property: `Number_Star` (application slider range `0…5`)
- One unnamed authored default instance. Select the ViewModel without a named preset; do not confuse a timeline name with an instance name.

Both variants on each platform use the same app state as their initial source, write that value before displaying the prepared animation, propagate later app edits to the SDK, and read changes from the runtime back into app state. The SwiftUI pair initializes at 2.5 and the UIKit and Compose pairs at 3, independently of the authored default. A stale asynchronous result must not update a superseded view or destination. The native versions include the corresponding lifecycle and readback/echo handling; they are not deliberately shortened to a one-way setter.

For this comparison the asset is bundled in the app's own resources, so the native Apple snippets use `.main` and Android uses the app's `R.raw`. Create a Worker/CommandQueue once for the screen and supply it to the selected view; the Compose common screen shows this explicitly, and the Apple snippets receive an already-created Worker. The shared views can also provision a Worker automatically, reducing setup further; explicit workers here keep the comparison equivalent. If your asset belongs to a separate SwiftPM target, generated selections resolve their own resource bundle, as shown by the [iOS example](../Examples/iOS/README.md).

### App-side source size

| UI system | Adapter / view declarations (native → generated) | Including shared screen code shown (native → generated) |
| --- | ---: | ---: |
| SwiftUI | 74 → 17 (57 fewer, 77%) | **74 → 17 (57 fewer, 77%)** |
| UIKit | 102 → 10 (92 fewer, 90%) | **163 → 71 (92 fewer, 56%)** |
| Jetpack Compose | 41 → 9 (32 fewer, 78%) | **55 → 23 (32 fewer, 58%)** |

Counts are nonempty, noncomment lines, excluding imports. Every comparison uses the same boundary for its native and generated variant:

- **SwiftUI:** the 74 and 17 include the full rating view, its own app state, animation, slider and value label. The Worker is injected, so its external owner, resource provisioning and enclosing app are excluded in both.
- **UIKit:** the 102 and 10 include the native adapter plus a matching factory, versus the generated factory. Adding the 36 identical shared model/control lines gives 138 and 46. Adding the same 25-line `RatingViewController` host in the platform guide, which retains and lays out the controls, gives the complete shown screen: **163 lines native vs 71 generated** (92 fewer, 56%; the native version has 2.30× as many lines). As with SwiftUI, the Worker is injected; the external owner, provisioning and app entry point are outside both counts.
- **Jetpack Compose:** the 41 and 9 include each Rive-specific composable (and the native Result helper). Adding the exact 14-line shared `RatingScreen` in the platform guide includes the remembered Worker, app state, animation layout, Slider and Text. Thus the complete shown screen is **55 lines native vs 23 generated**, a difference of 32 lines (58% fewer; the native version has 2.39× as many lines). Imports, Gradle/resource setup and the host Activity are excluded equally.

These compare handwritten application code for this one example. They do not measure total generated/library source, binary size, or runtime performance, and formatting affects line counts.

- [Apple typed bindings](apple-bindings.md) — SwiftUI Binding, Observation, UIKit and native equivalents.
- [Android typed bindings](android-bindings.md) — Jetpack Compose and native equivalent.

## Repeated bindings

Swift and Kotlin allow one active value binding per Rive property path. If you call `bind` more than once for the same property in a configuration chain, the last call wins: the previous binding (including its initial value source) is ignored. Each discarded duplicate emits one nonfatal developer warning when the configuration is built (Apple unified logging or Android Logcat), not when a value changes. Three declarations of the same property therefore emit two warnings and keep only the third binding. Bindings to different properties remain independent. Trigger callbacks are unchanged.

## Initial values and named presets

By default the external binding wins at startup, including changes during loading. The platform guides show how to opt in to the authored Rive value.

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

Use the [native Rive Apple SDK](https://rive.app/docs/runtimes/apple/apple) or [native Android SDK](https://rive.app/docs/runtimes/android/data-binding) directly for explicitly firing Trigger properties, General Rive Events or State Machine inputs, lists, images, fonts, artboard values, system enums, global-model bindings, alternate models, and more complex operations. The shared runtime observes authored one-shot Trigger properties via typed `.onTrigger(...)` callbacks (see [Apple](apple-triggers.md) and [Android](android-advanced.md#typed-trigger-listeners)). Plain playback and native SDK file-loading APIs do not require any binding.

## Run the examples

- [iOS example (SwiftUI Binding, SwiftUI Observation, and UIKit)](../Examples/iOS/README.md) — Xcode application with a separate asset package and native controls; compare ordinary SwiftUI state with the iOS 17+ direct-model binding.
- [Android example (Jetpack Compose)](../Examples/Android/README.md) — Android Studio application with the same official asset and an independent playback view sharing its worker.

The paired integration snippets are based on compile-checked native/generated examples against Rive Apple SDK 6.32.1 and Rive Android SDK 11.17.2, updated for the shared runtime module imports and Worker API. The runnable example apps and CI provide repeatable build/smoke checks. The line-count comparison is not a physical-device rendering verification, first-frame benchmark, or performance claim.
