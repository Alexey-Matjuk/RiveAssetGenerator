# Advanced usage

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

These Android overloads require `androidCompose.set(true)` and a packaged resource; see [Android usage](android.md). A generated path scopes names to their owning file and artboard. Omitted selections use the authored defaults. Identical names within one owner remain in metadata but cannot be selected by an ambiguous name.

Generic code can accept `RiveAssetSelection` for any Apple catalog path or `RiveAssetFileSelection` for a whole file. Use `RiveAssets.allCases` for all file selections, or qualify the generated catalog with its module name when two asset modules use the same symbols.

## Artboard size

The generated path exposes the authored artboard size before loading the SDK. A file path uses its first (default) artboard, a board path uses that board, and a machine path uses its owning board.

```swift
let size = RiveAsset.openingPanel.size // CGSize
let panelSize = RiveArtboardReference.openingPanel.panel.size
let machineSize = RiveStateMachineReference.openingPanel.panel.mainControls.size
```

```kotlin
val size = RiveAssets.OpeningPanel.size // RiveSize(width, height)
val panelSize = RiveAssets.OpeningPanel.Panel.size
val machineSize = RiveAssets.OpeningPanel.Panel.MainControls.size
```

## Native SDK file loading

For explicit file creation, data binding or other SDK operations, use the generated local source with the stock Swift SDK:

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

The generator does not implement a player or cache. See [Rive Apple](https://rive.app/docs/runtimes/apple/apple) and [Rive Android](https://rive.app/docs/runtimes/android/android).

## Inspect metadata

Inspect metadata from the official runtime's typed objects without binding or running the animation.

**Swift**

```swift
let metadata = RiveAsset.openingPanel.metadata
for timeline in metadata.artboards[0].timelines {
    print(timeline.name, timeline.duration)
}
for model in metadata.viewModels {
    print(model.name, model.properties.map(\.name))
}
```

**Kotlin**

```kotlin
val metadata = RiveAssets.asset_openingPanel.metadata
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

Build the standalone CLI from a [source checkout](development.md) with the Rive Runtime submodule initialized (the binary release tag contains the plugin only).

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
