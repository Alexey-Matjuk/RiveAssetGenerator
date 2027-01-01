package io.github.alexeymatjuk.riveassets;

import groovy.json.JsonSlurper;
import org.gradle.api.GradleException;
import org.junit.Test;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static org.junit.Assert.*;

public class KotlinCatalogTest {
    @Test public void rendersEmptyCatalog() {
        var source = KotlinCatalog.render("test.assets", List.of());
        assertTrue(source.contains("package test.assets"));
        assertTrue(source.contains("val entries: List<RiveAsset> by lazy { emptyList() }"));
    }

    @Test public void rendersObservedMetadataAndEscapesKotlinStrings() {
        Object catalog = new JsonSlurper().parseText("""
            [{
              "resource":"rocket-$1", "identifier":"when",
              "metadata":{
                "majorVersion":7, "minorVersion":4, "unknownObjectTypes":[1],
                "artboards":[{"name":"Fly","width":600,"height":540,"viewModelIndex":0,
                  "timelines":[{"name":"Flight","frames":48,"fps":24,"speed":1,"loopMode":1,
                    "workStart":0,"workEnd":48,"duration":2}],
                  "stateMachines":[{"name":"Launch"}]}],
                "viewModels":[{"name":"Controls","properties":[{"name":"target","type":"ViewModelPropertyNumber"}],
                  "instances":[],"isGlobal":false}], "enums":[]
              }
            }]
            """);
        var source = KotlinCatalog.render("test.assets", catalog);
        assertTrue(source.contains("object When : RiveAsset"));
        assertFalse(source.contains("val asset_"));
        assertTrue(source.contains("rocket-\\$1"));
        assertTrue(source.contains("RiveTimeline(\"Flight\", 48, 24, 1.0, 1, 0, 48, 2.0)"));
        assertFalse(source.contains("RiveSelection"));
        assertFalse(source.contains("RivePhase"));
        assertFalse(source.contains("val selection:"));
        assertTrue(source.contains("RiveStateMachine(\"Launch\")"));
        assertTrue(source.contains("RiveProperty(\"target\", \"ViewModelPropertyNumber\")"));
        assertFalse(source.contains("RiveNumericRoute"));
        assertFalse(source.contains("numericRoutes"));

    }

    @Test public void rendersBindingInventoryAndEscapesEnumKeys() {
        Object catalog = new JsonSlurper().parseText("""
            [{
              "resource":"chest", "identifier":"chest",
              "metadata":{
                "majorVersion":7, "minorVersion":4, "unknownObjectTypes":[],
                "artboards":[{"name":"Panel","width":320,"height":540,"viewModelIndex":0,
                  "timelines":[],"stateMachines":[]}],
                "viewModels":[
                  {"name":"Chest","properties":[{"name":"Progress","type":"ViewModelPropertyNumber"},
                    {"name":"Child","type":"ViewModelPropertyViewModel","viewModelIndex":1},
                    {"name":"Mode","type":"ViewModelPropertyEnumCustom","enumIndex":0}],
                    "instances":[{"name":"Closed","index":0,"isDefault":true}],"isGlobal":false},
                  {"name":"Details","properties":[],"instances":[],"isGlobal":true}
                ],
                "enums":[{"name":"Appearance","cases":["Light","Dark $mode"]}]
              }
            }]
            """);
        var source = KotlinCatalog.render("test.assets", catalog);
        assertTrue(source.contains("RiveProperty(\"Child\", \"ViewModelPropertyViewModel\", 1, null)"));
        assertTrue(source.contains("RiveProperty(\"Mode\", \"ViewModelPropertyEnumCustom\", null, 0)"));
        assertTrue(source.contains("RiveViewModelInstance(\"Closed\", 0, true)"));
        assertTrue(source.contains("RiveViewModel(\"Details\", emptyList(), emptyList(), true)"));
        assertTrue(source.contains("RiveEnumDefinition(\"Appearance\", listOf(\"Light\", \"Dark \\$mode\"))"));
    }

    @Test public void coreMetadataStillProvidesScopedPaths() {
        var source = KotlinCatalog.render("test.assets", List.of(coreAsset()));
        assertTrue(source.contains("RiveArtboard(\"Panel\", 320.0, 540.0, null, emptyList(), listOf(RiveStateMachine(\"Main\")))"));
        assertTrue(source.contains("object Sample : RiveAsset"));
        assertTrue(source.contains("object Main : RiveStateMachinePath"));
        assertFalse(source.contains("RiveTimeline(\""));
    }

