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

An optional module-root `RiveCatalog.json` contains only `aliases`. Full metadata is always generated. The `generateRiveCatalog` task runs automatically before Kotlin compilation and tracks the resource, config and CLI inputs. You can select a different config file with `riveAssets.configFile`, but resource paths always come from the target.

See [catalog configuration](configuration.md).

For `my-animation.riv`:

```kotlin
import com.example.generated.RiveAssets

val asset = RiveAssets.MyAnimation
val board = asset.metadata.artboards.first()
val resourceName = asset.resource
// Metadata inventory:
val duration = board.timelines.first().duration
```

Use `RiveAssets.entries` for all generated assets. Each entry is the same concrete file singleton used for typed playback; there is no separate metadata-only asset alias.

## Scoped playback paths

The plugin generates a single typed path for a local file, its artboard and its state machine. Given `opening_panel.riv`, artboard `Panel` and state machine `Main controls`:

```kotlin
val file = RiveAssets.OpeningPanel                     // authored defaults
val board = RiveAssets.OpeningPanel.Panel              // default state machine on Panel
val machine = RiveAssets.OpeningPanel.Panel.MainControls
```

Each is an immutable `RivePath` with `resource`, `artboardName` and `stateMachineName`. Each concrete object exposes its own `metadata`; the board and state machine refer to their owning `asset`, and the state machine also refers to its `artboard`. The names are scoped to their owner; omitted selections are `null`, so the runtime chooses its authored defaults. Distinct names that normalize to the same Kotlin symbol, or that collide with a reserved Kotlin/catalog name, get deterministic numeric suffixes (for example `String_2`). Ambiguous identical names in the same owner remain in metadata, but their named path is unavailable with a compile-time diagnostic. Rename those objects in Rive to select them by name.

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

### Default shared Worker

The generated view is available with or without an explicit worker:

```kotlin
import rive.generated.RiveAssetView
import rive.generated.RiveAssets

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
`RiveAssetView` calls in the same Android lifecycle owner and generated
catalog package. The last mounted view releases the shared worker's ownership
reference; SDK resources retain their own references until disposed. Reentering
after all views have left creates a fresh worker. Audio follows the owner's
resumed/paused lifecycle, without stopping audio owned by another SDK worker.
Each view still creates its own artboard, state machine and view-model instance,
so playback and binding values are independent.

Passing an explicit worker borrows it without changing its lifecycle or
ownership; keep that worker alive yourself (for example with the stock
`rememberRiveWorker()`). The standalone `Rive(..., worker)` overloads continue
to take an explicit worker. Sharing is not an unmanaged process-global worker
and does not cross independent generated catalog packages.

### Presentation and layout

`RiveAssetView` uses the authored artboard width and height as its default
Compose dp size, including during loading or an error. The caller's ordinary
`Modifier` and parent constraints override that natural size: use
`Modifier.size(...)`, `fillMaxWidth().aspectRatio(...)`, or other Compose
layout modifiers to resize it. In a scroll container an unbounded axis keeps
the corresponding natural dimension. If an artboard has no positive finite
dimensions, the parent supplies the layout constraints instead.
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
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.layout.size
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.rive.RiveFrameRate
import rive.generated.LocalRiveFrameRate
import rive.generated.LocalRivePaused
import rive.generated.LocalRiveRespectReducedMotion
import rive.generated.RiveAssetView
import rive.generated.RiveAssets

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
