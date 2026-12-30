package io.github.alexeymatjuk.riveassets;

import org.junit.Test;
import java.util.List;
import java.util.Map;
import static org.junit.Assert.*;

public class KotlinPathsTest {
    @Test public void defaultsAndScopedNamesDoNotChangeMetadata() {
        var opening = asset("opening_panel", "openingPanel",
            board("Panel", "Main controls"), board("Other", "Other machine"));
        var unrelated = asset("unrelated", "unrelated", board("Panel", "Main controls"));
        String source = KotlinCatalog.render("sample.generated", List.of(opening, unrelated));
        assertFalse(source.contains("val asset_"));
        assertTrue(source.contains("object OpeningPanel : RiveAsset"));
        assertTrue(source.contains("listOf(RiveAssets.OpeningPanel, RiveAssets.Unrelated)"));
        assertTrue(source.contains("val entries: List<RiveAsset>"));
        assertTrue(source.contains("override val resource: String = \"opening_panel\""));
        assertTrue(source.contains("override val identifier: String = \"openingPanel\""));
        assertTrue(source.contains("override val metadata: RiveMetadata by lazy {"));
        assertTrue(source.contains("object Panel : RivePath {"));
        assertTrue(source.contains("val asset: RiveAssets.OpeningPanel get() = RiveAssets.OpeningPanel"));
        assertTrue(source.contains("val metadata: RiveArtboard get() = asset.metadata.artboards[0]"));
        assertTrue(source.contains("override val artboardName: String get() = metadata.name"));
        assertTrue(source.contains("val artboard: RiveAssets.OpeningPanel.Panel get() = RiveAssets.OpeningPanel.Panel"));
        assertTrue(source.contains("val metadata: RiveStateMachine get() = artboard.metadata.stateMachines[0]"));
        assertTrue(source.contains("override val stateMachineName: String get() = metadata.name"));
        assertTrue(source.contains("val artboard: RiveAssets.Unrelated.Panel get() = RiveAssets.Unrelated.Panel"));
    }

    @Test public void allSelectionLevelsExposeNonoptionalSizeFromTheirOwningArtboard() {
        var opening = asset("opening_panel", "openingPanel",
            board("Panel", "Main controls"), board("Other", "Other machine"));
        String source = KotlinCatalog.render("sample.generated", List.of(opening));
        assertTrue(source.contains("data class RiveSize(val width: Double, val height: Double)"));
        assertTrue(source.contains("val size: RiveSize"));
        assertTrue(source.contains("override val size: RiveSize get() = metadata.artboards[0].size"));
        assertTrue(source.contains("val metadata: RiveArtboard get() = asset.metadata.artboards[1]"));
        assertTrue(source.contains("override val size: RiveSize get() = artboard.size"));
        assertTrue(source.contains("override val size: RiveSize get() = metadata.size"));
        assertFalse(source.contains("artboardSize"));
    }

    @Test public void ambiguousRawNamesPreserveInventoryButCannotBeSelected() {
        var opening = asset("sample", "sample",
            board("Duplicate", "Unused"), board("Duplicate", "Different"),
            board("Panel", "Same", "Same", "Main controls", "Main-controls"));
        String source = KotlinCatalog.render("sample.generated", List.of(opening));
        assertEquals(2, occurrences(source, "RiveArtboard(\"Duplicate\""));
        assertEquals(2, occurrences(source, "RiveStateMachine(\"Same\""));
        assertTrue(source.contains("Artboard name \\\"Duplicate\\\" is ambiguous"));
        assertTrue(source.contains("State machine name \\\"Same\\\" is ambiguous"));
        assertTrue(source.contains("level = DeprecationLevel.ERROR)"));
        assertFalse(source.contains("object Duplicate : RivePath"));
        assertFalse(source.contains("object Same : RivePath"));
        assertTrue(source.contains("object MainControls : RivePath"));
        assertTrue(source.contains("object MainControls_2 : RivePath"));
        assertTrue(source.contains("asset.metadata.artboards[2]"));
    }