    @Test public void requiresBindingInventoryEvenWhenEmpty() {
        var asset = coreAsset();
        var model = new java.util.HashMap<String,Object>(Map.of("name", "Controls",
            "properties", List.of(), "instances", List.of(), "isGlobal", false));
        var metadata = new java.util.HashMap<String,Object>(Map.of("majorVersion", 7, "minorVersion", 4,
            "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540, "viewModelIndex", 0,
                "timelines", List.of(), "stateMachines", List.of())),
            "unknownObjectTypes", List.of(), "viewModels", List.of(model), "enums", List.of()));
        asset.put("metadata", metadata);
        assertTrue(KotlinCatalog.render("test.assets", List.of(asset)).contains(
            "RiveViewModel(\"Controls\", emptyList(), emptyList(), false)"));
        var sources = Map.of("sample", new AndroidSources.Source(true, "sample"));
        assertTrue(KotlinCatalog.render("test.assets", List.of(asset), "test.app", sources).contains("ControlsInstances"));
        for (String key : List.of("enums", "instances", "isGlobal")) {
            var row = key.equals("enums") ? metadata : model;
            var value = row.remove(key);
            assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
            assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset), "test.app", sources));
            row.put(key, null);
            assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
            assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset), "test.app", sources));
            row.put(key, value);
        }
    }

    @Test public void eachAssetRequiresValidDimensionsAndAnArtboard() {
        var asset = coreAsset();
        var metadata = new java.util.HashMap<String,Object>(Map.of("majorVersion", 7, "minorVersion", 4,
            "unknownObjectTypes", List.of(), "viewModels", List.of(), "enums", List.of()));
        asset.put("metadata", metadata);
        metadata.put("artboards", List.of());
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        var board = new java.util.HashMap<String,Object>(Map.of("name", "Zero", "width", 0, "height", 0,
            "timelines", List.of(), "stateMachines", List.of()));
        metadata.put("artboards", List.of(board));
        assertTrue(KotlinCatalog.render("test.assets", List.of(asset)).contains("RiveArtboard(\"Zero\", 0.0, 0.0"));
        board.remove("height");
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        for (Number invalid : List.of(-1, Double.POSITIVE_INFINITY, Double.NaN)) {
            board.put("height", invalid);
            assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        }
    }

    @Test public void invalidPayloadShapeAndMissingMetadataAreRejected() {
        var asset = coreAsset();
        asset.put("selection", Map.of("artboardIndex", 0));
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        asset.remove("selection");
        var metadata = asset.remove("metadata");
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        asset.put("metadata", metadata);
        asset.put("unexpectedField", true);
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
    }

    private static java.util.HashMap<String,Object> coreAsset() {
        return new java.util.HashMap<>(Map.of("resource", "sample", "identifier", "sample",
            "metadata", Map.of("majorVersion", 7, "minorVersion", 4,
                "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540,
                    "timelines", List.of(), "stateMachines", List.of(Map.of("name", "Main")))),
                "unknownObjectTypes", List.of(), "viewModels", List.of(), "enums", List.of())));
    }

    @Test public void splitsLongListsAndPreservesEntries() {
        var assets = new ArrayList<Map<String,Object>>();
        for (int i=0; i<60; i++) assets.add(Map.of(
            "identifier", "example"+i, "resource", "file"+i,
            "metadata", Map.of("majorVersion",7,"minorVersion",4,
                "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540,
                    "timelines", List.of(), "stateMachines", List.of())),
                "unknownObjectTypes", List.of(), "viewModels", List.of(), "enums", List.of())));
        var source = KotlinCatalog.render("test.assets", assets);
        assertTrue(source.contains("RiveAssets.Example59"));
        assertTrue(source.contains("private fun catalogList"));
    }

    @Test public void invalidPackageAndHostFailClearly() {
        assertThrows(GradleException.class, () -> KotlinCatalog.render("x.class", List.of()));
        assertEquals("macos-aarch64", RiveAssetsPlugin.hostClassifier("Mac OS X","arm64"));
        assertEquals("macos-aarch64", RiveAssetsPlugin.hostClassifier("Darwin","aarch64"));
        assertThrows(GradleException.class, () -> RiveAssetsPlugin.hostClassifier("Mac OS X","x86_64"));
        assertThrows(GradleException.class, () -> RiveAssetsPlugin.hostClassifier("Darwin","amd64"));
        assertEquals("linux-x86_64", RiveAssetsPlugin.hostClassifier("Linux","amd64"));
        assertEquals("linux-x86_64", RiveAssetsPlugin.hostClassifier("Linux","x86_64"));
        assertThrows(GradleException.class, () -> RiveAssetsPlugin.hostClassifier("Windows","amd64"));
    }
}
