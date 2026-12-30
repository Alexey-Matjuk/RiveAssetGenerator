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

### Published libraries

The plugin declares libraries at its own version using ordinary Gradle
dependency resolution. Use the same release for the plugin, CLI and compiled
libraries; other explicit dependency constraints can affect Gradle's resolved
version. No handwritten runtime boilerplate or per-catalog generated
implementation is needed:

| Artifact (group `io.github.alexey-matjuk`) | Purpose |
| --- | --- |
| `rive-assets-gradle-plugin` | Build-time generation; existing plugin ID unchanged |
| `rive-asset-core` (JVM variant `rive-asset-core-jvm`) | Common typed metadata, paths, keys and model descriptors; no Android or Rive SDK dependency |
| `rive-asset-runtime` (Android AAR) | Optional shared runtime, `RiveAssetView`, bindings, triggers, and native presentation controls; exposes Rive Android SDK 11.17.2 |
| `rive-catalog-cli` | Existing host executable artifacts |

Only `RiveAssets` and the particular asset-specific objects and schema
references are generated into your configured package. Import reusable API
from `io.github.alexeymatjuk.riveassets.core` and, with Compose enabled,
`io.github.alexeymatjuk.riveassets.runtime`. This is a 0.2 migration from the
prior catalog-package-local runtime declarations. Independent catalogs can
share the same runtime and core types without class duplication.

## Migrate from 0.1.x

Use the same `RiveAssets` path for metadata and playback. For example,
replace `RiveAssets.asset_openingPanel.metadata` with
`RiveAssets.OpeningPanel.metadata`; `entries` contains the same asset
singletons, not duplicated inventory objects. The asset-specific generated
package still contains `RiveAssets` and its nested schemas. Move common
type imports to `io.github.alexeymatjuk.riveassets.core` and view, binding,
and playback imports to `io.github.alexeymatjuk.riveassets.runtime`.

Remove `includeMetadata` from any configuration file; complete metadata
is now unconditional. Keep `androidCompose.set(true)` only for modules
using Compose playback. The plugin resolves version-matched core/runtime
libraries and the runtime's Rive SDK; do not depend on generated copies
of the shared runtime.

## Configuration

Discovery follows the target's declared resources, rather than separate catalog folders:

| Target | Discovered `.riv` files |
| --- | --- |
| Kotlin JVM | The `main` source set's resources, including its configured directories and file filters |
| Kotlin Multiplatform (JVM target) | `commonMain.resources`, where the shared generated catalog is compiled |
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

Opt in only from an Android app or library already using the external Kotlin Android and Compose compiler plugins. The generator plugin adds the matching core and runtime libraries; the Android SDK dependency is exposed transitively:

```kotlin
riveAssets {
    androidCompose.set(true)
}

```

The compiled Android runtime `Rive` overloads use the stock SDK `rememberRiveFile`, `rememberArtboardResult`, `rememberStateMachineResult` and `Rive` composable. The plugin adds the matching-version `rive-asset-runtime` AAR when Compose is enabled. It does not replace the SDK renderer, add an extra player, or perform resource-name lookup. For the default generated catalog package `rive.generated`:

```kotlin
import app.rive.Fit
import app.rive.rememberRiveWorker
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import io.github.alexeymatjuk.riveassets.runtime.Rive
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

The shared runtime view is available with or without an explicit worker:

```kotlin
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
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
`RiveAssetView` calls in the same Android lifecycle owner, including across
independently generated catalog packages. The last mounted view releases the shared worker's ownership
reference; SDK resources retain their own references until disposed. Reentering
after all views have left creates a fresh worker. Audio follows the owner's
resumed/paused lifecycle, without stopping audio owned by another SDK worker.
Each view still creates its own artboard, state machine and view-model instance,
so playback and binding values are independent.

Passing an explicit worker borrows it without changing its lifecycle or
ownership; keep that worker alive yourself (for example with the stock
`rememberRiveWorker()`). The standalone `Rive(..., worker)` overloads continue
to take an explicit worker. Sharing is not an unmanaged process-global worker
but can share across independent generated catalog packages in the same active lifecycle.

### Typed trigger listeners

A Rive ViewModel Trigger is a discrete event, not a Boolean or a stateful
value. In Rive Editor, create a Trigger property in the artboard's ViewModel
and configure a listener or state-machine action to fire that property (for
example when the user taps an authored button). Declaring the property alone
does not emit anything.

For the official Rive SDK example asset `font_db_station_sign.riv`, the
`StationSign` model has the named instance `Shibuya` and the authored Next
and Previous buttons fire the `next` and `previous` Trigger properties:

