package io.github.alexeymatjuk.riveassets;

import org.gradle.api.GradleException;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.Assert.*;

public class AndroidSourcesTest {
    @Rule public TemporaryFolder tmp = new TemporaryFolder();

    @Test public void onlyPackagedFilesAcquireTheirOwnSource() throws IOException {
        File raw = file("custom-res/raw/opening_panel.riv");
        File asset = file("custom-assets/characters/welcome.riv");
        File generic = file("external/metadata_only.riv");
        var sources = AndroidSources.resolve(List.of(raw, asset, generic), Set.of(raw), Set.of(asset),
            Set.of(raw), Set.of(asset), tmp.getRoot(), List.of("custom-assets"), List.of("custom-assets"));
        assertEquals(Map.of(
            "opening_panel", new AndroidSources.Source(true, "opening_panel"),
            "welcome", new AndroidSources.Source(false, "characters/welcome.riv")), sources);
        assertEquals("AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)", sources.get("opening_panel").kotlin());
        assertEquals("AndroidRiveSource.Asset(\"characters/welcome.riv\")", sources.get("welcome").kotlin());
    }

    @Test public void rawOverlaysQualifiersAndOtherExtensionsAreRejected() throws IOException {
        File raw = file("main/res/raw/panel.riv");
        for (File conflict : List.of(file("debug/res/raw/panel.riv"), file("main/res/raw-night/panel.riv"), file("other/res/raw/panel.txt"))) {
            assertThrows(GradleException.class, () -> AndroidSources.resolve(List.of(raw), Set.of(raw), Set.of(),
                Set.of(raw, conflict), Set.of(), tmp.getRoot(), List.of(), List.of()));
        }
        assertThrows(GradleException.class, () -> {
            File invalid = file("main/res/raw/bad-name.riv");
            AndroidSources.resolve(List.of(invalid), Set.of(invalid), Set.of(), Set.of(invalid), Set.of(), tmp.getRoot(), List.of(), List.of());
        });
    }

    @Test public void assetOverlayAndAmbiguousRootsAreRejected() throws IOException {
        File asset = file("main/assets/nested/panel.riv");
        File overlay = file("debug/assets/nested/panel.riv");
        assertThrows(GradleException.class, () -> AndroidSources.resolve(List.of(asset), Set.of(), Set.of(asset),
            Set.of(), Set.of(asset, overlay), tmp.getRoot(), List.of("main/assets"), List.of("main/assets", "debug/assets")));
        assertThrows(GradleException.class, () -> AndroidSources.resolve(List.of(asset), Set.of(), Set.of(asset),
            Set.of(), Set.of(asset), tmp.getRoot(), List.of("main/assets", "main/assets/nested"), List.of("main/assets", "main/assets/nested")));
    }

    @Test public void ignoredAssetsAreExcludedBeforeDiscovery() {
        var defaults = AndroidAssetFilter.patterns(List.of(), null);
        for (String name : List.of("_ignored", "CVS", "thumbs.db", "picasa.ini", "ignored.scc", "ignored~", ".hidden")) {
            assertTrue(name, AndroidAssetFilter.ignored(defaults, name, true));
        }
        assertFalse(AndroidAssetFilter.ignored(defaults, "_valid.riv", false));
        assertFalse(AndroidAssetFilter.ignored(defaults, "panel.riv", false));
        var custom = AndroidAssetFilter.patterns(List.of("!<file>skip*", "<dir>unused*", "*.riv"), null);
        assertTrue(AndroidAssetFilter.ignored(custom, "panel.riv", false));
        assertTrue(AndroidAssetFilter.ignored(custom, "unused-assets", true));
        assertFalse(AndroidAssetFilter.ignored(custom, "unused-assets", false));
        assertTrue(AndroidAssetFilter.ignored(AndroidAssetFilter.patterns(List.of(), "unused*"), "UNUSEDx", false));
        assertFalse(AndroidAssetFilter.ignored(AndroidAssetFilter.patterns(List.of("skip*"), "*"), "panel.riv", false));
    }

    private File file(String name) throws IOException {
        File file = new File(tmp.getRoot(), name);
        Files.createDirectories(file.toPath().getParent());
        Files.write(file.toPath(), new byte[]{1});
        return file;
    }
}
