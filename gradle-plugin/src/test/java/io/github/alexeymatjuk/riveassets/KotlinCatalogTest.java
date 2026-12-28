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
                  "stateMachines":[{"name":"Launch","numericRoutes":[{"layer":"Main","layerIndex":0,
                    "sourceState":1,"destinationState":3,"timelineIndex":0,"value":5,
                    "numberBindingPath":[0,0],"triggerBindingPaths":[[0,1]],
                    "numberPropertyName":"target","triggerPropertyNames":["go"]}]}]}],
                "viewModels":[{"name":"Controls","properties":[{"name":"target","type":"ViewModelPropertyNumber"}]}]
              },
              "includesMetadata":true
            }]
            """);
        var source = KotlinCatalog.render("test.assets", catalog);
        assertTrue(source.contains("val asset_when: RiveAsset"));
        assertTrue(source.contains("rocket-\\$1"));
        assertTrue(source.contains("RiveTimeline(\"Flight\", 48, 24, 1.0, 1, 0, 48, 2.0)"));
        assertFalse(source.contains("RiveSelection"));
        assertFalse(source.contains("RivePhase"));
        assertFalse(source.contains("val selection:"));
        assertTrue(source.contains("val includesMetadata: Boolean"));
        assertTrue(source.contains("RiveNumericRoute(\"Main\", 0, 1, 3, 0, 5.0"));
        assertTrue(source.contains("val numberPropertyName: String?"));
        assertTrue(source.contains("val triggerPropertyNames: List<String?>"));
        assertTrue(source.contains("listOf(0, 0), listOf(listOf(0, 1)), \"target\", listOf(\"go\")"));
    }

    @Test public void coreMetadataStillProvidesScopedPaths() {
        var source = KotlinCatalog.render("test.assets", List.of(coreAsset()));
        assertTrue(source.contains("RiveArtboard(\"Panel\", 320.0, 540.0, null, emptyList(), listOf(RiveStateMachine(\"Main\", emptyList())))"));
        assertTrue(source.contains("RiveAsset(\"sample\", \"sample\""));
        assertTrue(source.contains("object Main : RivePath"));
        assertTrue(source.contains(", false)"));
        assertFalse(source.contains("RiveTimeline(\""));
    }

    @Test public void eachAssetRequiresValidDimensionsAndAnArtboard() {
        var asset = coreAsset();
        var metadata = new java.util.HashMap<String,Object>(Map.of("majorVersion", 7, "minorVersion", 4,
            "unknownObjectTypes", List.of(), "viewModels", List.of()));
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

    @Test public void oldPayloadShapeAndMissingIncludesMetadataAreRejected() {
        var asset = coreAsset();
        asset.put("selection", Map.of("artboardIndex", 0));
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        asset.remove("selection");
        asset.remove("includesMetadata");
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        asset.put("includesMetadata", "true");
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
    }

    @Test public void resolvedTriggerNamesMustBePresentAndAlignWithRawPaths() {
        var asset = coreAsset();
        var route = new java.util.HashMap<String,Object>(Map.of(
            "layer", "Main", "layerIndex", 0, "sourceState", 1, "destinationState", 3,
            "timelineIndex", 0, "value", 5, "numberBindingPath", List.of(0, 0),
            "triggerBindingPaths", List.of(List.of(0, 1), List.of(1, 2))));
        asset.put("metadata", Map.of("majorVersion", 7, "minorVersion", 4,
            "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540,
                "timelines", List.of(), "stateMachines", List.of(Map.of("name", "Main", "numericRoutes", List.of(route))))),
            "unknownObjectTypes", List.of(), "viewModels", List.of()));
        asset.put("includesMetadata", true);
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        route.put("triggerPropertyNames", List.of("go"));
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
        route.put("triggerPropertyNames", java.util.Arrays.asList("go", null));
        var source = KotlinCatalog.render("test.assets", List.of(asset));
        assertTrue(source.contains("listOf(0, 0), listOf(listOf(0, 1), listOf(1, 2)), null, listOf(\"go\", null)"));
        route.put("triggerPropertyNames", List.of("go", 42));
        assertThrows(GradleException.class, () -> KotlinCatalog.render("test.assets", List.of(asset)));
    }

    private static java.util.HashMap<String,Object> coreAsset() {
        return new java.util.HashMap<>(Map.of("resource", "sample", "identifier", "sample", "includesMetadata", false,
            "metadata", Map.of("majorVersion", 7, "minorVersion", 4,
                "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540,
                    "timelines", List.of(), "stateMachines", List.of(Map.of("name", "Main", "numericRoutes", List.of())))),
                "unknownObjectTypes", List.of(), "viewModels", List.of())));
    }

    @Test public void splitsLongListsAndPreservesEntries() {
        var assets = new ArrayList<Map<String,Object>>();
        for (int i=0; i<60; i++) assets.add(Map.of(
            "identifier", "example"+i, "resource", "file"+i, "includesMetadata", false,
            "metadata", Map.of("majorVersion",7,"minorVersion",4,
                "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540,
                    "timelines", List.of(), "stateMachines", List.of())),
                "unknownObjectTypes", List.of(), "viewModels", List.of())));
        var source = KotlinCatalog.render("test.assets", assets);
        assertTrue(source.contains("RiveAssets.asset_example59"));
        assertTrue(source.contains("private fun catalogList"));
    }

    @Test public void invalidPackageAndHostFailClearly() {
        assertThrows(GradleException.class, () -> KotlinCatalog.render("x.class", List.of()));
        assertEquals("macos-aarch64", RiveAssetsPlugin.hostClassifier("Mac OS X","arm64"));
        assertEquals("macos-x86_64", RiveAssetsPlugin.hostClassifier("Mac OS X","x86_64"));
        assertEquals("linux-x86_64", RiveAssetsPlugin.hostClassifier("Linux","amd64"));
        assertThrows(GradleException.class, () -> RiveAssetsPlugin.hostClassifier("Windows","amd64"));
    }
}