```kotlin
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.material3.Text
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignViewModels
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignInstances
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignProperties
import io.github.alexeymatjuk.riveassets.runtime.viewModel

@Composable
fun StationSign() {
    val nextCount = remember { mutableIntStateOf(0) }

    RiveAssetView(
        RiveAssets.FontDbStationSign.StationSign.StateMachine1
            .viewModel(StationSignViewModels::stationSign, instance = StationSignInstances::shibuya)
            .onTrigger(StationSignProperties::next) { nextCount.intValue++ }
            .onTrigger(StationSignProperties::previous) { nextCount.intValue-- }
    )
    Text("Station steps: ${nextCount.intValue}")
}
```

For a nested model property such as `Child/Dismissed`, the same generated
property-reference syntax uses a flattened symbol (for example
`.onTrigger(ChestProperties::childDismissed) { ... }`). The native SDK still
receives the exact slash-delimited path. A trigger-only configuration is valid;
`.onTrigger(...)` also composes with normal `.bind(...)` value bindings in
either order. Supplying another model's key or a non-trigger property to
`onTrigger` is a compile-time error. There is no synthetic initial callback
and repeated events are not deduplicated. The latest listener for the same
property replaces the earlier one without a second native subscription.
Every finite generated trigger path of the selected model is subscribed once
before playback begins, even if a callback is not yet assigned. Keeping these
subscriptions alive drains native events while their callbacks are absent;
assigning or re-enabling a handler does not replay disabled events or restart
native listening. This has a fixed subscription cost per authored exposed
trigger. Changing or removing a listener does not reload the animation; the
subscriptions are cancelled with their native ViewModel instance. The SDK's
own finite event buffers still apply under very high burst rates; dispatch
uses the current handler when an event is delivered, not a native firing
timestamp (the SDK exposes `Unit`, without timestamps).
`onTrigger` observes events fired in Rive; it does not fire the Trigger.

The corresponding native SDK API is
[`ViewModelInstance.getTriggerFlow`](https://github.com/rive-app/rive-android/blob/11.17.2/kotlin/src/main/kotlin/app/rive/ViewModelInstance.kt).
See the official
[station-sign example](https://github.com/rive-app/rive-android/blob/11.17.2/app/src/main/java/app/rive/runtime/example/ComposeFontBindingActivity.kt).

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
import io.github.alexeymatjuk.riveassets.runtime.LocalRiveFrameRate
import io.github.alexeymatjuk.riveassets.runtime.LocalRivePaused
import io.github.alexeymatjuk.riveassets.runtime.LocalRiveRespectReducedMotion
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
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

JVM, KMP/JVM, and Android metadata-only modules automatically use `rive-asset-core` (portable metadata and typed descriptors, no Android, Rive SDK, or Compose dependencies). They do not get the Android runtime when `androidCompose` is off.

See [typed bindings and native comparisons](bindings.md), [advanced paths and metadata](advanced.md), [Rive Android](https://rive.app/docs/runtimes/android/android), and [Rive Android API](https://api-docs.rive.app/android/latest/).

## Host executable

The plugin resolves `io.github.alexey-matjuk:rive-catalog-cli:<plugin-version>:<host>@zip` for:

- `macos-aarch64`
- `macos-x86_64`
- `linux-x86_64`

For other hosts or local development, supply a CLI matching the plugin version using `riveAssets.executable`, the `riveCatalogExecutable` Gradle property or the `RIVE_CATALOG_EXECUTABLE` environment variable.

## Compatibility

The Android runtime supports Android 5.0 (API 21) and newer, matching
the pinned [Rive SDK](https://github.com/rive-app/rive-android/blob/11.17.2/kotlin/build.gradle.kts#L53-L55).
An isolated API 21 consumer compiled, ran its binding synchronization unit
tests, and packaged a verified minSdk 21 APK. The runnable rating example
uses minSdk 23; it and separate trigger-delivery probes were exercised on
an API 36 emulator, not a physical API 21 device.
The Gradle plugin requires JDK 17+; JDK 21 and compileSdk 36 were used
for the Android build verification.

Tested: Gradle 8.14.1 / Kotlin JVM 2.2.21, and AGP 8.13.2 / Kotlin Android and Compose 2.1.20 / Rive Android 11.17.2. Kotlin Multiplatform 2.2.21 commonMain discovery and compilation is verified with a JVM target. The compiled core currently publishes KMP metadata and the JVM variant (also used by Android); other Native/JS/Wasm variants are not published. The previous source-only catalog could be consumed by additional unverified KMP targets; they now require a published core variant and are outside this release's tested scope. The Compose adapter does not support KMP or AGP 9 built-in Kotlin.

[Development and release](development.md)
