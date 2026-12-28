package io.github.alexeymatjuk.riveassets;

import com.android.build.api.dsl.CommonExtension;
import com.android.build.api.dsl.AndroidSourceSet;
import org.gradle.api.GradleException;
import org.gradle.api.Project;
import org.gradle.api.file.FileTreeElement;
import org.gradle.api.file.FileCollection;
import org.gradle.api.specs.Spec;
import java.io.IOException;
import java.nio.file.Files;
import org.gradle.api.tasks.TaskProvider;

import java.io.File;
import java.util.LinkedHashSet;
import java.util.List;

/** Discover native Android main resources, independently of the Compose opt-in. */
final class AndroidComposeWiring {
    private AndroidComposeWiring() {}

    static FileCollection configure(Project project, TaskProvider<GenerateRiveCatalog> generate, boolean compose) {
        var android = project.getExtensions().getByType(CommonExtension.class);
        String namespace = android.getNamespace();
        if (namespace == null || !namespace.matches("[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z_][A-Za-z0-9_]*)*")) {
            throw new GradleException("Android Rive catalog requires an explicit valid Android namespace");
        }
        var main = (AndroidSourceSet) android.getSourceSets().getByName("main");
        var projectPath = project.getProjectDir().toPath().toAbsolutePath().normalize();
        var assetRoots = new LinkedHashSet<File>();
        var allAssetRoots = new LinkedHashSet<File>();
        var mainRawFiles = project.files();
        var mainAssetFiles = project.files();
        var rawInventory = project.files();
        var assetInventory = project.files();
        var configuredPatterns = List.copyOf(android.getAndroidResources().getIgnoreAssetsPatterns());
        var environmentPattern = project.getProviders().environmentVariable("ANDROID_AAPT_IGNORE").getOrNull();
        var assetPatterns = AndroidAssetFilter.patterns(configuredPatterns, environmentPattern);
        var rawPatterns = AndroidAssetFilter.patterns(List.of(), environmentPattern);
        for (String directory : main.getRes().getDirectories()) {
            File root = project.file(directory);
            mainRawFiles.from(project.fileTree(root, tree -> {
                tree.include("raw/*.riv"); tree.exclude(new PackagingExclusion(root, rawPatterns));
            }));
        }
        for (String directory : main.getAssets().getDirectories()) {
            File root = project.file(directory);
            assetRoots.add(root);
            mainAssetFiles.from(project.fileTree(root, tree -> {
                tree.include("**/*.riv"); tree.exclude(new PackagingExclusion(root, assetPatterns));
            }));
        }
        // Detect static overlays/qualifiers that would make one typed path
        // describe different bytes for the same Android resource ID/asset path.
        for (Object item : android.getSourceSets()) {
            var source = (AndroidSourceSet) item;
            // AGP reserves test/androidTest prefixes for test source sets;
            // production build types and flavors cannot start with them.
            if (source.getName().startsWith("test") || source.getName().startsWith("androidTest")) continue;
            for (String directory : source.getRes().getDirectories()) {
                File root = project.file(directory);
                rawInventory.from(project.fileTree(root, tree -> {
                    tree.include("raw/*", "raw-*/*"); tree.exclude(new PackagingExclusion(root, rawPatterns));
                }));
            }
            for (String directory : source.getAssets().getDirectories()) {
                File root = project.file(directory);
                allAssetRoots.add(root);
                assetInventory.from(project.fileTree(root, tree -> {
                    tree.include("**/*.riv"); tree.exclude(new PackagingExclusion(root, assetPatterns));
                }));
            }
        }
        // Discovery follows declared main native packaging, not conventional
        // folders or arbitrary catalog-only inputs.
        List<String> mainAssetDirectories = assetRoots.stream()
            .map(file -> projectPath.relativize(file.toPath().toAbsolutePath().normalize()).toString()).toList();
        List<String> inventoryAssetDirectories = allAssetRoots.stream()
            .map(file -> projectPath.relativize(file.toPath().toAbsolutePath().normalize()).toString()).toList();
        generate.configure(task -> {
            task.getAndroidNamespace().set(namespace);
            task.getAndroidCompose().set(compose);
            task.getAndroidProjectDirectory().set(project.getLayout().getProjectDirectory());
            task.getAndroidMainRawFiles().from(mainRawFiles);
            task.getAndroidMainAssetFiles().from(mainAssetFiles);
            task.getAndroidRawInventory().from(rawInventory);
            task.getAndroidAssetInventory().from(assetInventory);
            task.getAndroidMainAssetDirectories().set(mainAssetDirectories);
            task.getAndroidAssetDirectories().set(inventoryAssetDirectories);
        });
        return project.files(mainRawFiles, mainAssetFiles);
    }

    private static final class PackagingExclusion implements Spec<FileTreeElement>, java.io.Serializable {
        private final File root;
        private final List<String> ignoredPatterns;
        PackagingExclusion(File root, List<String> ignoredPatterns) {
            this.root = root;
            this.ignoredPatterns = new java.util.ArrayList<>(ignoredPatterns);
        }

        @Override
        public boolean isSatisfiedBy(FileTreeElement element) {
            File file = element.getFile();
            if (file.isHidden() ||
                AndroidAssetFilter.ignored(ignoredPatterns, file.getName(), element.isDirectory())) return true;
            if (Files.isSymbolicLink(file.toPath())) {
                throw new GradleException("Android Rive catalog cannot prove packaged resource ownership through a symbolic link: " + file);
            }
            try {
                return !file.getCanonicalFile().toPath().startsWith(root.getCanonicalFile().toPath());
            } catch (IOException error) {
                throw new GradleException("Cannot resolve a packaged resource in " + root, error);
            }
        }
    }
}
