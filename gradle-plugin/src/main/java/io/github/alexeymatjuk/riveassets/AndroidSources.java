package io.github.alexeymatjuk.riveassets;

import org.gradle.api.GradleException;
import java.io.File;
import java.nio.file.Path;
import java.util.*;

/** Resolve only resources provably present in the declared main packaging. */
final class AndroidSources {
    record Source(boolean raw, String name) {
        String kotlin() {
            return raw ? "AndroidRiveSource.Raw(AndroidResourceIds.raw.`" + name + "`)"
                : "AndroidRiveSource.Asset(" + KotlinCatalog.quote(name) + ")";
        }
    }

    private AndroidSources() {}

    static Map<String, Source> resolve(List<File> inputs, Set<File> mainRaw, Set<File> mainAssets,
            Set<File> rawInventory, Set<File> assetInventory, File projectDirectory,
            List<String> mainAssetDirectories, List<String> assetDirectories) {
        var raw = paths(mainRaw);
        var assets = paths(mainAssets);
        var inventoryRaw = paths(rawInventory);
        var inventoryAssets = paths(assetInventory);
        var mainRoots = roots(projectDirectory, mainAssetDirectories);
        var allRoots = roots(projectDirectory, assetDirectories);
        var result = new LinkedHashMap<String, Source>();
        for (File file : inputs) {
            Path path = identity(file);
            if (!raw.contains(path) && !assets.contains(path)) continue;
            if (raw.contains(path) && assets.contains(path)) {
                throw new GradleException("Rive file is declared as both a raw resource and an asset: " + file.getName());
            }
            String stem = stem(path);
            if (raw.contains(path)) {
                if (!stem.matches("[a-z_][a-z0-9_]*") || stem.matches("_+")) {
                    throw new GradleException("Invalid Android raw resource name: " + file.getName());
                }
                // R.raw fields have no extension or qualifier. A static overlay
                // can silently substitute a different graph on another variant.
                for (Path candidate : inventoryRaw) {
                    if (!candidate.equals(path) && stem(candidate).equals(stem)) {
                        throw new GradleException("Conflicting Android raw resource across source sets or qualifiers: " + stem);
                    }
                }
                result.put(stem, new Source(true, stem));
            } else {
                var relative = mainRoots.stream().filter(path::startsWith).map(root -> assetName(root.relativize(path))).distinct().toList();
                if (relative.size() != 1) throw new GradleException("Ambiguous Android asset path: " + file.getName());
                String name = relative.get(0);
                for (Path root : allRoots) {
                    Path candidate = root.resolve(name).normalize();
                    if (!candidate.equals(path) && inventoryAssets.contains(candidate)) {
                        throw new GradleException("Conflicting Android asset across source sets: " + name);
                    }
                }
                result.put(stem, new Source(false, name));
            }
        }
        return result;
    }

    private static Path identity(File file) { return file.toPath().toAbsolutePath().normalize(); }
    private static Set<Path> paths(Set<File> files) {
        var result = new HashSet<Path>();
        files.forEach(file -> result.add(identity(file)));
        return result;
    }
    private static List<Path> roots(File projectDirectory, List<String> directories) {
        return directories.stream().map(name -> identity(new File(projectDirectory, name))).distinct().toList();
    }
    private static String stem(Path file) {
        String name = file.getFileName().toString();
        int dot = name.lastIndexOf('.');
        return dot < 0 ? name : name.substring(0, dot);
    }
    private static String assetName(Path path) {
        return String.join("/", java.util.stream.StreamSupport.stream(path.spliterator(), false).map(Path::toString).toList());
    }
}
