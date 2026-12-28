# RiveAssetGenerator

Generates typed Swift and Kotlin resource and playback paths from `.riv` files, with optional timeline and binding metadata.

## Setup

**SwiftPM / Xcode** (Swift 6.2+, macOS 14+)

```swift
.package(
    url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator.git",
    exact: "<version>"
)
```

Attach `RiveCatalogPlugin` to your target in Xcode under **Run Build Tool Plug-ins**, or in SwiftPM:

```swift
.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")
```

Use a published release version and Xcode's normal plugin approval.

**Gradle / Android**

```kotlin
plugins {
    id("io.github.alexey-matjuk.rive-assets") version "<version>"
}

riveAssets {
    androidCompose.set(true)
}
```

Add Maven Central to plugin resolution as shown in [Android setup](docs/android.md), and add the native Rive SDK to your app.

## Usage

Add `opening_panel.riv` to your consuming target’s resources.

**Swift**

```swift
import RiveRuntime

let worker = try await Worker() // Create once and reuse.

AsyncRiveUIViewRepresentable {
    try await Rive(.openingPanel, worker: worker)
}
```

**Kotlin**

Put the file in `src/main/res/raw/opening_panel.riv`.

```kotlin
import app.rive.rememberRiveWorker
import rive.generated.Rive
import rive.generated.RiveAssets

// Inside a @Composable:
val worker = rememberRiveWorker()
Rive(RiveAssets.OpeningPanel, worker)
// Or: Rive(R.raw.opening_panel, worker)
```

See [advanced usage](docs/advanced.md) to select a specific artboard or state machine, inspect metadata, and use native SDK sources.

## Configuration

The build tools discover Rive files from the target’s declared resources. An optional `RiveCatalog.json` controls aliases and extended metadata:

```json
{
  "aliases": { "opening_panel": "welcomePanel" },
  "includeMetadata": true
}
```

See [configuration](docs/configuration.md) for defaults and resource discovery.

## License

[MIT](LICENSE). The host-side official Rive core retains the [Rive and Skia notices](LICENSE.Rive); Linux host archives include [static SDK notices](LICENSE.StaticSDK). Independent project, not affiliated with Rive Inc.

[Development](docs/development.md)