    @Test public void collisionsAndUnusualNamesAreDeterministicAndOwnerScoped() {
        var assets = List.of(
            asset("first", "example", board("PANEL", "Rive path"), board("Panel", "Main")),
            asset("second", "Example", board("Panel", "Main"), board("123", "雪")));
        String first = KotlinCatalog.render("sample.generated", assets);
        assertEquals(first, KotlinCatalog.render("sample.generated", assets));
        assertTrue(first.contains("object Example : RiveAsset"));
        assertTrue(first.contains("object Example_2 : RiveAsset"));
        assertTrue(first.contains("object PANEL : RivePath"));
        assertTrue(first.contains("object Panel_2 : RivePath"));
        assertTrue(first.contains("object RivePath_2 : RivePath"));
        assertTrue(first.contains("object Item123 : RivePath"));
        assertTrue(first.contains("object _u96EA_ : RivePath"));
        assertTrue(first.contains("get() = RiveAssets.Example_2.Panel"));
    }

    @Test public void generatedTypesAndAnnotationNamesCannotBeShadowedAtAnyScope() {
        var assets = List.of(
            asset("string", "string", board("String", "String", "Deprecated", "DeprecationLevel", "Size", "RiveSize"),
                board("Deprecated", "RiveAsset"), board("DeprecationLevel", "List"), board("Size", "Size"), board("RiveSize", "RiveSize")),
            asset("rive-asset", "riveAsset", board("RiveMetadata", "RiveArtboard"), board("Metadata", "Asset", "Artboard", "Identifier", "IncludesMetadata")),
            asset("list", "list", board("List", "Map")),
            asset("case-collision", "String", board("String", "String")));
        String source = KotlinCatalog.render("sample.generated", assets);
        for (String reserved : List.of("String", "Deprecated", "DeprecationLevel", "RiveAsset",
            "RiveMetadata", "RiveArtboard", "List", "Map", "RiveSize", "Size", "Metadata", "Asset", "Artboard", "Identifier", "IncludesMetadata")) {
            assertTrue(source, source.contains("object " + reserved + "_2 : RivePath") || source.contains("object " + reserved + "_2 : RiveAsset"));
            assertFalse(source, source.contains("object " + reserved + " : RivePath") || source.contains("object " + reserved + " : RiveAsset"));
        }
        assertTrue(source.contains("object String_3 : RiveAsset"));
        assertTrue(source.contains("get() = RiveAssets.String_2.String_2"));
        assertTrue(source.contains("RiveStateMachine(\"Deprecated\")"));
        assertTrue(source.contains("object RiveAsset_2 : RiveAsset"));
        assertTrue(source.contains("val entries: List<RiveAsset>"));
    }

    @Test public void aliasKeepsFilenameAndAuthoredDefaultPath() {
        var entry = asset("opening_panel", "panelAlias",
            board("Panel", "Main"), board("Other", "Alternate"));
        String source = KotlinCatalog.render("sample.generated", List.of(entry));
        assertTrue(source.contains("object PanelAlias : RiveAsset {"));
        assertTrue(source.contains("override val resource: String = \"opening_panel\""));
        assertTrue(source.contains("override val identifier: String = \"panelAlias\""));
        assertTrue(source.contains("val asset: RiveAssets.PanelAlias get() = RiveAssets.PanelAlias"));
        assertTrue(source.contains("get() = RiveAssets.PanelAlias.Panel"));
        assertFalse(source.contains("object OpeningPanel : RiveAsset"));
    }

    @Test public void androidAdapterBindsAliasesAndChildrenToTheirActualPackagedSource() {
        var assets = List.of(asset("opening_panel", "opening", board("Panel", "Main controls")),
            asset("custom", "custom", board("Panel", "Main controls")));
        var source = KotlinCatalog.render("sample.generated", assets, "sample.feature",
            Map.of("opening_panel", new AndroidSources.Source(true, "opening_panel")));
        assertTrue(source.contains("import `sample`.`feature`.R as AndroidResourceIds"));
        assertTrue(source.contains("object Opening : RiveAsset, AndroidRivePath"));
        assertTrue(source.contains("AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)"));
        assertTrue(source.contains("get() = asset.androidSource"));
        assertTrue(source.contains("val artboard: RiveAssets.Opening.Panel"));
        assertTrue(source.contains("object Custom : RiveAsset"));
        assertFalse(source.contains("object Custom : RiveAsset, AndroidRivePath"));
        var generic = KotlinCatalog.render("sample.generated", assets);
        assertFalse(generic.contains("AndroidResourceIds"));
        assertFalse(generic.contains("AndroidRivePath"));
        assertFalse(generic.contains("AndroidRiveSource"));
    }

