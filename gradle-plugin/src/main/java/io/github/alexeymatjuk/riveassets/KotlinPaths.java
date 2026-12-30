package io.github.alexeymatjuk.riveassets;

import java.util.*;

import static io.github.alexeymatjuk.riveassets.KotlinCatalog.*;

/** Emits only immutable name paths; playback and platform resource loading stay in the SDK/app. */
final class KotlinPaths {
    // Nested objects shadow outer declarations in Kotlin. Reserve every type
    // and helper name emitted by KotlinCatalog, plus Kotlin types/annotation
    // and path infrastructure, uniformly at each scope. Raw names stay intact.
    private static final Set<String> RESERVED = Set.of(
        "riveassets", "rivepath", "riveasset", "rivemetadata", "riveartboard", "rivetimeline", "rivesize",
        "rivestatemachine", "riveviewmodel", "riveproperty", "riveviewmodelinstance", "riveenumdefinition",
        "string", "int", "double", "list", "map", "deprecated", "deprecationlevel",
        "companion", "resource", "artboardname", "statemachinename", "size", "entries",
        "lazy", "listof", "emptylist", "mapof", "emptymap", "buildlist", "addall", "to",
        "androidrivepath", "androidrivesource", "androidresourceids", "androidsource"
    );
    private static final Set<String> BINDING_RESERVED = Set.of(
        "bindingschemas", "rivebindablepath", "rivemodel", "rivepreset", "rivebindingkey", "viewmodels", "riveconfiguration"
    );

    static String render(List<?> assets, Map<String, AndroidSources.Source> androidSources) {
        var out = new StringBuilder();
        var names = occupied();
        // Preserve every pre-existing render-only/JVM/KMP symbol unless a typed
        // binding schema is actually emitted in the shared Kotlin namespace.
        boolean hasBindingSchemas = assets.stream().map(KotlinCatalog::map).anyMatch(asset ->
            new KotlinBindingSchemas("", map(asset.get("metadata")),
                androidSources.containsKey(string(asset, "resource")) && Boolean.TRUE.equals(asset.get("includesMetadata"))).isEmitted());
        if (hasBindingSchemas) names.addAll(BINDING_RESERVED);
        for (Object item : assets) {
            var asset = map(item);
            var identifier = string(asset, "identifier");
            String file = unique(capitalize(identifier), names);
            var owner = "RiveAssets." + file;
            out.append("\n");
            var source = androidSources.get(string(asset, "resource"));
            var metadata = map(asset.get("metadata"));
            var boards = list(metadata.get("artboards"));
            var schemas = new KotlinBindingSchemas(owner, metadata, source != null && Boolean.TRUE.equals(asset.get("includesMetadata")));
            String selector = schemas.selector(map(boards.get(0)));
            open(out, 1, file, source != null, selector);
            property(out, 2, "resource", "String", quote(string(asset, "resource")));
            if (source != null) property(out, 2, "androidSource", "AndroidRiveSource", source.kotlin());
            property(out, 2, "artboardName", "String?", "null");
            property(out, 2, "stateMachineName", "String?", "null");
            var boardMetadata = "RiveAssets.asset_" + identifier + ".metadata.artboards";
            getter(out, 2, "size", "RiveSize", boardMetadata + "[0].size");
            emitBoards(out, owner, boardMetadata, boards, source != null, schemas);
            schemas.emit(out);
            close(out, 1);
        }
        return out.toString();
    }

    private static void emitBoards(StringBuilder out, String owner, String boardMetadata, List<?> boards, boolean android, KotlinBindingSchemas schemas) {
        var names = occupied();
        if (schemas.isEmitted()) names.addAll(BINDING_RESERVED);
        for (var group : groupByName(boards).entrySet()) {
            String raw = group.getKey(), symbol = unique(name(raw), names);
            if (raw.isBlank() || group.getValue().size() != 1) {
                unavailable(out, 2, symbol, "Artboard", raw);
                continue;
            }
            var board = group.getValue().get(0);
            String selector = schemas.selector(board);
            open(out, 2, symbol, android, selector);
            inherit(out, 3, owner, "resource", "String");
            if (android) inherit(out, 3, owner, "androidSource", "AndroidRiveSource");
            property(out, 3, "artboardName", "String", quote(raw));
            property(out, 3, "stateMachineName", "String?", "null");
            getter(out, 3, "size", "RiveSize", boardMetadata + "[" + boards.indexOf(board) + "].size");
            emitMachines(out, owner + "." + symbol, list(board.get("stateMachines")), android, selector);
            close(out, 2);
        }
    }

