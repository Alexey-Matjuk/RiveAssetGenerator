# Configuration

No configuration file is required. Build adapters discover lowercase `.riv` files from the consuming target’s declared resources.

Create an optional `RiveCatalog.json` in the Xcode/SwiftPM project or package root, or in the Gradle module root:

```json
{
  "aliases": { "opening_panel": "welcomePanel" },
  "configurationWarningsAsErrors": false
}
```

- **`aliases`** maps a filename stem to a generated symbol without renaming the file. The example generates `RiveAssets.welcomePanel` and `RiveAssets.WelcomePanel`. Missing stems, duplicate resource filenames and duplicate explicit aliases fail the build; automatic identifier collisions get deterministic suffixes.

- **`configurationWarningsAsErrors`** (optional boolean, default `false`) reports unknown configuration keys as warnings without stopping generation. Set it to `true` to reject unknown keys. It applies only to generator configuration diagnostics, not Swift or Kotlin compiler warnings or Gradle warning settings.

Both keys are optional. Invalid JSON, incorrect types or null values for known keys, invalid aliases and resource conflicts always fail the build.

## Resource discovery

| Tool | Inputs |
| --- | --- |
| Xcode | Target resource membership, including ordinary copied folder references |
| SwiftPM | Target resources declared with `.process` or `.copy` |
| Gradle Android | Declared `main` unqualified `res/raw/*.riv` and nested `assets/**/*.riv` |
| Gradle JVM | `main` source-set resources, including configured directories and filters |
| Gradle KMP | `commonMain.resources` |
| CLI | Explicit `.riv` file arguments |

Resource discovery is tied to the build target, not a project-directory scan. In Xcode, use target membership rather than configuration-specific file exclusions; the plugin API exposes declared resources, not the final bundle or custom build rules. Only ordinary copied folders are expanded, not package-like or compiled containers such as asset catalogs. Folder scanning does not follow symlinks or hidden entries.

Use the target's ordinary resource DSL. Gradle test sources, arbitrary folders and target-specific KMP resources are not part of the shared catalog. Android uses native raw resources/assets, not Java classpath resources; discovery is independent of Compose playback. The standalone CLI processes exactly the files passed to it.

Discovery applies Android's default AAPT basename ignore rules, the `ANDROID_AAPT_IGNORE` environment setting, declared asset ignore patterns and standard Gradle excludes, conservatively ignoring hidden paths. Symbolic links inside declared packaging roots and conflicting production source-set or resource-qualifier overlays are rejected rather than silently selecting different animation bytes for one typed path. Variant-generated resources, qualifier-only resources, and variant-only resources are not enumerated. The check covers the declaring module's source sets, not downstream library overlays, shrinker decisions or final processed/merged bundle contents.

## Gradle options

`generateRiveCatalog` runs before Kotlin compilation and tracks the resource, configuration and CLI inputs. Set `riveAssets.configFile` to use an alternate JSON file or `riveAssets.packageName` to customize the generated Kotlin package. Enable `riveAssets.androidCompose` only when the target uses Compose playback. Resource paths always come from the target.

For local development or other hosts, specify a CLI matching the plugin version using `riveAssets.executable`, the `riveCatalogExecutable` Gradle property, or the `RIVE_CATALOG_EXECUTABLE` environment variable.
