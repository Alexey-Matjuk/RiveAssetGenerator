package io.github.alexeymatjuk.riveassets;

import org.gradle.api.Project;
import org.gradle.api.file.FileCollection;
import org.gradle.api.tasks.TaskProvider;
import org.jetbrains.kotlin.gradle.dsl.KotlinProjectExtension;

/** Loaded only when a consumer applies KGP; standalone generation needs no KGP. */
final class KotlinSourceWiring {
    static FileCollection resources(Project project, String name) {
        // Query the source directory set itself, not its raw source directories:
        // this preserves user-defined include/exclude filters and task dependencies.
        return project.getExtensions().getByType(KotlinProjectExtension.class)
            .getSourceSets().getByName(name).getResources().matching(patterns -> patterns.include("**/*.riv"));
    }

    static void wire(Project project, TaskProvider<GenerateRiveCatalog> generate, String name) {
        project.getExtensions().getByType(KotlinProjectExtension.class).getSourceSets()
            .matching(source -> source.getName().equals(name)).configureEach(source ->
                source.getKotlin().srcDir(generate.flatMap(GenerateRiveCatalog::getOutputDirectory)));
    }
}
