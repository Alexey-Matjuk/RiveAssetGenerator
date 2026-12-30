# Advanced usage

## Plain playback

The shared runtime views use a generated file, artboard or State Machine
selection; the same concrete catalog path also exposes metadata. Bindings are optional.

**SwiftUI** (link and import `RiveAssetRuntime`):

```swift
RiveAssetView(.openingPanel)
RiveAssetView(.openingPanel.panel.mainControls)
    .resizable()
    .scaledToFit()
```

**Jetpack Compose** (`androidCompose.set(true)`, import
`io.github.alexeymatjuk.riveassets.runtime.RiveAssetView`):

```kotlin
RiveAssetView(RiveAssets.OpeningPanel)
RiveAssetView(RiveAssets.OpeningPanel.Panel.MainControls)
```

Both use authored dimensions and provision a shared Worker by default.
See [Apple view API](apple-view-api.md) and [Android view API](android.md#android-compose-convenience)
for platform layout and playback controls, loading and failure callbacks.

## Ordinary SwiftUI Binding (iOS 14+)

An ordinary `@State` and `Binding` are also fully supported; you do not
need iOS 17's Observation macro or direct model binding. For the same
rating sample as in the README:

```swift
import SwiftUI
import RiveAssetRuntime

struct RatingView: View {
    @State private var rating: Float = 3

    var body: some View {
        VStack {
            RiveAssetView(
                RiveAssets.ratingAnimationAll.simple.stateMachine1
                    .viewModel(\.ratingAnimation)
                    .bind(\.numberStar, to: $rating)
            )
            .resizable()
            .scaledToFit()
            Slider(value: $rating, in: 0...5)
        }
    }
}
```

This is two-way binding, not a deprecated API. For the direct `@Observable`
model/key-path API, UIKit, named instances, supported properties and equivalent
native SDK comparisons, see [typed binding](bindings.md).

## Worker ownership

The Apple shared runtime lazily resolves one process-wide Worker by default.
You may explicitly request it or supply a ready app-owned Worker or dedicated
lazy factory:

```swift
RiveAssetView(.openingPanel, worker: .shared)
RiveAssetView(.openingPanel, worker: .custom(existingWorker))
RiveAssetView(.openingPanel, worker: .custom { try await Worker() })
```

The wrapper captures its selected Worker source for the view lifetime.
Ordinary binding or selection changes do not recreate it. A new SwiftUI
view identity intentionally starts a new lifecycle; UIKit selects the
Worker at initialization. Native SDK `Rive(..., worker: worker)` takes the
explicit Worker.

On Android the default view leases a shared Worker in its active lifecycle
owner; separate generated catalogs use the same runtime module. You can
borrow an app-owned SDK Worker:

```kotlin
val worker = rememberRiveWorker()
RiveAssetView(RiveAssets.OpeningPanel, worker = worker)
```

The owner of an explicit Worker remains responsible for its lifetime. See
[Android Worker ownership](android.md#default-shared-worker).

## Select an artboard or state machine

Given `opening_panel.riv`, artboard `Panel` and state machine `Main controls`:

**Swift**

```swift
// Select the artboard; use its authored default state machine.
AsyncRiveUIViewRepresentable {
    try await Rive(.openingPanel.panel, worker: worker)
}

// Select a specific state machine on the same artboard.
AsyncRiveUIViewRepresentable {
    try await Rive(.openingPanel.panel.mainControls, worker: worker)
}
```

**Kotlin**

```kotlin
// Inside a @Composable, choose one:
Rive(RiveAssets.OpeningPanel.Panel, worker)
Rive(RiveAssets.OpeningPanel.Panel.MainControls, worker)
```

These Android overloads (import `io.github.alexeymatjuk.riveassets.runtime.Rive`) require `androidCompose.set(true)` and a packaged resource; see [Android usage](android.md). A generated path scopes names to their owning file and artboard. Omitted selections use the authored defaults. Identical names within one owner remain in metadata but cannot be selected by an ambiguous name.

Generic code can accept `RiveAssetSelection` for any Apple catalog path or `RiveAssetFileSelection` for a whole file. Use `RiveAssets.allCases` for all file selections, or qualify the generated catalog with its module name when two asset modules use the same symbols.

## Artboard size

The generated path exposes the authored artboard size before loading the SDK. A file path uses its first (default) artboard, a board path uses that board, and a machine path uses its owning board.

```swift
let size = RiveAssets.openingPanel.size // CGSize
let panelSize = RiveAssets.openingPanel.panel.size
let machineSize = RiveAssets.openingPanel.panel.mainControls.size
```

```kotlin
val size = RiveAssets.OpeningPanel.size // RiveSize(width, height)
val panelSize = RiveAssets.OpeningPanel.Panel.size
val machineSize = RiveAssets.OpeningPanel.Panel.MainControls.size
```

## Native SDK file loading

For explicit file creation, data binding or other SDK operations, import `RiveAssetRuntime` and use the generated local source with the stock Swift SDK:

```swift
let file = try await RiveRuntime.File(source: .local(.openingPanel), worker: worker)
let rive = try await Rive(file: file)
```

Remote URLs and already-loaded data use the stock SDK directly:

```swift
let file = try await RiveRuntime.File(source: .url(url), worker: worker)
// Or .data(data)
let rive = try await Rive(file: file)
```

The shared runtime uses the native SDK renderer; it does not implement a replacement player or file cache. See [Rive Apple](https://rive.app/docs/runtimes/apple/apple) and [Rive Android](https://rive.app/docs/runtimes/android/android).

## Inspect metadata

Inspect metadata from the official runtime's typed objects without binding or running the animation. Link/import Apple `RiveAssetCore`, or leave Android Compose disabled for the shared Kotlin core module; no app Rive SDK is required. The same asset selection is also accepted by the runtime when linked.

**Swift**

```swift
let metadata = RiveAssets.openingPanel.metadata
for timeline in metadata.artboards[0].timelines {
    print(timeline.name, timeline.duration)
}
for model in metadata.viewModels {
    print(model.name, model.properties.map(\.name))
}
```

**Kotlin**

```kotlin
val metadata = RiveAssets.OpeningPanel.metadata
metadata.artboards.first().timelines.forEach { println(it.name to it.duration) }
metadata.viewModels.forEach { println(it.name to it.properties.map { property -> property.name }) }
```

Use the matching generated symbol if an alias is configured. The inventory
contains runtime-decoded timelines, State Machine names, and ViewModel
properties with their recognized types. For binding schemas, it also includes
each model's file-level named instances (with indexes and the default flag),
whether a model is global, nested ViewModel references, and custom enum
definitions with their ordered SDK keys.

`Artboard.viewModelIndex` and a nested property's `viewModelIndex` refer to the
file's `viewModels` inventory; a custom enum property's `enumIndex` refers to
`enums`. These are runtime IDs, not names; validate that an index exists before
resolving it. A model's named instances are scoped to that model. The first
listed instance is the default in the pinned runtime; a model may have no
instances. Artboard-local embedded instances are not listed as file-level
presets. An enum's cases are the strings accepted by the runtime, not their
display labels. Empty or duplicate names remain visible in metadata; names
alone may not suffice to select a runtime object.

The inventory does not capture instance values, inspect actual binding paths,
infer commands or interpret State Machine transitions. Use the native SDK to
load the chosen instance and its values, bind data and control playback.

## CLI

Build the standalone CLI from a [source checkout](development.md) with the Rive Runtime submodule initialized (the consumer-facing binary release tag contains the plugin and shared Swift library sources, not the C++ compiler input).

```sh
swift build -c release --product rive-catalog
cli="$(swift build -c release --show-bin-path)/rive-catalog"
"$cli" --format json --output catalog.json one.riv another.riv
"$cli" --format swift --output RiveAsset.generated.swift --config RiveCatalog.json one.riv
```

The CLI reads only the explicit file arguments. JSON and Swift contain the same resource, artboard and machine inventory. Empty metadata arrays mean no matching authored objects. Output is deterministic.

For manual Swift generation, `--swift-bundle module` targets a SwiftPM resource bundle; `--swift-resource-root <directory>` provides a relative bundle path base (repeatable for copied directories). It does not scan that directory. The build plugin sets these automatically.

## Format support

The reader supports Rive v7 using the pinned [official Rive Runtime](development.md#official-rive-metadata-reader). It reports object types the pinned runtime cannot construct, checks ordinary
reader errors, supported format and metadata dimensions/timing, and uses the
runtime's normal typed values and defaults. It is not a raw serialization
inventory or a full animation validator.
