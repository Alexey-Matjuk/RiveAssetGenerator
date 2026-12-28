package io.github.alexeymatjuk.riveassets;

import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.provider.Property;

/** Consumer settings for the host-side Rive catalog generator. */
public abstract class RiveAssetsExtension {
    public abstract RegularFileProperty getExecutable();
    public abstract RegularFileProperty getConfigFile();
    public abstract Property<String> getPackageName();
    public abstract Property<Boolean> getAndroidCompose();
}
