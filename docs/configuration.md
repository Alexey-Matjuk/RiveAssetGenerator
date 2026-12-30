# Configuration

No configuration file is required. Build adapters discover lowercase `.riv` files from the consuming target’s declared resources. Catalogs always contain artboards, state machines, dimensions, timelines, ViewModel properties, authored instances and their references, and enum definitions.

Create an optional `RiveCatalog.json` in the Xcode/SwiftPM project or package root, or in the Gradle module root:

```json
{
  "aliases": { "opening_panel": "welcomePanel" }
}
```

- **`aliases`** maps a filename stem to a generated symbol without renaming the file. The example generates `RiveAsset.welcomePanel` and `RiveAssets.WelcomePanel`. Missing stems, duplicate resource filenames and duplicate explicit aliases fail the build; automatic identifier collisions get deterministic suffixes.


The alias map is optional. Unknown keys and invalid values fail the build.

**Migrating from 0.1.x:** Remove `includeMetadata` from existing configuration files (even if it was set to `true`). Metadata is now always included, and the obsolete key fails the build with a migration diagnostic. The neutral CLI JSON entry contains `resource`, `identifier`, and `metadata`; the redundant `includesMetadata` flag is removed. Use a generator, Gradle plugin, and binary CLI from the same release. This does not require an app-side Rive SDK for metadata-only usage.

## Resource discovery

| Tool | Inputs |
| --- | --- |
| Xcode | Target resource membership, including ordinary copied folder references |
| SwiftPM | Target resources declared with `.process` or `.copy` |
| Gradle Android | Declared main `res/raw` and `assets` resources |
| Gradle JVM / KMP | Declared `main` / `commonMain` resources |
| CLI | Explicit `.riv` file arguments |

Resource discovery is tied to the build target, not a project-directory scan. In Xcode, use target membership rather than configuration-specific file exclusions; the plugin API exposes declared resources, not the final bundle or custom build rules. Only ordinary copied folders are expanded, not package-like or compiled containers such as asset catalogs. Folder scanning does not follow symlinks or hidden entries.

See [Android discovery and source-set scope](android.md#configuration) for Gradle details. The standalone CLI processes exactly the files passed to it.