    @Test public void composeAdapterKeepsStockLifecycleAndErrorSlots() {
        String source = AndroidComposeCatalog.render("sample.generated");
        assertTrue(source.contains("@RawRes resourceId: Int"));
        assertTrue(source.contains("path: AndroidRivePath"));
        assertTrue(source.contains("RiveFileSource.RawRes.from(source.id)"));
        assertTrue(source.contains("rememberRiveFile(source, worker)"));
        assertTrue(source.contains("rememberArtboardResult(file, artboardName)"));
        assertTrue(source.contains("rememberStateMachineResult(board, machineName)"));
        assertTrue(source.contains("catch (cancelled: CancellationException)"));
        assertTrue(source.contains("throw cancelled"));
        assertTrue(source.contains("error(loaded.throwable)"));
        assertTrue(source.contains("playing = presentation.playing"));
        assertFalse(source.contains("getIdentifier"));
        assertFalse(source.contains("withFrameNanos"));
    }

    @Test public void bindingSchemasAreScopedAndOptInWithTypedPropertiesAndPresets() {
        var model = Map.of("name", "Chest", "instances", List.of(
                Map.of("name", "Closed", "index", 0, "isDefault", true),
                Map.of("name", "Open", "index", 1, "isDefault", false)),
            "properties", List.of(Map.of("name", "Progress", "type", "ViewModelPropertyNumber"),
                Map.of("name", "Child", "type", "ViewModelPropertyViewModel", "viewModelIndex", 1),
                Map.of("name", "Mode", "type", "ViewModelPropertyEnumCustom", "enumIndex", 0),
                Map.of("name", "Completed", "type", "ViewModelPropertyTrigger")));
        var child = Map.of("name", "Details", "instances", List.of(), "properties", List.of(
            Map.of("name", "Visible", "type", "ViewModelPropertyBoolean"),
            Map.of("name", "Dismissed", "type", "ViewModelPropertyTrigger"),
            Map.of("name", "Parent", "type", "ViewModelPropertyViewModel", "viewModelIndex", 0)));
        var metadata = Map.of("majorVersion", 7, "minorVersion", 4, "unknownObjectTypes", List.of(),
            "artboards", List.of(Map.of("name", "Panel", "width", 320, "height", 540, "viewModelIndex", 0,
                "timelines", List.of(), "stateMachines", List.of(Map.of("name", "Main"))), board("Other", "Other")),
            "viewModels", List.of(model, child), "enums", List.of(Map.of("name", "Mode", "cases", List.of("Off", "On"))));
        var asset = Map.of("resource", "chest", "identifier", "chest", "metadata", metadata);
        var source = KotlinCatalog.render("sample.generated", List.of(asset), "sample.feature",
            Map.of("chest", new AndroidSources.Source(true, "chest")));
        assertTrue(source.contains("object Panel : RiveBindablePath<RiveAssets.Chest.BindingSchemas.ChestViewModels>"));
        assertTrue(source.contains("object Main : RiveBindablePath<RiveAssets.Chest.BindingSchemas.ChestViewModels>"));
        assertTrue(source.contains("object Other : AndroidRivePath"));
        assertTrue(source.contains("class ChestProperties internal constructor()"));
        assertTrue(source.contains("val progress = RiveBindingKey.number(\"Progress\")"));
        assertTrue(source.contains("val childVisible = RiveBindingKey.boolean(\"Child/Visible\")"));
        assertTrue(source.contains("val completed = RiveTriggerKey.trigger(\"Completed\")"));
        assertTrue(source.contains("val childDismissed = RiveTriggerKey.trigger(\"Child/Dismissed\")"));
        assertFalse(source.contains("RiveBindingKey.trigger"));
        assertFalse(source.contains("Child/Parent/Completed"));
        assertTrue(source.contains("val closed = RivePreset(RiveAssets.Chest.metadata.viewModels[0].instances[0])"));
        assertTrue(source.contains("RiveModel(RiveAssets.Chest.metadata.viewModels[0], ChestProperties(), ChestInstances(), { properties -> listOf(properties.childDismissed, properties.completed) })"));
        assertTrue(source.contains("get() = RiveAssets.Chest.BindingSchemas.ChestViewModels.shared"));
        assertTrue(source.contains("val mode = RiveBindingKey.enumeration(\"Mode\""));
        assertFalse(source.contains("Child/Parent/Progress"));
        var generic = KotlinCatalog.render("sample.generated", List.of(asset));
        assertFalse(generic.contains("RiveBindablePath"));
        assertFalse(generic.contains("BindingSchemas"));
        assertFalse(generic.contains("RiveTriggerKey"));
    }

