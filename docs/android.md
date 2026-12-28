# Gradle and Android

Generates Kotlin resource types and metadata during the consuming build.

## Installation

Use a published release version. Add Maven Central to plugin resolution and dependencies in `settings.gradle.kts`:

```kotlin
pluginManagement {
    repositories {
        mavenCentral()
        google()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        mavenCentral()
        google()
    }
}
```

In your consuming module:

```kotlin
plugins {
    id("io.github.alexey-matjuk.rive-assets") version "<version>"
}

riveAssets {
    packageName.set("com.example.generated")
}
```

## Configuration

Discovery follows the target's declared resources, rather than separate catalog folders:

| Target | Discovered `.riv` files |
| --- | --- |
| Kotlin JVM | The `main` source set's resources, including its configured directories and file filters |
| Kotlin Multiplatform | `commonMain.resources`, where the shared generated catalog is compiled |
| Kotlin Android | Declared `main` unqualified `res/raw/*.riv` and nested `assets/**/*.riv` |

Use the ordinary target resource DSL to add or change resource directories. Test sources, arbitrary folders and target-specific KMP resources are not part of the shared catalog. Android uses native raw resources/assets only, not Java classpath resources; standard discovery is the same whether or not the Compose adapter is enabled. The source API is not an enumeration of the final merged/processed bundle.

An optional module-root `RiveCatalog.json` contains only `aliases` and `includeMetadata` (off by default). The `generateRiveCatalog` task runs automatically before Kotlin compilation and tracks the resource, config and CLI inputs. You can select a different config file with `riveAssets.configFile`, but resource paths always come from the target.

See [catalog configuration](configuration.md).

For `my-animation.riv`:

```kotlin
import com.example.generated.RiveAssets

val asset = RiveAssets.asset_myAnimation
val board = asset.metadata.artboards.first()
val resourceName = asset.resource
// With includeMetadata: true:
val duration = board.timelines.first().duration
```

Use `RiveAssets.entries` for all generated assets.

## Scoped playback paths

The plugin generates a single typed path for a local file, its artboard and its state machine. Given `opening_panel.riv`, artboard `Panel` and state machine `Main controls`:

```kotlin
val file = RiveAssets.OpeningPanel                     // authored defaults
val board = RiveAssets.OpeningPanel.Panel              // default state machine on Panel
val machine = RiveAssets.OpeningPanel.Panel.MainControls
```

Each is an immutable `RivePath` with `resource`, `artboardName` and `stateMachineName`. The names are scoped to their owner; omitted selections are `null`, so the runtime chooses its authored defaults. Distinct names that normalize to the same Kotlin symbol, or that collide with a reserved Kotlin/catalog name, get deterministic numeric suffixes (for example `String_2`). Ambiguous identical names in the same owner remain in metadata, but their named path is unavailable with a compile-time diagnostic. Rename those objects in Rive to select them by name.

## Android Compose convenience

Opt in only from an Android app or library already using the external Kotlin Android and Compose compiler plugins. Your module owns the Rive SDK dependency:

```kotlin
riveAssets {
    androidCompose.set(true)
}

dependencies {
    implementation("app.rive:rive-android:11.17.2")
}
```

The generated `Rive` overloads use the stock SDK `rememberRiveFile`, `rememberArtboardResult`, `rememberStateMachineResult` and `Rive` composable. No extra player, cache, runtime dependency or resource-name lookup is installed. For the default generated package `rive.generated`:

```kotlin
import app.rive.Fit
import app.rive.rememberRiveWorker
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import rive.generated.Rive
import rive.generated.RiveAssets
import com.example.app.R // your Android namespace

@Composable
fun OpeningPanel() {
    val worker = rememberRiveWorker()
    Rive(R.raw.opening_panel, worker)
    Rive(RiveAssets.OpeningPanel, worker)
    Rive(RiveAssets.OpeningPanel.Panel.MainControls, worker,
        modifier = Modifier, playing = true, fit = Fit.Contain())
}
```

The raw-ID overload uses authored defaults. Generated paths keep their own packaged file and optionally select its artboard and state machine. `playing`, `modifier` and `fit` forward to the stock Rive composable; alignment is part of `Fit`. Optional `loading` and `error` composable slots handle asynchronous resource loading, including explicit artboard/state-machine failures. Loading is empty by default; the default error slot throws the underlying failure rather than hiding it. Supply your own UI if preferred. Render-time errors follow the stock SDK.

For known unqualified `raw/*.riv`, the generated path holds a direct namespace-qualified `R.raw` reference, visible to Android resource tooling. Main `assets/**/*.riv` use their generated relative asset path with the Android `AssetManager` read on the IO dispatcher and SDK `RiveFileSource.Bytes`; Compose cancels the read when the source changes or leaves composition. No caller-supplied resource ID is paired with a generated path.

Discovery applies Android's default AAPT basename ignore rules, the `ANDROID_AAPT_IGNORE` environment setting, declared asset ignore patterns and standard Gradle excludes, conservatively ignoring hidden paths. Symbolic links inside declared packaging roots and conflicting production source-set or resource-qualifier overlays are rejected rather than silently selecting different animation bytes for one typed path. Variant-generated resources, qualifier-only resources, and variant-only resources are not enumerated. The check covers the declaring module's source sets, not downstream library overlays, shrinker decisions or final processed/merged bundle contents.

JVM, KMP, and Android metadata-only modules keep the ordinary dependency-free catalog when `androidCompose` is off.

See [advanced paths and metadata](advanced.md), [Rive Android](https://rive.app/docs/runtimes/android/android), and [Rive Android API](https://api-docs.rive.app/android/latest/).

## Host executable

The plugin resolves `io.github.alexey-matjuk:rive-catalog-cli:<plugin-version>:<host>@zip` for:

- `macos-aarch64`
- `macos-x86_64`
- `linux-x86_64`

For other hosts or local development, supply a CLI matching the plugin version using `riveAssets.executable`, the `riveCatalogExecutable` Gradle property or the `RIVE_CATALOG_EXECUTABLE` environment variable.

## Compatibility

Tested: Gradle 8.14.1 / Kotlin JVM 2.2.21, and AGP 8.13.2 / Kotlin Android and Compose 2.1.20 / Rive Android 11.17.2. Kotlin Multiplatform 2.2.21 commonMain discovery is verified with a JVM target; other KMP targets are unverified. The Compose adapter does not support KMP or AGP 9 built-in Kotlin.

[Development and release](development.md)
