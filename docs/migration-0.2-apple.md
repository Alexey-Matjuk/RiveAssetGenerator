# Migrating Apple code to 0.2

The generated Apple catalog now uses a single tree of concrete asset,
artboard and State Machine types. The same path is used for native playback,
metadata inspection and typed data binding. No separate raw enum or reference
type hierarchy is generated.

| 0.1 | 0.2 |
| --- | --- |
| `RiveAsset.openingPanel` | `RiveAssets.openingPanel` |
| `RiveArtboardReference.openingPanel.panel` | `RiveAssets.openingPanel.panel` |
| `RiveStateMachineReference.openingPanel.panel.main` | `RiveAssets.openingPanel.panel.main` |
| `RiveAsset.allCases.map(\.rawValue)` | `RiveAssets.allCases.map(\.resourceName)` |

Attach the build plugin and add the `RiveAssetRuntime` product to the
target containing the Rive resources. Import `RiveAssetRuntime` in code
using playback or bindings; it provides the shared views and official SDK.
For metadata-only targets link and import `RiveAssetCore` instead.
The generated target now contains only asset-specific declarations; common
runtime source is compiled once in its own module.

The native SDK convenience calls are unchanged:

```swift
try await Rive(.openingPanel, worker: worker)
try await Rive(.openingPanel.panel, worker: worker)
try await Rive(.openingPanel.panel.main, worker: worker)
let file = try await RiveRuntime.File(source: .local(.openingPanel), worker: worker)
```

For typed binding, choose the generated path and authored primary ViewModel:

```swift
RiveAssetView(
    RiveAssets.openingPanel.panel.main
        .viewModel(\.controls, instance: \.closed)
        .bind(\.progress, to: $progress)
)
```

The same configuration can be passed to `RiveAssetUIView` where UIKit is
available. Both views lazily share one process-wide worker by default. To use
a ready native Worker, pass `worker: .custom(worker)`. To create a dedicated
worker for a view, pass `worker: .custom { try await Worker() }`. Normal state and asset selection changes do not recreate the worker. A new
SwiftUI view identity (for example, using SwiftUI’s `.id(...)`) starts a new
worker lifecycle. UIKit’s worker is fixed at initialization; configure changes
only the asset or binding configuration. ViewModel, instance
and property names above depend on the actual
file; the generator does not create missing data-binding declarations.

Generic code can accept `RiveAssetSelection` for any asset, artboard or
State Machine path, or `RiveAssetFileSelection` when only a whole file is
valid. `resourceName`, `metadata`, `size`, `artboardName` and
`stateMachineName` are available without linking RiveRuntime; names for
default (not explicitly selected) artboards and State Machines are nil.
`RiveAssets.allCases` is the heterogeneous file inventory, not a separate
set of reference objects.

If two generated resource modules use the same names, qualify the
asset: `ChestAssets.RiveAssets.openingPanel`. Both native loading and
generated views resolve the resource in its owning target's bundle.

Remove the obsolete `includeMetadata` configuration key; metadata is now
always included. See [Apple platform support](apple-platform-support.md)
for playback and binding compatibility.