    @Test public void renderOnlyCatalogDoesNotReserveUnusedBindingNames() {
        var assets = List.of(asset("binding_schemas", "bindingSchemas", board("View Models", "RiveBindablePath")));
        var generic = KotlinCatalog.render("sample.generated", assets);
        assertTrue(generic.contains("object BindingSchemas : RiveAsset"));
        assertTrue(generic.contains("object ViewModels : RivePath"));
        assertTrue(generic.contains("object RiveBindablePath : RivePath"));
        var android = KotlinCatalog.render("sample.generated", assets, "sample.feature",
            Map.of("binding_schemas", new AndroidSources.Source(true, "binding_schemas")));
        assertTrue(android.contains("object BindingSchemas : RiveAsset, AndroidRivePath"));
        assertTrue(android.contains("object ViewModels : AndroidRivePath"));
        assertTrue(android.contains("object RiveBindablePath : AndroidRivePath"));
    }

    @Test public void boundViewUsesOneConfirmedInstanceAndRefreshesBindingDestinations() {
        var source = AndroidComposeCatalog.render("sample.generated");
        assertTrue(source.contains("key(configuration.path, configuration.source, resolved)"));
        assertTrue(source.contains("rememberViewModelInstanceResult(file, configuration.source)"));
        assertTrue(source.contains("viewModelInstance = instance"));
        assertTrue(source.contains("rememberUpdatedState(this)"));
        assertTrue(source.contains("currentCoroutineContext().ensureActive()"));
        assertTrue(source.contains("worker.getNumberProperty(instance.instanceHandle, path)"));
        assertTrue(source.contains("instance.setNumber(path, value)"));
        assertTrue(source.contains("instance.getNumberFlow(path)"));
        assertTrue(source.contains("statuses.any { it is Result.Loading } -> loading()"));
    }

    @Test public void assetViewWorkerIsSharedOnlyByDefaultAndCommittedLifecycle() {
        var source = AndroidComposeCatalog.render("sample.generated");
        assertEquals(2, occurrences(source, "worker: CommandQueue? = null"));
        assertTrue(source.contains("worker: CommandQueue,"));
        assertTrue(source.contains("WithAssetWorker(worker, loading, error)"));
        assertTrue(source.contains("DisposableEffect(lifecycle)"));
        assertTrue(source.contains("LocalLifecycleOwner.current.lifecycle"));
        assertTrue(source.contains("IdentityHashMap<K, Entry<W>>()"));
        assertTrue(source.contains("key(supplied) { content(supplied) }"));
        assertTrue(source.contains("onDispose { lease?.close() }"));
        assertFalse(source.contains(".withLifecycle("));
    }

