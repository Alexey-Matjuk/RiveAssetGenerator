package io.github.alexeymatjuk.riveassets;

import java.util.List;
import java.util.Locale;

/** Native AAPT asset-ignore patterns are basename rules, not Gradle globs. */
final class AndroidAssetFilter {
    private AndroidAssetFilter() {}

    static List<String> patterns(List<String> configured, String environment) {
        if (!configured.isEmpty()) return List.copyOf(configured);
        if (environment != null && !environment.isEmpty()) return List.of(environment.split(":", -1));
        return List.of("!.svn", "!.git", "!.ds_store", "!*.scc", ".*", "<dir>_*", "!CVS",
            "!thumbs.db", "!picasa.ini", "!*~");
    }

    static boolean ignored(List<String> patterns, String name, boolean directory) {
        String basename = name.toLowerCase(Locale.ROOT);
        for (String value : patterns) {
            // '!' suppresses a warning, rather than negating an exclusion.
            String pattern = value.startsWith("!") ? value.substring(1) : value;
            if (pattern.startsWith("<dir>")) {
                if (!directory) continue;
                pattern = pattern.substring(5);
            } else if (pattern.startsWith("<file>")) {
                if (directory) continue;
                pattern = pattern.substring(6);
            }
            pattern = pattern.toLowerCase(Locale.ROOT);
            if (pattern.isEmpty()) continue;
            if (pattern.startsWith("*")) {
                if (basename.endsWith(pattern.substring(1))) return true;
            } else if (pattern.endsWith("*")) {
                if (basename.startsWith(pattern.substring(0, pattern.length() - 1))) return true;
            } else if (basename.equals(pattern)) return true;
        }
        return false;
    }
}
