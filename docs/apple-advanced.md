# Apple Advanced

See [Apple platform support](apple-platform-support.md) for deployment requirements. The [catalog guide](catalog.md) explains metadata semantics and standalone extraction.

## Select an artboard or state machine

Given `opening_panel.riv`, artboard `Panel` and state machine `Main controls`:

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

A generated path scopes names to their owning file and artboard. Omitted selections use authored defaults; ambiguous names remain in metadata but cannot be selected by an ambiguous name.

Generic code can accept `RiveAssetSelection` for any Apple catalog path or `RiveAssetFileSelection` for a whole file. Use `RiveAssets.allCases` for all file selections, or qualify the catalog with its module name when two asset modules use the same symbols.

## Artboard size

The authored size is available before loading the SDK. A file path uses its first/default artboard, and a machine path uses its owning board.

```swift
let size = RiveAssets.openingPanel.size // CGSize
let panelSize = RiveAssets.openingPanel.panel.size
let machineSize = RiveAssets.openingPanel.panel.mainControls.size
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

The shared loader uses the native SDK. See [Rive Apple](https://rive.app/docs/runtimes/apple/apple).

## Inspect metadata

Link and import `RiveAssetCore` for catalog metadata without the Rive SDK, or use the same selection with `RiveAssetRuntime` for playback.

```swift
let metadata = RiveAssets.openingPanel.metadata
for timeline in metadata.artboards[0].timelines {
    print(timeline.name, timeline.duration)
}
for model in metadata.viewModels {
    print(model.name, model.properties.map(\.name))
}
```

See [catalog metadata](catalog.md#metadata-inventory) for field meanings and limitations.

## Manual Swift generation

Build the [standalone host CLI](catalog.md#cli), then generate Swift for explicit file inputs:

```sh
"$cli" --format swift --output RiveAsset.generated.swift --config RiveCatalog.json one.riv
```

For manual Swift generation, `--swift-bundle module` targets a SwiftPM resource bundle; `--swift-resource-root <directory>` provides a relative bundle path base (repeatable for copied directories). It does not scan that directory. The build plugin sets these automatically.

- [Typed Trigger listeners](apple-triggers.md)
