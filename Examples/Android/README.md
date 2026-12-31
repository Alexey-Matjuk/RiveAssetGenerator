# Android rating example

A small Jetpack Compose app using the shared `RiveAssetView` API, generated typed catalog and the official Rive SDK. It demonstrates **two-way data binding** with the `Rating Animation` view model's `Number_Star` property, a numeric progress value ranging from 0 to 5. It deliberately passes one app-owned Rive worker to both independent views and uses a generated, typed asset/artboard/state-machine selection. The shared runtime can also provide the lifecycle-scoped worker automatically. The canvas aspect ratio comes from the generated artboard size.

## Run

Use Android Studio with JDK 17 or newer, Gradle 8.14.1, and Android SDK 36. Select an emulator or device running Android 6.0 (API 23) or newer.

Once 0.2.0 is published, open this directory as an Android Studio Gradle project (use the local Gradle 8.14.1 distribution), sync, and run the `app` module. Alternatively, from the repository root:

```sh
gradle -p Examples/Android :app:assembleDebug
```

For development **before** publication, build the version-matched CLI from the source checkout (including the Runtime submodule), then use the local Gradle plugin and compiled core/runtime included builds:

```sh
git submodule update --init --recursive
swift build -c release --product rive-catalog
RIVE_CATALOG_EXECUTABLE="$PWD/.build/release/rive-catalog" \
    gradle -p Examples/Android -PriveExampleUseSource=true :app:assembleDebug
```

Android Studio can also use source mode: set `riveExampleUseSource=true` and `riveCatalogExecutable=/absolute/path/to/rive-catalog` in your local Gradle user properties. The published path resolves the matching CLI, core and Android runtime artifacts automatically; no Swift build or custom player is needed.

## Try it

1. Launch the app. The initial external rating is 3, which is supplied before Rive is shown.
2. Drag the native slider to 5. The star animation and rating label update.
3. Tap a different star **in the Rive animation**. The number and slider should update through the same binding.
4. Reset to 3. The animation and native UI both follow the new state.
5. Choose **Show independent playback** and tap its stars. This second view uses the same worker but holds its own Compose state, initially 2. Tapping its stars must update only its own rating label; the first view's rating must not change.

Complete metadata is generated automatically; no configuration file is required. The interesting example is in [MainActivity.kt](app/src/main/kotlin/example/riveassets/demo/MainActivity.kt). There is no manually-created ViewModelInstance or session wiring in that file. The official sample has one unnamed authored default preset, so its typed view model selection does not specify a named instance.

## Sample asset

`app/src/main/res/raw/rating_animation_all.riv` is copied unmodified from the [official Rive Android 11.17.2 sample](https://github.com/rive-app/rive-android/blob/aa2ba2051899ceb03ec25b7d27341913fe7eab28/app/src/main/res/raw/rating_animation_all.riv) (MIT; Copyright (c) 2020–2024 Rive). Its [ComposeActivity](https://github.com/rive-app/rive-android/blob/aa2ba2051899ceb03ec25b7d27341913fe7eab28/app/src/main/java/app/rive/runtime/example/ComposeActivity.kt) demonstrates a reactive rating slider. The example selects the `Simple` artboard, so it does not bundle the separate font used by the `With Number` artboard. The original [license notice](app/src/main/assets/rive_rating_sample_license.txt) is included in the app's packaged assets.

SHA-256: `9328c5e94bb640f883220e79fc36f1d6d00defb84b37788a1be49f3eef21fc35`.

The sample supplies explicit initial values to both views. During emulator testing with Rive Android 11.17.2, the unmodified native SDK also left this asset's authored zero-valued default invisible until a pointer event; this is not a generator-specific binding failure. The example uses two independent Compose states rather than relying on that initial native draw.
