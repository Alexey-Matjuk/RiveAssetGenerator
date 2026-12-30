# RiveAssetGenerator

[![CI](https://github.com/Alexey-Matjuk/RiveAssetGenerator/actions/workflows/native-metadata.yml/badge.svg?branch=main)](https://github.com/Alexey-Matjuk/RiveAssetGenerator/actions/workflows/native-metadata.yml?query=branch%3Amain)
![Build platforms: macOS / Linux](https://img.shields.io/badge/Platforms-macOS%20%2F%20Linux-blue)
![Swift: 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)
![Kotlin tested: 2.1 / 2.2](https://img.shields.io/badge/Kotlin-2.1%20%2F%202.2-7F52FF?logo=kotlin&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Use Rive animations like typed resources. Generate Swift and Kotlin file,
artboard and state-machine paths at build time instead of passing strings.
Generated metadata exposes timeline and ViewModel details.

## Setup

**SwiftPM / Xcode** (Swift 6.2+ on a supported build host)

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

Apple app deployment targets follow the official Rive SDK (6.32.1):

| Platform | Playback / SwiftUI Binding | Observation model binding |
| --- | --- | --- |
| iOS / iPadOS | 14.0 | 17.0 |
| macOS | 13.1 | 14.0 |
| tvOS | 16.0 | 17.0 |
| visionOS | 1.0 | 1.0 |
| Mac Catalyst | 14.0 | 17.0 |

The app deployment target is distinct from the build host's Swift/Xcode requirements.
See [Apple platform support](docs/apple-platform-support.md) for native UIKit availability and verification.

**Gradle / Android**

```kotlin
plugins {
    id("io.github.alexey-matjuk.rive-assets") version "<version>"
}

riveAssets {
    androidCompose.set(true)
}
```

Add Maven Central to plugin resolution and dependencies as shown in
[Android setup](docs/android.md). The plugin adds the matching compiled core
library and, with Compose enabled, the Android runtime (including its Rive SDK
dependency). Android runtime minSdk is **21 (Android 5.0)**; the metadata-only
core is available for Kotlin/JVM and KMP JVM without Android or the Rive SDK.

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
import io.github.alexeymatjuk.riveassets.runtime.Rive
import rive.generated.RiveAssets

// Inside a @Composable:
val worker = rememberRiveWorker()
Rive(RiveAssets.OpeningPanel, worker)
// Or: Rive(R.raw.opening_panel, worker)
```

See [advanced usage](docs/advanced.md) to select a specific artboard or state machine, inspect metadata, and use native SDK sources.

## Configuration

The build tools discover Rive files from the target’s declared resources. An optional `RiveCatalog.json` controls aliases; metadata is always collected:

```json
{
  "aliases": { "opening_panel": "welcomePanel" }
}
```

See [configuration](docs/configuration.md) for defaults and resource discovery.

## Development & releases

[Contributor checks, smoke tests and release workflow](docs/development.md).

## License

[MIT](LICENSE). The host-side official Rive core retains the [Rive and Skia notices](LICENSE.Rive); Linux host archives include [static SDK notices](LICENSE.StaticSDK). Independent project, not affiliated with Rive Inc.
