# Catalog and standalone CLI

## Metadata inventory

Use the matching generated symbol if an alias is configured. The inventory
contains runtime-decoded timelines, State Machine names, and ViewModel
properties with their recognized types. For binding schemas, it also includes
each model's file-level named instances (with indexes and the default flag),
whether a model is global, nested ViewModel references, and custom enum
definitions with their ordered SDK keys.

`Artboard.viewModelIndex` and a nested property's `viewModelIndex` refer to the
file's `viewModels` inventory; a custom enum property's `enumIndex` refers to
`enums`. These are runtime IDs, not names; validate that an index exists before
resolving it. A model's named instances are scoped to that model. The first
listed instance is the default in the pinned runtime; a model may have no
instances. Artboard-local embedded instances are not listed as file-level
presets. An enum's cases are the strings accepted by the runtime, not their
display labels. Empty or duplicate names remain visible in metadata; names
alone may not suffice to select a runtime object.

The inventory does not capture instance values, inspect actual binding paths,
infer commands or interpret State Machine transitions. Use the native SDK to
load the chosen instance and its values, bind data and control playback.

## CLI

Build the standalone CLI from a [source checkout](development.md) with the Rive Runtime submodule initialized (the consumer-facing binary release tag contains the plugin and shared Swift library sources, not the C++ compiler input).

```sh
swift build -c release --product rive-catalog
cli="$(swift build -c release --show-bin-path)/rive-catalog"
"$cli" --format json --output catalog.json one.riv another.riv
```

The CLI reads only the explicit file arguments. Empty metadata arrays mean no matching authored objects. Output is deterministic.

## Format support

The reader supports Rive v7 using the pinned [official Rive Runtime](development.md#official-rive-metadata-reader). It reports object types the pinned runtime cannot construct, checks ordinary
reader errors, supported format and metadata dimensions/timing, and uses the
runtime's normal typed values and defaults. It is not a raw serialization
inventory or a full animation validator.