    @Test public void presentationUsesNativeDefaultsAndNeverChangesLoadedResourceIdentity() {
        var source = AndroidComposeCatalog.render("sample.generated");
        assertEquals(2, occurrences(source, "frameRate: RiveFrameRate = RiveFrameRate.Unbounded"));
        assertEquals(2, occurrences(source, "frameRate: RiveFrameRate? = null"));
        assertEquals(2, occurrences(source, "respectReducedMotion: Boolean? = null"));
        assertTrue(source.contains("val LocalRiveFrameRate = compositionLocalOf<RiveFrameRate> { RiveFrameRate.Unbounded }"));
        assertTrue(source.contains("val LocalRivePaused = compositionLocalOf { false }"));
        assertTrue(source.contains("val LocalRiveRespectReducedMotion = compositionLocalOf { false }"));
        assertTrue(source.contains("frameRate ?: LocalRiveFrameRate.current"));
        assertTrue(source.contains("respectReducedMotion ?: LocalRiveRespectReducedMotion.current"));
        assertTrue(source.contains("RiveAssetContainer(configuration.path.size, modifier)"));
        assertTrue(source.contains("Settings.Global.ANIMATOR_DURATION_SCALE"));
        assertTrue(source.contains("if (!respect) return false"));
        assertTrue(source.contains("resolver.unregisterContentObserver(observer)"));
        assertTrue(source.contains("lifecycle.removeObserver(lifecycleObserver)"));
        assertTrue(source.contains("if (event == Lifecycle.Event.ON_RESUME) refresh()"));
        assertTrue(source.contains("frameRate = presentation.frameRate"));
        assertTrue(source.contains("backgroundColor = presentation.backgroundColor"));
        assertTrue(source.contains("pointerInputMode = presentation.pointerInputMode"));
        assertTrue(source.contains("semantics = presentation.semantics, focus = presentation.focus"));
        assertTrue(source.contains("key(configuration.path, configuration.source, resolved)"));
        assertTrue(source.contains("rememberRiveFile(source, worker)"));
        assertTrue(source.contains("rememberViewModelInstanceResult(file, configuration.source)"));
        assertFalse(source.contains("key(presentation"));
        assertFalse(source.contains("LocalRiveWorker"));
        assertFalse(source.contains("LocalRiveFit"));
    }

    @Test public void triggerListenersUseNativeEventsAndDoNotReplaceLiveRenderer() {
        var source = AndroidComposeCatalog.render("sample.generated");
        assertTrue(source.contains("property: KProperty1<P, RiveTriggerKey>"));
        assertTrue(source.contains("triggers.map { if (it.property.path == key.path) listener else it }"));
        assertTrue(source.contains("triggerKeys, bindings + RiveBinding(key, to, initialSource), triggers"));
        assertTrue(source.contains("collectRiveTriggerEvents(instance.getTriggerFlow(property.path))"));
        assertTrue(source.contains("rememberUpdatedState(action)"));
        assertTrue(source.contains("configuration.triggerKeys.map { property ->"));
        assertTrue(source.contains("configuration.triggers.firstOrNull"));
        assertTrue(source.contains("latest()?.invoke()"));
        assertFalse(source.contains("configuration.triggers.map { trigger ->"));
        assertTrue(source.contains("LaunchedEffect(instance, property.path)"));
        assertTrue(source.contains("key(\"trigger\", property.path)"));
        assertTrue(source.contains("!hasPresented && triggerStatuses.any"));
        assertTrue(source.contains("if (!hasPresented) SideEffect { hasPresented = true }"));
        assertTrue(source.contains("instance.getViewModelName()"));
        assertFalse(source.contains("fireTrigger("));
        assertFalse(source.contains("triggerPropertyFlow.conflate"));
    }

    @SafeVarargs
    private static Map<String,Object> asset(String resource, String id, Map<String,Object>... boards) {
        return Map.of("resource", resource, "identifier", id, "metadata",
            Map.of("majorVersion", 7, "minorVersion", 4, "artboards", List.of(boards),
                "unknownObjectTypes", List.of(), "viewModels", List.of()));
    }

    private static Map<String,Object> board(String name, String... machines) {
        return Map.of("name", name, "width", 600, "height", 540, "timelines", List.of(),
            "stateMachines", java.util.Arrays.stream(machines)
                .map(machine -> Map.of("name", machine)).toList());
    }

    private static long occurrences(String text, String value) {
        return java.util.regex.Pattern.compile(java.util.regex.Pattern.quote(value)).matcher(text).results().count();
    }
}
