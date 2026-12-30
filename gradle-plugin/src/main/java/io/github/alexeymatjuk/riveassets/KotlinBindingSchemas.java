package io.github.alexeymatjuk.riveassets;

import java.util.*;
import static io.github.alexeymatjuk.riveassets.KotlinCatalog.*;

/** Owner-scoped binding descriptors are emitted only for the opt-in Android Compose catalog. */
final class KotlinBindingSchemas {
    private static final Set<String> RESERVED = Set.of("class", "object", "interface", "when", "is", "in", "as", "fun", "val", "var", "return", "null", "this", "super", "true", "false", "package", "import", "typealias", "typeof", "break", "continue", "do", "else", "for", "if", "throw", "try", "while", "equals", "hashcode", "tostring", "clone", "finalize", "getclass", "notify", "notifyall", "wait", "entries", "values", "valueof", "name", "ordinal", "rivebindingkey", "rivemodel", "rivepreset", "rivetriggerkey", "string", "int", "float", "boolean");
    private final String owner;
    private final List<?> models;
    private final List<?> enums;
    private final Map<Integer,String> modelNames = new LinkedHashMap<>();
    private final Map<Integer,String> enumNames = new LinkedHashMap<>();

    KotlinBindingSchemas(String owner, Map<?,?> metadata, boolean enabled) {
        this.owner = owner;
        models = enabled ? list(metadata.get("viewModels")) : List.of();
        enums = enabled && metadata.get("enums") instanceof List<?> values ? values : List.of();
        var used = occupied();
        for (int i = 0; i < models.size(); i++) {
            var model = map(models.get(i));
            if (selectableModel(i)) modelNames.put(i, unique(pascal(string(model,"name")), used));
        }
        for (int i = 0; i < enums.size(); i++) {
            var definition = map(enums.get(i));
            if (!enumCases(definition).isEmpty()) enumNames.put(i, unique(pascal(string(definition,"name")) + "Enum", used));
        }
    }

    // A main binding must use the artboard's own model; globals are a separate SDK facility.
    String selector(Map<?,?> board) {
        int index = index(board.get("viewModelIndex"));
        String model = modelNames.get(index);
        return model == null ? null : owner + ".BindingSchemas." + model + "ViewModels";
    }

    boolean isEmitted() { return !modelNames.isEmpty(); }

    void emit(StringBuilder out) {
        if (modelNames.isEmpty()) return;
        line(out, 2, "object BindingSchemas {");
        for (var entry : enumNames.entrySet()) {
            var definition = map(enums.get(entry.getKey()));
            var names = occupied();
            line(out, 3, "enum class " + entry.getValue() + "(val riveValue: String) {");
            var cases = enumCases(definition);
            for (int i = 0; i < cases.size(); i++) {
                String raw = cases.get(i);
                line(out, 4, unique(pascal(raw), names) + "(" + quote(raw) + ")" + (i+1 == cases.size() ? ";" : ","));
            }
            line(out, 3, "}");
        }
        for (var entry : modelNames.entrySet()) {
            int index = entry.getKey(); String stem = entry.getValue();
            var model = map(models.get(index)); var raw = string(model,"name");
            line(out, 3, "class " + stem + "Properties internal constructor() {");
            var triggers = new ArrayList<String>();
            emitProperties(out, index, "", "", new HashSet<>(), occupied(), triggers);
            line(out, 3, "}");
            line(out, 3, "class " + stem + "Instances internal constructor() {");
            var instances = model.get("instances") instanceof List<?> rows ? rows : List.of();
            var instanceNames = occupied();
            for (var group : groupByName(instances).entrySet()) {
                String name = group.getKey();
                if (name.isBlank() || group.getValue().size() != 1) continue;
                int rowIndex = instances.indexOf(group.getValue().get(0));
                line(out, 4, "val " + unique(lower(pascal(name)), instanceNames) + " = RivePreset(" +
                    owner + ".metadata.viewModels[" + index + "].instances[" + rowIndex + "])");
            }
            line(out, 3, "}");
            line(out, 3, "class " + stem + "ViewModels internal constructor() {");
            // Share immutable descriptors across file, board and machine. The lazy
            // companion avoids accessing the owning asset while its singleton initializes.
            line(out, 4, "companion object { internal val shared by lazy { " + stem + "ViewModels() } }");
            line(out, 4, "val " + unique(lower(pascal(raw)), occupied()) + " = RiveModel(" +
                owner + ".metadata.viewModels[" + index + "], " + stem + "Properties(), " + stem + "Instances(), { properties -> listOf(" +
                String.join(", ", triggers.stream().map(name -> "properties." + name).toList()) + ") })");
            line(out, 3, "}");
        }
        line(out, 2, "}");
    }

