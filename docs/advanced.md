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

## Artboard size

The generated path exposes the authored artboard size before loading the SDK, including when extended metadata is off. A file path uses its first (default) artboard, a board path uses that board, and a machine path uses its owning board.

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

With [`includeMetadata: true`](configuration.md) in the configuration, inspect the authored data without binding or running the animation.

**Swift**

```swift
let metadata = RiveAsset.openingPanel.metadata
let routes = metadata.artboards[0].machines[0].numericRoutes
for route in routes {
    print(route.value, route.numberPropertyName ?? "unresolved")
}
```

**Kotlin**

```kotlin
val asset = RiveAssets.asset_openingPanel
val routes = asset.metadata.artboards.first().stateMachines.first().numericRoutes
routes.forEach { println(it.value to it.numberPropertyName) }
```

Use the matching generated symbol if an alias is configured. Direct, unambiguous root bindings expose optional property names and aligned trigger names alongside the raw index paths. Nested, relative/name-based, converted, ambiguous or otherwise unsupported bindings stay unresolved. Numeric routes describe observed equality transitions, not guaranteed executable commands; runtime bindings and other conditions still matter.

## CLI

Build the standalone CLI from a [source checkout](development.md) with the Rive Runtime submodule initialized (the binary release tag contains the plugin only).

```sh
swift build -c release --product rive-catalog
cli="$(swift build -c release --show-bin-path)/rive-catalog"
"$cli" --format json --output catalog.json one.riv another.riv
"$cli" --format swift --output RiveAsset.generated.swift --config RiveCatalog.json one.riv
```

The CLI reads only the explicit file arguments. JSON and Swift contain the same resource, artboard and machine inventory. Use `includeMetadata: true` in the configuration for details. The `includesMetadata` flag distinguishes an omitted inventory from an empty one. Output is deterministic.

For manual Swift generation, `--swift-bundle module` targets a SwiftPM resource bundle; `--swift-resource-root <directory>` provides a relative bundle path base (repeatable for copied directories). It does not scan that directory. The build plugin sets these automatically.

## Format support

The reader supports Rive v7 using the pinned [official Rive Runtime](development.md#official-rive-metadata-reader). It reports object types that the pinned runtime cannot construct and rejects unsupported encodings. Numeric routes describe direct view-model equality transitions, not a complete state-machine interpreter.
