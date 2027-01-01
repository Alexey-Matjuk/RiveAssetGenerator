package io.github.alexeymatjuk.riveassets;

import groovy.json.JsonSlurper;
import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.ConfigurableFileCollection;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.provider.Property;
import org.gradle.api.provider.ListProperty;
import org.gradle.api.tasks.*;
import org.gradle.process.ExecOperations;

import javax.inject.Inject;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;

/** A single cacheable task owns the generated Kotlin directory. */
@CacheableTask
public abstract class GenerateRiveCatalog extends DefaultTask {
    @InputFiles @PathSensitive(PathSensitivity.RELATIVE)
    public abstract ConfigurableFileCollection getAssets();

    @InputFile @Optional @PathSensitive(PathSensitivity.NONE)
    public abstract RegularFileProperty getExecutable();

    @InputFiles @PathSensitive(PathSensitivity.NONE)
    public abstract ConfigurableFileCollection getHostArchive();

    @InputFile @Optional @PathSensitive(PathSensitivity.NONE)
    public abstract RegularFileProperty getConfigFile();

    @Input
    public abstract Property<String> getPackageName();

    @Input @Optional
    public abstract Property<String> getAndroidNamespace();

    @Input
    public abstract Property<Boolean> getAndroidCompose();

    @Internal
    public abstract DirectoryProperty getAndroidProjectDirectory();

    @InputFiles @PathSensitive(PathSensitivity.RELATIVE)
    public abstract ConfigurableFileCollection getAndroidMainRawFiles();

    @InputFiles @PathSensitive(PathSensitivity.RELATIVE)
    public abstract ConfigurableFileCollection getAndroidMainAssetFiles();

    @InputFiles @PathSensitive(PathSensitivity.RELATIVE)
    public abstract ConfigurableFileCollection getAndroidRawInventory();

    @InputFiles @PathSensitive(PathSensitivity.RELATIVE)
    public abstract ConfigurableFileCollection getAndroidAssetInventory();

    @Input @Optional
    public abstract ListProperty<String> getAndroidMainAssetDirectories();

    @Input @Optional
    public abstract ListProperty<String> getAndroidAssetDirectories();

    @OutputDirectory
    public abstract DirectoryProperty getOutputDirectory();

    @Inject
    protected abstract ExecOperations getExecOperations();

    public GenerateRiveCatalog() {
        getAndroidCompose().convention(false);
    }

    @TaskAction
    public void generate() throws IOException {
        var inputs = getAssets().getFiles().stream()
            .sorted(Comparator.comparing(File::getName).thenComparing(File::getAbsolutePath)).toList();
        for (File input : inputs) {
            if (!input.isFile() || !input.getName().toLowerCase(Locale.ROOT).endsWith(".riv")) {
                throw new GradleException("Expected a .riv file, found: " + input);
            }
        }
        Object catalog = List.of();
        // An explicit config must be checked by the shared CLI even if every
        // asset was removed. Only a truly unconfigured empty catalog is local.
        if (!inputs.isEmpty() || getConfigFile().isPresent()) {
            File executable = getExecutable().isPresent() ? getExecutable().get().getAsFile() : unpackHostBinary();
            if (!executable.canExecute()) {
                throw new GradleException("rive-catalog is not executable: " + executable);
            }
            File json = new File(getTemporaryDir(), "catalog.json");
            Files.deleteIfExists(json.toPath());
            List<String> args = new ArrayList<>(List.of("--format", "json", "--output", json.getAbsolutePath()));
            if (getConfigFile().isPresent()) {
                args.add("--config");
                args.add(getConfigFile().get().getAsFile().getAbsolutePath());
            }
            inputs.forEach(file -> args.add(file.getAbsolutePath()));
            // The shared CLI emits compiler-style diagnostics on stderr.
            // Forward warnings at Gradle's warning level even on a successful
            // subprocess, and retain all other diagnostics on failure.
            var diagnostics = new ByteArrayOutputStream();
            try {
                getExecOperations().exec(spec -> {
                    spec.setExecutable(executable);
                    spec.args(args);
                    spec.setErrorOutput(diagnostics);
                });
            } finally {
                diagnostics.toString(StandardCharsets.UTF_8).lines().forEach(line -> {
                    if (line.startsWith("warning: ")) getLogger().warn(line);
                    else getLogger().error(line);
                });
            }
            if (!json.isFile()) throw new GradleException("rive-catalog did not write its JSON result");
            catalog = new JsonSlurper().parse(json, StandardCharsets.UTF_8.name());
        }
        boolean android = getAndroidNamespace().isPresent();
        boolean androidCompose = getAndroidCompose().get();
        var androidSources = android ? AndroidSources.resolve(inputs,
            getAndroidMainRawFiles().getFiles(), getAndroidMainAssetFiles().getFiles(),
            getAndroidRawInventory().getFiles(), getAndroidAssetInventory().getFiles(),
            getAndroidProjectDirectory().get().getAsFile(), getAndroidMainAssetDirectories().get(),
            getAndroidAssetDirectories().get()) : java.util.Map.<String, AndroidSources.Source>of();
        String source = KotlinCatalog.render(getPackageName().get(), catalog,
            androidCompose ? getAndroidNamespace().get() : null,
            androidCompose ? androidSources : java.util.Map.of());
        var directory = getOutputDirectory().get().getAsFile().toPath();
        Files.createDirectories(directory);
        writeSource(directory.resolve("RiveAssets.kt"), source);
    }

    private void writeSource(java.nio.file.Path output, String source) throws IOException {
        var staging = Files.createTempFile(getTemporaryDir().toPath(), "RiveAssets", ".kt");
        try {
            Files.writeString(staging, source, StandardCharsets.UTF_8);
            Files.move(staging, output, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(staging);
        }
    }

    private File unpackHostBinary() throws IOException {
        if (getHostArchive().getFiles().size() != 1) {
            throw new GradleException("Expected one host rive-catalog ZIP. Configure the release dependency repository or an executable override.");
        }
        boolean linux = RiveAssetsPlugin.hostClassifier(System.getProperty("os.name"), System.getProperty("os.arch")).equals("linux-x86_64");
        return HostArchive.unpack(getHostArchive().getSingleFile(), getTemporaryDir(), linux);
    }
}