    private void emitProperties(StringBuilder out, int modelIndex, String prefix, String symbolPrefix,
                                Set<Integer> ancestors, Set<String> names, List<String> triggers) {
        // Nested references can contain cycles. Expose finite paths only; the native SDK remains
        // available for manually traversing recursive structures and for non-value properties.
        if (modelIndex < 0 || modelIndex >= models.size() || !ancestors.add(modelIndex)) return;
        for (var group : groupByName(list(map(models.get(modelIndex)).get("properties"))).entrySet()) {
            String raw = group.getKey();
            if (raw.isBlank() || raw.contains("/") || group.getValue().size() != 1) continue;
            var property = group.getValue().get(0);
            String path = prefix + raw;
            String symbol = symbolPrefix + pascal(raw);
            String type = string(property,"type");
            String factory = switch (type) {
                case "ViewModelPropertyNumber" -> "number";
                case "ViewModelPropertyString" -> "string";
                case "ViewModelPropertyBoolean" -> "boolean";
                case "ViewModelPropertyColor" -> "color";
                default -> null;
            };
            String expression = factory == null ? null : "RiveBindingKey." + factory + "(" + quote(path) + ")";
            if (type.equals("ViewModelPropertyTrigger")) {
                expression = "RiveTriggerKey.trigger(" + quote(path) + ")";
            } else if (type.equals("ViewModelPropertyViewModel")) {
                emitProperties(out, index(property.get("viewModelIndex")), path + "/", symbol, ancestors, names, triggers);
            } else if (type.equals("ViewModelPropertyEnumCustom") || type.equals("ViewModelPropertyEnum")) {
                String enumName = enumNames.get(index(property.get("enumIndex")));
                if (enumName != null) expression = "RiveBindingKey.enumeration(" + quote(path) + ", { value -> " + enumName +
                    ".entries.first { it.riveValue == value } }, { it.riveValue })";
            }
            if (expression != null) {
                String name = unique(lower(symbol), names);
                line(out, 4, "val " + name + " = " + expression);
                if (type.equals("ViewModelPropertyTrigger")) triggers.add(name);
            }
        }
        ancestors.remove(modelIndex);
    }

    private boolean selectableModel(int index) {
        var model = map(models.get(index)); String name = string(model,"name");
        return !name.isBlank() && !Boolean.TRUE.equals(model.get("isGlobal")) &&
            models.stream().map(KotlinCatalog::map).filter(row -> string(row,"name").equals(name)).count() == 1;
    }

    private static List<String> enumCases(Map<?,?> definition) {
        var values = list(definition.get("cases")); var cases = new ArrayList<String>();
        for (Object value : values) {
            if (!(value instanceof String raw) || raw.isBlank() || cases.contains(raw)) return List.of();
            cases.add(raw);
        }
        return cases;
    }

    private static Map<String,List<Map<?,?>>> groupByName(List<?> rows) {
        var result = new LinkedHashMap<String,List<Map<?,?>>>();
        for (Object item : rows) {
            var row = map(item); result.computeIfAbsent(string(row,"name"), ignored -> new ArrayList<>()).add(row);
        }
        return result;
    }
    private static int index(Object value) {
        if (!(value instanceof Number n)) return -1;
        try { return new java.math.BigDecimal(n.toString()).intValueExact(); }
        catch (ArithmeticException invalid) { return -1; }
    }
    private static Set<String> occupied() { return new HashSet<>(RESERVED); }
    private static String unique(String base, Set<String> names) {
        String candidate = base; int i = 2;
        while (!names.add(candidate.toLowerCase(Locale.ROOT))) candidate = base + "_" + i++;
        return candidate;
    }
    private static String lower(String value) { return value.substring(0, 1).toLowerCase(Locale.ROOT) + value.substring(1); }
    private static String pascal(String raw) {
        var out = new StringBuilder(); boolean upper = true;
        for (int cp : raw.codePoints().toArray()) {
            if (cp >= 'a' && cp <= 'z' || cp >= 'A' && cp <= 'Z' || cp >= '0' && cp <= '9') {
                out.appendCodePoint(upper ? Character.toUpperCase(cp) : cp); upper = false;
            } else if (cp > 127) { out.append("_u").append(Integer.toHexString(cp)).append('_'); upper = true; }
            else upper = true;
        }
        if (out.isEmpty()) out.append("Item");
        if (Character.isDigit(out.charAt(0))) out.insert(0, "Item");
        return out.toString();
    }
    private static void line(StringBuilder out, int depth, String value) { out.append("    ".repeat(depth)).append(value).append('\n'); }
}
