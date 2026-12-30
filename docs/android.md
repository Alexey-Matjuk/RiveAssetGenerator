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
```

### Published libraries

The plugin declares libraries at its own version using ordinary Gradle
dependency resolution. Use the same release for the plugin, CLI and compiled
libraries; other explicit dependency constraints can affect Gradle's resolved
version. No handwritten runtime boilerplate or per-catalog generated
implementation is needed:

| Artifact (group `io.github.alexey-matjuk`) | Purpose |
| --- | --- |
| `rive-assets-gradle-plugin` | Build-time generation |
| `rive-asset-core` (JVM variant `rive-asset-core-jvm`) | Common typed metadata, paths, keys and model descriptors; no Android or Rive SDK dependency |
| `rive-asset-runtime` (Android AAR) | Optional shared runtime, `RiveAssetView`, bindings, triggers, and native presentation controls; exposes Rive Android SDK 11.17.2 |
| `rive-catalog-cli` | Host executable artifacts |

Only `RiveAssets` and the particular asset-specific objects and schema
references are generated into your configured package. Import reusable API
from `io.github.alexeymatjuk.riveassets.core` and, with Compose enabled,
`io.github.alexeymatjuk.riveassets.runtime`. Independent catalogs can
share the same runtime and core types without class duplication.

See [catalog configuration](configuration.md) for aliases, Gradle options and resource discovery.

## Advanced usage

See [Android Advanced](android-advanced.md) for catalog access, playback, resource loading and Compose APIs.

## Host executable

The plugin resolves `io.github.alexey-matjuk:rive-catalog-cli:<plugin-version>:<host>@zip` for:

- `macos-aarch64`
- `macos-x86_64`
- `linux-x86_64`

For an executable override, see [Gradle options](configuration.md#gradle-options).

## Compatibility

The Android runtime supports Android 5.0 (API 21) and newer, matching
the pinned [Rive SDK](https://github.com/rive-app/rive-android/blob/11.17.2/kotlin/build.gradle.kts#L53-L55).
An isolated API 21 consumer compiled, ran its binding synchronization unit
tests, and packaged a verified minSdk 21 APK. The runnable rating example
uses minSdk 23; it and separate trigger-delivery probes were exercised on
an API 36 emulator, not a physical API 21 device.
The Gradle plugin requires JDK 17+; JDK 21 and compileSdk 36 were used
for the Android build verification.

Tested: Gradle 8.14.1 / Kotlin JVM 2.2.21, and AGP 8.13.2 / Kotlin Android and Compose 2.1.20 / Rive Android 11.17.2. Kotlin Multiplatform 2.2.21 commonMain discovery and compilation is verified with a JVM target. The compiled core currently publishes KMP metadata and the JVM variant (also used by Android); other Native/JS/Wasm variants are not published. The Compose adapter does not support KMP or AGP 9 built-in Kotlin.

[Development and release](development.md)
