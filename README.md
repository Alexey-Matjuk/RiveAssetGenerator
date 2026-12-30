# RiveAssetGenerator

[![CI](https://github.com/Alexey-Matjuk/RiveAssetGenerator/actions/workflows/native-metadata.yml/badge.svg?branch=main)](https://github.com/Alexey-Matjuk/RiveAssetGenerator/actions/workflows/native-metadata.yml?query=branch%3Amain)
![Target platforms: Apple · Android](https://img.shields.io/badge/Target%20platforms-Apple%20%C2%B7%20Android-blue)
![Generator hosts: macOS · Linux](https://img.shields.io/badge/Generator%20hosts-macOS%20%C2%B7%20Linux-blue)
![Swift: 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)
![Kotlin tested: 2.1 / 2.2](https://img.shields.io/badge/Kotlin-2.1%20%2F%202.2-7F52FF?logo=kotlin&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Use Rive animations like typed resources. Generate Swift and Kotlin asset, artboard, state-machine and ViewModel references at build time. Bind your app's state to the generated typed properties.

## Quick Start

Add [rating_animation_all.riv](Examples/Android/app/src/main/res/raw/rating_animation_all.riv) to your target's resources (Android: `src/main/res/raw/`). Full metadata is generated automatically; no configuration file is required.

The animation, native slider and app model/state share one value in both directions. Generated references are scoped to the asset; no property-name strings or caller-managed Rive sessions are needed.

**SwiftUI (iOS 17+, Observation)**

```swift
import Observation
import RiveAssetRuntime
import SwiftUI

@Observable
final class RatingModel {
    var rating: Float = 3
}

struct RatingView: View {
    @State private var model = RatingModel()

    var body: some View {
        @Bindable var model = model
        VStack {
            RiveAssetView(
                RiveAssets.ratingAnimationAll.simple.stateMachine1
                    .viewModel(\.ratingAnimation)
                    .bind(\.numberStar, to: model, at: \.rating)
            )
            .resizable()
            .scaledToFit()
            Slider(value: $model.rating, in: 0...5)
        }
    }
}
```

The shared view resolves a Worker lazily and binds the app's ordinary Swift Observation model by key path.

**Android (Jetpack Compose)**

```kotlin
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Slider
import androidx.compose.ui.Modifier
import androidx.compose.runtime.*
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationProperties
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationViewModels
import io.github.alexeymatjuk.riveassets.runtime.viewModel

@Composable
fun RatingView() {
    val rating = remember { mutableFloatStateOf(3f) }
    val scene = RiveAssets.RatingAnimationAll.Simple.StateMachine1
    Column {
        RiveAssetView(
            scene
                .viewModel(RatingAnimationViewModels::ratingAnimation)
                .bind(RatingAnimationProperties::numberStar, to = rating),
            modifier = Modifier.fillMaxWidth().aspectRatio((scene.size.width / scene.size.height).toFloat())
        )
        Slider(value = rating.floatValue,
            onValueChange = { rating.floatValue = it }, valueRange = 0f..5f)
    }
}
```

## Installation

### Apple Platforms

#### Requirements

| App platform | Playback / SwiftUI Binding | Direct Observation model binding |
| --- | ---: | ---: |
| iOS / iPadOS | 14+ | 17+ |
| macOS | 13.1+ | 14+ |
| tvOS | 16+ | 17+ |
| visionOS | 1+ | 1+ |
| Mac Catalyst | 14+ | 17+ |

- Rive Apple SDK 6.32.1 (provided by the runtime product); UIKit facade on UIKit platforms, AppKit-backed SwiftUI on macOS. See [Apple platform support](docs/apple-platform-support.md) for compile verification and limitations.
- Build tools: Swift 6.2+, [Xcode 26+](https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes) for Apple apps. Xcode 26 requires macOS 15.6+ on its **host** (later versions have their own host requirements); this is separate from the app deployment floors above. Verified with Xcode 27.3. Released generator CLI hosts: macOS arm64/x86_64 and Linux x86_64.

#### SwiftPM / Xcode

```swift
.package(
    url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator.git",
    exact: "<version>"
)
```

In Xcode, add the `RiveAssetRuntime` product and attach `RiveCatalogPlugin` under **Run Build Tool Plug-ins** to the resource-owning target. In SwiftPM, add these entries to the target's dependencies and plugins, respectively:

```swift
// Target dependencies:
.product(name: "RiveAssetRuntime", package: "RiveAssetGenerator")
// Target plugins:
.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")
```

To inspect metadata without the SDK, link `RiveAssetCore` instead.

Use a published release version and Xcode's normal plugin approval.

### Android

#### Requirements

- App: Android 5.0+ (API 21; [Rive Android 11.17.2 SDK](https://github.com/rive-app/rive-android/blob/11.17.2/kotlin/build.gradle.kts#L53-L55)). API 21 consumer build/package verified; the runnable rating example sets minSdk 23 and was exercised on an API 36 emulator. Separate trigger delivery tests also ran there. No device-rendering claim at API 21.
- Build tools: JDK 17+; tested Gradle 8.14.1, AGP 8.13.2, Kotlin Android/Compose 2.1.20, compileSdk 36, JDK 21. Kotlin JVM/KMP metadata-only generation tested with Kotlin 2.2.21.
- Generator CLI hosts: macOS arm64/x86_64 or Linux x86_64. JVM/KMP metadata-only catalogs do not link the Rive SDK (KMP JVM target verified; Native, JS and Wasm variants are not published). See [Android compatibility](docs/android.md#compatibility) for the verified Kotlin targets.

#### Gradle / Maven Central

Add Maven Central to plugin resolution and apply your Android/Compose plugins as shown in [Android setup](docs/android.md). In the consuming module:

```kotlin
plugins {
    id("io.github.alexey-matjuk.rive-assets") version "<version>"
}

riveAssets {
    androidCompose.set(true)
}
```

The plugin adds a version-matched `rive-asset-core` dependency and, only when Compose is enabled, `rive-asset-runtime` (which includes Rive Android). Leave the opt-in off for metadata-only targets.

## Advanced Usage & Examples

- [Advanced usage](docs/advanced.md) — plain playback, ordinary SwiftUI Binding (iOS 14+), scoped references and native SDK access.
- [Typed bindings and native comparisons](docs/bindings.md) — UIKit, named presets, supported properties and complete paired examples.
- [Apple view API](docs/apple-view-api.md) and [Android view API](docs/android.md#android-compose-convenience) — sizing, shared workers, playback policies, loading/errors and trigger listeners.
- [Catalog configuration](docs/configuration.md) — aliases and resource discovery.
- Runnable examples: [iOS (SwiftUI Binding, SwiftUI Observation and UIKit)](Examples/iOS/README.md) and [Android (Compose)](Examples/Android/README.md).

**Upgrading from 0.1.x?** Remove `includeMetadata` from configuration files and migrate old asset/reference types to the unified `RiveAssets` catalog. See [Apple migration](docs/migration-0.2-apple.md) and [Android migration](docs/android.md#migrate-from-01x).

## Development & releases

[Contributor checks, smoke tests and release workflow](docs/development.md).

## License

[MIT](LICENSE). The host-side official Rive core retains the [Rive and Skia notices](LICENSE.Rive); Linux host archives include [static SDK notices](LICENSE.StaticSDK). Independent project, not affiliated with Rive Inc.
