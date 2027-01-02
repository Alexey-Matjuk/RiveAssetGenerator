# Android Advanced

Import declarations are omitted from snippets for readability; see the full [Android example](../Examples/Android/README.md) for runnable source.

See [Gradle and Android installation](android.md) and [catalog configuration](configuration.md) for setup.

## Playback

Enable the Android Compose runtime as described in [Android setup](android.md) to play an animation without data binding.

```kotlin
RiveAssetView(RiveAssets.OpeningPanel)
RiveAssetView(RiveAssets.OpeningPanel.Panel.MainControls,
    modifier = Modifier.fillMaxWidth())
```

Views use authored dimensions and a shared worker by default. See [presentation and layout](#presentation-and-layout).

## Inspect the catalog

Metadata-only modules use the shared Kotlin core without linking the Android Rive SDK. Inspect runtime-decoded metadata without starting playback.

```kotlin
val metadata = RiveAssets.OpeningPanel.metadata
metadata.artboards.first().timelines.forEach { println(it.name to it.duration) }
metadata.viewModels.forEach { println(it.name to it.properties.map { property -> property.name }) }
```

Use `RiveAssets.entries` for all generated file selections; each is the same concrete singleton accepted by playback.

See [catalog metadata](catalog.md#metadata-inventory) for field meanings and limitations.

The asset selection exposes its packaged resource name (`resource`).

## Scoped playback paths

The plugin generates a single typed path for a local file, its artboard and its state machine. Given `opening_panel.riv`, artboard `Panel` and state machine `Main controls`:

```kotlin
val file = RiveAssets.OpeningPanel                     // authored defaults
val board = RiveAssets.OpeningPanel.Panel              // default state machine on Panel
val machine = RiveAssets.OpeningPanel.Panel.MainControls
```

Each is an immutable `RivePath` with `resource`, `artboardName` and `stateMachineName`. Each concrete object exposes its own `metadata`; the board and state machine refer to their owning `asset`, and the state machine also refers to its `artboard`. The names are scoped to their owner; omitted selections are `null`, so the runtime chooses its authored defaults. Distinct names that normalize to the same Kotlin symbol, or that collide with a reserved Kotlin/catalog name, get deterministic numeric suffixes (for example `String_2`). Ambiguous identical names in the same owner remain in metadata, but their named path is unavailable with a compile-time diagnostic. Rename those objects in Rive to select them by name.

## Artboard size

The authored size is available before loading the SDK. A file path uses its first/default artboard, and a machine path uses its owning board.

```kotlin
val size = RiveAssets.OpeningPanel.size // RiveSize(width, height)
val panelSize = RiveAssets.OpeningPanel.Panel.size
val machineSize = RiveAssets.OpeningPanel.Panel.MainControls.size
```

A binding configuration retains the same authored size:

```kotlin
val configuration = RiveAssets.RatingAnimationAll.Simple.StateMachine1
    .viewModel(RatingAnimationViewModels::ratingAnimation)
    .bind(RatingAnimationProperties::numberStar, to = rating)
val size = configuration.size
```

## Android Compose convenience

Opt in only from an Android app or library already using the external Kotlin Android and Compose compiler plugins. The generator plugin adds the matching core and runtime libraries; the Android SDK dependency is exposed transitively:

```kotlin
riveAssets {
    androidCompose.set(true)
}

```

The compiled Android runtime `Rive` overloads use the stock SDK `rememberRiveFile`, `rememberArtboardResult`, `rememberStateMachineResult` and `Rive` composable. The plugin adds the matching-version `rive-asset-runtime` AAR when Compose is enabled. It does not replace the SDK renderer, add an extra player, or perform resource-name lookup. For the default generated catalog package `rive.generated`:

```kotlin
@Composable
fun OpeningPanel() {
    val worker = rememberRiveWorker()
    Rive(R.raw.opening_panel, worker)
    Rive(RiveAssets.OpeningPanel, worker)
    Rive(RiveAssets.OpeningPanel.Panel.MainControls, worker,
        modifier = Modifier, playing = true, fit = Fit.Contain())
}
```

The raw-ID overload uses authored defaults. Generated paths keep their own packaged file and optionally select its artboard and state machine. `playing`, `modifier` and `fit` forward to the stock Rive composable; alignment is part of `Fit`. Optional `loading` and `error` composable slots handle asynchronous resource loading, including failures in authored default artboard/state-machine creation. Both slots are empty by default; recoverable errors are logged, not thrown from a default error slot. Supply your own UI if preferred. Render-time errors follow the stock SDK.

### Default shared Worker

The shared runtime view is available with or without an explicit worker:

```kotlin
@Composable
fun OpeningPanel() {
    RiveAssetView(RiveAssets.OpeningPanel.Panel.MainControls)
}

@Composable
fun OpeningPanelOnWorker(worker: app.rive.core.CommandQueue) {
    RiveAssetView(RiveAssets.OpeningPanel.Panel.MainControls, worker = worker)
}
```

The same optional worker parameter applies to typed binding configurations.
By default the view lazily leases one shared Rive worker for active
`RiveAssetView` calls in the same Android lifecycle owner, including across
independently generated catalog packages. The last mounted view releases the shared worker's ownership
reference; SDK resources retain their own references until disposed. Reentering
after all views have left creates a fresh worker. Audio follows the owner's
resumed/paused lifecycle, without stopping audio owned by another SDK worker.
Each view still creates its own artboard, state machine and view-model instance,
so playback and binding values are independent.

Passing an explicit worker borrows it without changing its lifecycle or
ownership; keep that worker alive yourself (for example with the stock
`rememberRiveWorker()`). The standalone `Rive(..., worker)` overloads continue
to take an explicit worker. Sharing is not an unmanaged process-global worker
but can share across independent generated catalog packages in the same active lifecycle.

### Typed trigger listeners

A Rive ViewModel Trigger is a discrete event, not a Boolean or a stateful
value. In Rive Editor, create a Trigger property in the artboard's ViewModel
and configure a listener or state-machine action to fire that property (for
example when the user taps an authored button). Declaring the property alone
does not emit anything.

For the official Rive SDK example asset `font_db_station_sign.riv`, the
`StationSign` model has the named instance `Shibuya` and the authored Next
and Previous buttons fire the `next` and `previous` Trigger properties:

```kotlin
@Composable
fun StationSign() {
    val nextCount = remember { mutableIntStateOf(0) }

    RiveAssetView(
        RiveAssets.FontDbStationSign.StationSign.StateMachine1
            .viewModel(StationSignViewModels::stationSign, instance = StationSignInstances::shibuya)
            .onTrigger(StationSignProperties::next) { nextCount.intValue++ }
            .onTrigger(StationSignProperties::previous) { nextCount.intValue-- }
    )
    Text("Station steps: ${nextCount.intValue}")
}
```

For a nested model property such as `Child/Dismissed`, the same generated
property-reference syntax uses a flattened symbol (for example
`.onTrigger(ChestProperties::childDismissed) { ... }`). The native SDK still
receives the exact slash-delimited path. A trigger-only configuration is valid;
`.onTrigger(...)` also composes with normal `.bind(...)` value bindings in
either order. Supplying another model's key or a non-trigger property to
`onTrigger` is a compile-time error. There is no synthetic initial callback
and repeated events are not deduplicated. The latest listener for the same
property replaces the earlier one without a second native subscription.
Every finite generated trigger path of the selected model is subscribed once
before playback begins, even if a callback is not yet assigned. Keeping these
subscriptions alive drains native events while their callbacks are absent;
assigning or re-enabling a handler does not replay disabled events or restart
native listening. This has a fixed subscription cost per authored exposed
trigger. Changing or removing a listener does not reload the animation; the
subscriptions are cancelled with their native ViewModel instance. The SDK's
own finite event buffers still apply under very high burst rates; dispatch
uses the current handler when an event is delivered, not a native firing
timestamp (the SDK exposes `Unit`, without timestamps).
`onTrigger` observes events fired in Rive; it does not fire the Trigger.

The corresponding native SDK API is
[`ViewModelInstance.getTriggerFlow`](https://github.com/rive-app/rive-android/blob/11.17.2/kotlin/src/main/kotlin/app/rive/ViewModelInstance.kt).
See the official
[station-sign example](https://github.com/rive-app/rive-android/blob/11.17.2/app/src/main/java/app/rive/runtime/example/ComposeFontBindingActivity.kt).

### Loading and diagnostics

```kotlin
RiveAssetView(RiveAssets.OpeningPanel,
    loading = { CircularProgressIndicator() },
    error = { Text("Could not load animation") },
    onLoadStateChange = { state -> /* loading, ready, or failed */ },
    onFailure = { error -> /* initial preparation failed */ },
    onDiagnostic = { error -> /* binding or trigger diagnostic after ready */ })
```

`onLoadStateChange` reports `RiveAssetLoadState.Loading`, `Ready`, and `Failed(error)` once per transition, after composition. Ready means the native resources and initial bindings are prepared, not that a first frame has drawn. `onFailure` and `onDiagnostic` default to Android's standard logger. The error slot can render an initial failure independently of those callbacks. Binding or trigger failures after readiness report diagnostics without removing the renderer or restarting unaffected bindings. Cancellation is not a failure. The pinned native Android SDK does not expose a renderer-level error callback; its own render-time diagnostics remain native. An explicitly changed view identity starts a new mount.

### Presentation and layout

`RiveAssetView` uses the authored artboard width and height as its default
Compose dp size, including during loading or an error. Standard Compose
modifiers control layout: `Modifier.fillMaxWidth()` or `width(...)` fix the
width and derive the height from the authored aspect ratio;
`fillMaxHeight()` or `height(...)` do the opposite. Parent constraints still
limit the available size. Specify both axes with `Modifier.size(...)` to
choose a rectangle; the SDK's `fit` controls how the art is drawn inside it.
With neither axis fixed, the natural dimensions are constrained independently
by the parent, including in scroll containers. If an artboard has no positive
finite dimensions, the parent supplies the layout constraints instead.
The standalone `Rive(..., worker)` overload continues to leave layout entirely
to its caller.

On the API 36 emulator using ANGLE/SwiftShader, resizing a settled rating
animation reproduced stale/cropped pixels in both `RiveAssetView` and the
stock SDK 11.17.2 `Rive` composable. A fit or value change redrew the
surface. This renderer/backend behavior was not verified on physical Android
hardware; the adapter does not replace the native renderer or recreate the
session as a resize workaround.

The native Rive frame-rate policy, fit, background color, pointer-input mode,
semantics and focus modes pass through to the SDK. The default frame rate is
`RiveFrameRate.Unbounded`; `RiveFrameRate.Capped(30f)` limits frame production
but does not slow animation time. The SDK's experimental semantics and focus
modes require its native opt-in annotations when enabled. Its default
`RivePointerInputMode.Consume` can consume scrolling gestures; use
`RivePointerInputMode.Observe` if a scrollable parent also needs them.

```kotlin
@Composable
fun PanelAnimations() {
    CompositionLocalProvider(
        LocalRiveFrameRate provides RiveFrameRate.Capped(30f),
        LocalRivePaused provides false,
        LocalRiveRespectReducedMotion provides true
    ) {
        RiveAssetView(RiveAssets.OpeningPanel.Panel.MainControls)
        RiveAssetView(
            RiveAssets.OpeningPanel.Panel.MainControls,
            modifier = Modifier.size(160.dp, 90.dp),
            frameRate = RiveFrameRate.Unbounded,
            playing = true,
            respectReducedMotion = false
        )
    }
}
```

The default inherited pause and reduced-motion policy are both off.
An explicit `playing` or `frameRate` overrides the inherited value. Opting
into `respectReducedMotion` (locally or through the inherited policy) observes
Android's global animator-duration-scale setting, with live observation and a
refresh on resume: zero pauses time-based
advancement, while the native SDK can still apply input and bindings at zero
elapsed time. Local `respectReducedMotion = false` bypasses that policy.
This does not change animation speed or claim to detect every manufacturer-
specific accessibility setting or battery-saver mode; if the setting cannot
be read the view does not force a pause. An opted-in reduced-motion pause
overrides `playing = true`. Neither presentation controls nor resizing
replace the loaded file, artboard, state machine, view-model instance or worker.

For known unqualified `raw/*.riv`, the generated path holds a direct namespace-qualified `R.raw` reference, visible to Android resource tooling. Main `assets/**/*.riv` use their generated relative asset path with the Android `AssetManager` read on the IO dispatcher and SDK `RiveFileSource.Bytes`; Compose cancels the read when the source changes or leaves composition. No caller-supplied resource ID is paired with a generated path.

JVM, KMP/JVM, and Android metadata-only modules automatically use `rive-asset-core` (portable metadata and typed descriptors, no Android, Rive SDK, or Compose dependencies). They do not get the Android runtime when `androidCompose` is off.

See [typed binding comparison](android-bindings.md), [catalog metadata](catalog.md), [Rive Android](https://rive.app/docs/runtimes/android/android), and [Rive Android API](https://api-docs.rive.app/android/latest/).