    private static void emitMachines(StringBuilder out, String owner, List<?> machines, boolean android, String selector) {
        var names = occupied();
        if (selector != null) names.addAll(BINDING_RESERVED);
        for (var group : groupByName(machines).entrySet()) {
            String raw = group.getKey(), symbol = unique(name(raw), names);
            if (raw.isBlank() || group.getValue().size() != 1) {
                unavailable(out, 3, symbol, "State machine", raw);
                continue;
            }
            open(out, 3, symbol, android, selector);
            inherit(out, 4, owner, "resource", "String");
            if (android) inherit(out, 4, owner, "androidSource", "AndroidRiveSource");
            inherit(out, 4, owner, "artboardName", "String");
            property(out, 4, "stateMachineName", "String", quote(raw));
            inherit(out, 4, owner, "size", "RiveSize");
            close(out, 3);
        }
    }

    private static Map<String,List<Map<?,?>>> groupByName(List<?> rows) {
        var result = new LinkedHashMap<String,List<Map<?,?>>>();
        for (Object item : rows) {
            var row = map(item);
            result.computeIfAbsent(string(row, "name"), ignored -> new ArrayList<>()).add(row);
        }
        return result;
    }

    private static void open(StringBuilder out, int depth, String symbol, boolean android, String selector) {
        line(out, depth, "object " + symbol + " : " + (selector != null ? "RiveBindablePath<" + selector + ">" : android ? "AndroidRivePath" : "RivePath") + " {");
        if (selector != null) property(out, depth + 1, "viewModels", selector, selector + "()");
    }

    private static void close(StringBuilder out, int depth) { line(out, depth, "}"); }

    private static void property(StringBuilder out, int depth, String key, String type, String value) {
        line(out, depth, "override val " + key + ": " + type + " = " + value);
    }

    private static void inherit(StringBuilder out, int depth, String owner, String key, String type) {
        getter(out, depth, key, type, owner + "." + key);
    }

    private static void getter(StringBuilder out, int depth, String key, String type, String expression) {
        line(out, depth, "override val " + key + ": " + type + " get() = " + expression);
    }

    private static void unavailable(StringBuilder out, int depth, String symbol, String kind, String raw) {
        String reason = kind + " name " + quote(raw) + " is " + (raw.isBlank() ? "empty" : "ambiguous") +
            " in its owner. Rename it in Rive before selecting it by name.";
        // Deliberately not a RivePath: suppressing the diagnostic still cannot
        // turn an ambiguous name into a usable local selection.
        line(out, depth, "@Deprecated(" + quote(reason) + ", level = DeprecationLevel.ERROR)");
        line(out, depth, "object " + symbol);
    }

    private static void line(StringBuilder out, int depth, String line) {
        out.append("    ".repeat(depth)).append(line).append('\n');
    }

    private static Set<String> occupied() { return new HashSet<>(RESERVED); }

    private static String unique(String base, Set<String> names) {
        String candidate = base;
        int suffix = 2;
        // JVM emits nested class files. Protect case-insensitive developer
        // filesystems as well as Kotlin's case-sensitive symbol namespace.
        while (!names.add(candidate.toLowerCase(Locale.ROOT))) candidate = base + "_" + suffix++;
        return candidate;
    }

    private static String capitalize(String id) {
        return id.substring(0, 1).toUpperCase(Locale.ROOT) + id.substring(1);
    }

    private static String name(String raw) {
        var out = new StringBuilder();
        boolean upper = true;
        for (int codePoint : raw.codePoints().toArray()) {
            if ((codePoint >= 'a' && codePoint <= 'z') || (codePoint >= 'A' && codePoint <= 'Z') ||
                (codePoint >= '0' && codePoint <= '9')) {
                out.appendCodePoint(upper ? Character.toUpperCase(codePoint) : codePoint);
                upper = false;
            } else if (codePoint > 127) {
                out.append("_u").append(Integer.toHexString(codePoint).toUpperCase(Locale.ROOT)).append("_");
                upper = true;
            } else upper = true;
        }
        if (out.isEmpty()) return "Item";
        if (Character.isDigit(out.charAt(0))) out.insert(0, "Item");
        return out.toString();
    }
}
