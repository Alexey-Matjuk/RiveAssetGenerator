package io.github.alexeymatjuk.riveassets;

import org.gradle.api.Plugin;
import org.gradle.api.GradleException;
import java.io.IOException;
import java.io.File;
import java.util.Locale;
import java.util.Properties;
import org.gradle.api.Project;
import org.gradle.api.tasks.TaskProvider;
import org.gradle.api.file.FileCollection;

public final class RiveAssetsPlugin implements Plugin<Project> {
    @Override
    public void apply(Project project) {
        var settings = project.getExtensions().create("riveAssets", RiveAssetsExtension.class);
        settings.getPackageName().convention("rive.generated");
        settings.getAndroidCompose().convention(false);
        var executablePath = project.getProviders().gradleProperty("riveCatalogExecutable")
            .orElse(project.getProviders().environmentVariable("RIVE_CATALOG_EXECUTABLE"));
        File projectDirectory = project.getProjectDir();
        settings.getExecutable().convention(project.getLayout().file(executablePath.map(path -> {
            File specified = new File(path);
            return specified.isAbsolute() ? specified : new File(projectDirectory, path);
        })));

        var hostCli = project.getConfigurations().create("riveCatalogHost", config -> {
            config.setCanBeConsumed(false);
            config.setCanBeResolved(true);
            config.setVisible(false);
            config.setTransitive(false);
            config.setDescription("Platform-specific rive-catalog release binary");
            config.defaultDependencies(dependencies -> dependencies.add(project.getDependencies().create(
                "io.github.alexey-matjuk:rive-catalog-cli:" + pluginVersion() + ":" +
                    hostClassifier(System.getProperty("os.name"), System.getProperty("os.arch")) + "@zip")));
        });
        TaskProvider<GenerateRiveCatalog> generate = project.getTasks().register(
            "generateRiveCatalog", GenerateRiveCatalog.class, task -> {
                task.setGroup("build");
                task.setDescription("Generate typed Kotlin metadata for Rive files.");
                task.getExecutable().set(settings.getExecutable());
                task.getConfigFile().set(settings.getConfigFile());
                task.getPackageName().set(settings.getPackageName());
                task.getOutputDirectory().set(project.getLayout().getBuildDirectory().dir("generated/riveCatalog/kotlin"));
            });
        // Select the source after the consumer has configured its extension.
        // Do not keep both arms of a conditional provider: Gradle's configuration
        // cache serializes both and would resolve the archive for overrides too.
        project.afterEvaluate(ignored -> {
            discoverConfig(project, settings);
            var plugins = project.getPluginManager();
            boolean android = plugins.hasPlugin("com.android.application") || plugins.hasPlugin("com.android.library");
            boolean multiplatform = plugins.hasPlugin("org.jetbrains.kotlin.multiplatform");
            boolean compose = settings.getAndroidCompose().get();
            if (compose && (!android || multiplatform || !plugins.hasPlugin("org.jetbrains.kotlin.android") ||
                !plugins.hasPlugin("org.jetbrains.kotlin.plugin.compose"))) {
                throw new GradleException("androidCompose requires an Android application or library with the external Kotlin Android and Compose compiler plugins");
            }
            FileCollection resources;
            if (multiplatform) {
                resources = KotlinSourceWiring.resources(project, "commonMain");
            } else if (android && plugins.hasPlugin("org.jetbrains.kotlin.android")) {
                resources = AndroidComposeWiring.configure(project, generate, compose);
            } else if (plugins.hasPlugin("org.jetbrains.kotlin.jvm")) {
                resources = KotlinSourceWiring.resources(project, "main");
            } else {
                throw new GradleException("Rive catalog requires a supported Kotlin target (JVM, Android, or Multiplatform)");
            }
            // Generated public model types must be visible to downstream libraries.
            String api = multiplatform ? "commonMainApi" : project.getConfigurations().findByName("api") != null ? "api" : "implementation";
            project.getDependencies().add(api, "io.github.alexey-matjuk:rive-asset-core:" + pluginVersion());
            if (compose) project.getDependencies().add(api, "io.github.alexey-matjuk:rive-asset-runtime:" + pluginVersion());
            generate.configure(task -> task.getAssets().from(resources));
            // A declared directory produced by another task can be empty at
            // configuration time; do not lose its CLI dependency in that case.
            if (!settings.getExecutable().isPresent() &&
                (!resources.isEmpty() || !resources.getBuildDependencies().getDependencies(null).isEmpty() || settings.getConfigFile().isPresent())) {
                generate.configure(task -> task.getHostArchive().from(hostCli));
            }
        });
        // The public KGP source-set API wires the task's output to Kotlin compilation
        // without depending on task names, eager configuration, or Android variants.
        project.getPluginManager().withPlugin("org.jetbrains.kotlin.jvm", ignored -> KotlinSourceWiring.wire(project, generate, "main"));
        project.getPluginManager().withPlugin("org.jetbrains.kotlin.android", ignored -> KotlinSourceWiring.wire(project, generate, "main"));
        project.getPluginManager().withPlugin("org.jetbrains.kotlin.multiplatform", ignored -> KotlinSourceWiring.wire(project, generate, "commonMain"));
    }

    private static void discoverConfig(Project project, RiveAssetsExtension settings) {
        var config = settings.getConfigFile();
        if (!config.isPresent()) {
            var conventional = project.getLayout().getProjectDirectory().file("RiveCatalog.json");
            if (project.getProviders().fileContents(conventional).getAsText().isPresent()) {
                config.convention(conventional);
            }
        }
    }

    static String hostClassifier(String osName, String architecture) {
        String os = osName.toLowerCase(Locale.ROOT);
        String arch = architecture.toLowerCase(Locale.ROOT);
        boolean arm = arch.equals("aarch64") || arch.equals("arm64");
        boolean x64 = arch.equals("x86_64") || arch.equals("amd64");
        if ((os.contains("mac") || os.contains("darwin")) && (arm || x64)) {
            return "macos-" + (arm ? "aarch64" : "x86_64");
        }
        if (os.contains("linux") && x64) return "linux-x86_64";
        throw new GradleException("No rive-catalog release for " + osName + " / " + architecture +
            ". Provide riveAssets.executable for a compatible host.");
    }

    private static String pluginVersion() {
        var properties = new Properties();
        try (var input = RiveAssetsPlugin.class.getResourceAsStream("/rive-assets-plugin-version.properties")) {
            if (input == null) throw new GradleException("Missing Rive assets plugin version resource");
            properties.load(input);
            String version = properties.getProperty("version");
            if (version == null || version.isBlank()) throw new GradleException("Missing Rive assets plugin version");
            return version;
        } catch (IOException error) {
            throw new GradleException("Cannot read Rive assets plugin version", error);
        }
    }

}
