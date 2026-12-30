#!/usr/bin/env bash
# Real Android compiler/package smoke against a published plugin marker and host ZIP.
# Requires JDK 17+, Gradle 8.14.1 and Android SDK 36 (ANDROID_HOME or ANDROID_SDK_ROOT).
# Usage: GRADLE=gradle ./smoke/android.sh REPOSITORY_URL VERSION [--offline]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
export RIVE_SMOKE_REPOSITORY="${1:?Maven repository URL required}" RIVE_SMOKE_VERSION="${2:?Publication version required}"
shift 2
unset RIVE_CATALOG_EXECUTABLE
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
test -d "$sdk/platforms/android-36" || { echo "Android SDK 36 required" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rc=$?; if [ "$rc" -eq 0 ]; then rm -rf "$work"; else echo "Android smoke logs: $work" >&2; fi' EXIT
# AGP tracks the existence of its SDK metadata cache in the Gradle configuration
# cache. Isolate and create it before the first configuration, not during build.
export ANDROID_USER_HOME="$work/android-user-home"
export XDG_CONFIG_HOME="$work/xdg-config"
mkdir -p "$ANDROID_USER_HOME/cache" "$XDG_CONFIG_HOME/.android/cache"
cd "$work"
cat > settings.gradle.kts <<'KTS'
pluginManagement {
    resolutionStrategy.eachPlugin {
        when (requested.id.id) {
            "org.jetbrains.kotlin.android" -> useModule("org.jetbrains.kotlin:kotlin-gradle-plugin:${requested.version}")
            "org.jetbrains.kotlin.plugin.compose" -> useModule("org.jetbrains.kotlin:compose-compiler-gradle-plugin:${requested.version}")
            "com.android.application" -> useModule("com.android.tools.build:gradle:${requested.version}")
            "io.github.alexey-matjuk.rive-assets" -> useVersion(System.getenv("RIVE_SMOKE_VERSION"))
        }
    }
    repositories {
        maven {
            url = uri(System.getenv("RIVE_SMOKE_REPOSITORY"))
            content { includeGroup("io.github.alexey-matjuk"); includeGroup("io.github.alexey-matjuk.rive-assets") }
        }
        google()
        gradlePluginPortal()
        mavenCentral()
    }
}
dependencyResolutionManagement {
    repositories {
        maven {
            url = uri(System.getenv("RIVE_SMOKE_REPOSITORY"))
            content { includeGroup("io.github.alexey-matjuk") }
        }
        google()
        mavenCentral()
    }
}
rootProject.name = "rive-android-smoke"
KTS
cat > build.gradle.kts <<'KTS'
plugins {
    id("com.android.application") version "8.13.2"
    kotlin("android") version "2.1.20"
    id("org.jetbrains.kotlin.plugin.compose") version "2.1.20"
    id("io.github.alexey-matjuk.rive-assets") version "0.0.0"
}
android {
    namespace = "sample.feature"
    sourceSets.getByName("main").res.setSrcDirs(listOf("custom-res"))
    sourceSets.getByName("main").assets.setSrcDirs(listOf("custom-assets"))
    compileSdk = 36
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "sample.demo"
        minSdk = 21
        targetSdk = 36
    }
    buildFeatures { compose = true }
}
riveAssets { androidCompose.set(true) }
kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.11.01"))
    implementation("androidx.compose.runtime:runtime")
    implementation("androidx.compose.ui:ui")
    implementation("app.rive:rive-android:11.17.2")
    testImplementation("junit:junit:4.13.2")
}
KTS
printf 'sdk.dir=%s\n' "$sdk" > local.properties
echo android.useAndroidX=true > gradle.properties
mkdir -p src/main/kotlin
echo '<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application /></manifest>' > src/main/AndroidManifest.xml
cat > RiveCatalog.json <<'JSON'
{"aliases":{"asset_panel":"assetAlias"}}
JSON
python3 "$here/fixture.py" custom-res/raw/opening_panel.riv
python3 "$here/fixture.py" custom-assets/characters/asset_panel.riv
python3 "$here/fixture.py" custom-res/raw/chest.riv --trigger-bindings
python3 "$here/fixture.py" custom-assets/characters/chest_other.riv --trigger-bindings
python3 "$here/fixture.py" catalog-only/not_declared.riv
python3 "$here/fixture.py" src/main/res/raw/old_default.riv
python3 "$here/fixture.py" src/main/assets/old_assets.riv
python3 "$here/fixture.py" custom-assets/_ignored/ignored_asset.riv
python3 "$here/fixture.py" custom-assets/CVS/ignored_asset2.riv
python3 "$here/fixture.py" custom-res/raw-night/qualifier_only.riv
python3 "$here/fixture.py" src/debug/assets/debug_only.riv
python3 "$here/fixture.py" src/test/res/raw/opening_panel.riv
cat > src/main/kotlin/Consumer.kt <<'KTS'
package sample
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import app.rive.Fit
import app.rive.Alignment
import app.rive.rememberRiveWorker
import rive.generated.Rive
import rive.generated.RiveAssets
import sample.feature.R
@Composable fun NativePaths() {
    val worker = rememberRiveWorker()
    Rive(R.raw.opening_panel, worker)
    Rive(RiveAssets.OpeningPanel, worker)
    Rive(RiveAssets.OpeningPanel.Panel, worker)
    Rive(RiveAssets.OpeningPanel.Panel.Main, worker, modifier = Modifier, playing = false,
         fit = Fit.Contain(Alignment.Center), loading = {}, error = { throw it })
    Rive(RiveAssets.AssetAlias.Panel.Main, worker)
}
fun fullMetadata() = RiveAssets.OpeningPanel.metadata.artboards.first().timelines.first().duration
fun sameMetadata() = RiveAssets.OpeningPanel.Panel.Main.artboard.metadata.stateMachines.first() ===
    RiveAssets.OpeningPanel.Panel.Main.metadata
KTS
cat > src/main/kotlin/BoundConsumer.kt <<'KTS'
package sample
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import app.rive.rememberRiveWorker
import rive.generated.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestViewModels
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestInstances
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestProperties
import rive.generated.RiveBindingInitialSource
import rive.generated.viewModel
@Composable fun BoundPaths() {
    val worker = rememberRiveWorker()
    val progress = remember { mutableFloatStateOf(0.5f) }
    RiveAssetView(RiveAssets.Chest)
    RiveAssetView(RiveAssets.Chest, worker = worker)
    RiveAssetView(RiveAssets.Chest.Panel.Main.viewModel(ChestViewModels::chest)
        .bind(ChestProperties::progress, to = progress))
    RiveAssetView(RiveAssets.Chest.Panel.Main.viewModel(ChestViewModels::chest, instance = ChestInstances::closed)
        .onTrigger(ChestProperties::completed) {}
        .onTrigger(ChestProperties::childDismissed) {})
    RiveAssetView(RiveAssets.Chest.Panel.Main.viewModel(ChestViewModels::chest)
        .onTrigger(ChestProperties::completed) {}
        .bind(ChestProperties::progress, to=progress))
    RiveAssetView(RiveAssets.Chest.Panel.Main.viewModel(ChestViewModels::chest,
        instance = ChestInstances::closed).bind(ChestProperties::progress, to = progress), worker)
    RiveAssetView(RiveAssets.Chest.Panel.viewModel(ChestViewModels::chest)
        .bind(ChestProperties::progress, to = progress, initialSource = RiveBindingInitialSource.Rive), worker)
}
KTS
cat > src/main/kotlin/PresentationConsumer.kt <<'KTS'
package sample
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import app.rive.ExperimentalRiveFocus
import app.rive.ExperimentalRiveSemantics
import app.rive.RiveFrameRate
import app.rive.RiveFocusMode
import app.rive.RiveSemanticsMode
import app.rive.RivePointerInputMode
import app.rive.rememberRiveWorker
import rive.generated.*
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestViewModels
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestProperties
@OptIn(ExperimentalRiveFocus::class, ExperimentalRiveSemantics::class)
@Composable fun PresentationPaths() {
    val worker = rememberRiveWorker()
    val progress = remember { mutableFloatStateOf(0.5f) }
    val scene = RiveAssets.Chest.Panel.Main
    CompositionLocalProvider(
        LocalRivePaused provides true,
        LocalRiveFrameRate provides RiveFrameRate.Capped(24f),
        LocalRiveRespectReducedMotion provides true
    ) {
        RiveAssetView(scene)
        RiveAssetView(scene.viewModel(ChestViewModels::chest).bind(ChestProperties::progress, to=progress),
            worker=worker, playing=true, frameRate=RiveFrameRate.Unbounded, respectReducedMotion=false,
            backgroundColor=0xff000000.toInt(), semantics=RiveSemanticsMode.Automatic,
            focus=RiveFocusMode.Automatic, pointerInputMode=RivePointerInputMode.Observe,
            modifier=Modifier)
        Rive(scene, worker, frameRate=RiveFrameRate.Capped(30f))
    }
}
KTS
mkdir -p src/test/kotlin
cat > src/test/kotlin/BindingSyncTest.kt <<'KTS'
package sample
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.MutableState
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.launch
import kotlinx.coroutines.yield
import kotlinx.coroutines.CompletableDeferred
import org.junit.Test
import org.junit.Assert.assertEquals
import rive.generated.RiveBindingInitialSource
import rive.generated.RiveValueSynchronizer

class BindingSyncTest {
    @Test fun initialBindingWinsAndNativeInvalidationReadsCurrentRatherThanReplayingEcho() = runBlocking {
        val state = mutableFloatStateOf(0.5f)
        var native = 0f
        val sync = RiveValueSynchronizer({ state }, { native = it }, { native })
        sync.reconcile(RiveBindingInitialSource.Binding)
        assertEquals(0.5f, native, 0f)
        state.floatValue = 0.2f
        sync.reconcile()
        state.floatValue = 0.8f
        sync.reconcile()
        sync.reconcile() // delayed notification for 0.2 reads the current value, not the old payload
        assertEquals(0.8f, state.floatValue, 0f)
        native = 0.9f
        sync.reconcile()
        assertEquals(0.9f, state.floatValue, 0f)
    }
    @Test fun targetReplacementWhileReadingNeverWritesOldDestination() = runBlocking {
        val old = mutableFloatStateOf(0f)
        val new = mutableFloatStateOf(0f)
        var target: MutableState<Float> = old
        var native = 0.25f
        var first = true
        val sync = RiveValueSynchronizer({ target }, { native = it }, {
            if (first) { first = false; target = new }
            native
        })
        sync.reconcile(RiveBindingInitialSource.Rive)
        assertEquals(0f, old.floatValue, 0f)
        assertEquals(0.25f, new.floatValue, 0f)
    }
    @Test fun sliderEditDuringReadAndCancellationAreRespected() = runBlocking {
        val state = mutableFloatStateOf(0.5f)
        var native = 0f
        var first = true
        val sync = RiveValueSynchronizer({ state }, { native = it }, {
            if (first) { first = false; state.floatValue = 0.75f }
            native
        })
        sync.reconcile(RiveBindingInitialSource.Binding)
        assertEquals(0.75f, native, 0f)
        val blocked = CompletableDeferred<Unit>()
        val cancelled = RiveValueSynchronizer({ state }, { native = it }, { blocked.await(); 1f })
        val job = launch { cancelled.reconcile(RiveBindingInitialSource.Rive) }
        yield()
        job.cancel()
        blocked.complete(Unit)
        job.join()
        assertEquals(0.75f, state.floatValue, 0f)
    }
}
KTS
cat > src/test/kotlin/CatalogIdentityTest.kt <<'KTS'
package sample
import org.junit.Test
import org.junit.Assert.*
import rive.generated.RiveAssets

class CatalogIdentityTest {
    @Test fun typedObjectsAndDescriptorsShareTheirMetadataInventory() {
        val file = RiveAssets.Chest
        val board = RiveAssets.Chest.Panel
        val machine = RiveAssets.Chest.Panel.Main
        assertTrue(RiveAssets.entries.any { it === file })
        assertSame(file, board.asset)
        assertSame(board, machine.artboard)
        assertSame(file, machine.asset)
        assertSame(file.metadata.artboards[0], board.metadata)
        assertSame(board.metadata.stateMachines[0], machine.metadata)
        assertSame(file.viewModels, board.viewModels)
        assertSame(board.viewModels, machine.viewModels)
        val model = machine.viewModels.chest
        assertSame(file.metadata.viewModels[0], model.metadata)
        assertSame(model.metadata.instances[0], model.instances.closed.metadata)
        assertNotSame(file.viewModels, RiveAssets.ChestOther.viewModels)
    }
}
KTS
cat > src/test/kotlin/SharedWorkerPoolTest.kt <<'KTS'
package sample

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import org.junit.Assert.*
import org.junit.Test
import rive.generated.RiveWorkerPool
import rive.generated.watchRiveWorkerLifecycle

class SharedWorkerPoolTest {
    private class Owner : LifecycleOwner {
        override val lifecycle = LifecycleRegistry.createUnsafe(this)
        fun resume() {
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_START)
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
    }
    private class Worker

    @Test fun sharedViewsReleaseOnlyTheirOwnLeaseAndAudioScope() {
        var audioReferences = 1 // Another SDK-owned worker has its own active audio reference.
        val released = mutableListOf<Worker>()
        val pool = RiveWorkerPool<Lifecycle, Worker>({ Worker() }, { released.add(it) }) { lifecycle, retire ->
            watchRiveWorkerLifecycle(lifecycle, { audioReferences++ }, { audioReferences-- }, retire)
        }
        val owner = Owner().also { it.resume() }
        val first = pool.acquire(owner.lifecycle)
        val second = pool.acquire(owner.lifecycle)
        assertSame(first.worker, second.worker)
        assertEquals(2, audioReferences) // Registering in RESUMED must not double-acquire.
        first.close()
        first.close()
        assertTrue(released.isEmpty())
        assertEquals(2, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
        assertEquals(1, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        assertEquals(2, audioReferences)
        second.close()
        assertEquals(listOf(first.worker), released)
        assertEquals(1, audioReferences)
        // Reentry creates a fresh native worker; the stale lease cannot affect it.
        val reentered = pool.acquire(owner.lifecycle)
        assertNotSame(first.worker, reentered.worker)
        first.close()
        assertEquals(1, released.size)
        val otherOwner = Owner().also { it.resume() }
        val independent = pool.acquire(otherOwner.lifecycle)
        assertNotSame(reentered.worker, independent.worker)
        assertEquals(3, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_DESTROY)
        assertEquals(2, audioReferences)
        assertEquals(1, released.size) // The surviving mounted lease still owns the worker.
        reentered.close()
        independent.close()
        assertEquals(3, released.size)
        assertEquals(1, audioReferences) // The external SDK worker is untouched.
    }

    @Test fun creationAndObserverFailureDoNotLeaveStaleEntries() {
        var failCreate = true
        var failObserve = true
        val released = mutableListOf<Worker>()
        val pool = RiveWorkerPool<Any, Worker>(
            { if (failCreate) { failCreate = false; error("create failed") }; Worker() },
            { released.add(it) }
        ) { _, _ ->
            if (failObserve) { failObserve = false; error("observe failed") }
            ({})
        }
        val scope = Any()
        assertThrows(IllegalStateException::class.java) { pool.acquire(scope) }
        assertTrue(released.isEmpty())
        assertThrows(IllegalStateException::class.java) { pool.acquire(scope) }
        assertEquals(1, released.size)
        val lease = pool.acquire(scope)
        assertNotSame(released.single(), lease.worker)
        lease.close()
        assertEquals(2, released.size)
    }
}
KTS
cat > src/test/kotlin/PresentationTest.kt <<'KTS'
package sample
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.constrainHeight
import org.junit.Assert.*
import org.junit.Test
import rive.generated.RiveSize
import rive.generated.naturalRiveConstraints
import rive.generated.resolveRivePlaying

class PresentationTest {
    @Test fun localPlaybackOverridesInheritedPauseButNotOptedInReducedMotion() {
        assertTrue(resolveRivePlaying(null, false, false, true))
        assertFalse(resolveRivePlaying(null, true, false, false))
        assertTrue(resolveRivePlaying(true, true, false, true))
        assertFalse(resolveRivePlaying(false, false, false, false))
        assertFalse(resolveRivePlaying(true, true, true, true))
        assertFalse(resolveRivePlaying(null, false, true, true))
        assertTrue(resolveRivePlaying(true, true, true, false))
    }

    @Test fun naturalDimensionsRespectDensityExplicitSizeAndScrollingConstraints() {
        val natural = RiveSize(400.0, 200.0)
        assertEquals(Constraints.fixed(400, 200), naturalRiveConstraints(natural, Density(1f), Constraints()))
        assertEquals(Constraints.fixed(800, 400), naturalRiveConstraints(natural, Density(2f), Constraints()))
        assertEquals(Constraints.fixed(175, 95), naturalRiveConstraints(natural, Density(1f), Constraints.fixed(175, 95)))
        // Vertical scroll leaves height unbounded; horizontal scroll leaves width unbounded.
        assertEquals(Constraints.fixed(300, 200), naturalRiveConstraints(natural, Density(1f), Constraints(maxWidth=300)))
        assertEquals(Constraints.fixed(400, 120), naturalRiveConstraints(natural, Density(1f), Constraints(maxHeight=120)))
        val parent = Constraints(minWidth=100, maxWidth=300, minHeight=40)
        assertEquals(parent, naturalRiveConstraints(RiveSize(0.0, 200.0), Density(1f), parent))
        assertEquals(parent, naturalRiveConstraints(RiveSize(Double.NaN, 200.0), Density(1f), parent))
        val huge = naturalRiveConstraints(RiveSize(1e9, 1e9), Density(1f), parent)
        assertEquals(huge.minWidth, parent.constrainWidth(huge.minWidth))
        assertEquals(huge.minHeight, parent.constrainHeight(huge.minHeight))
        assertEquals(huge.minWidth, huge.maxWidth)
        assertEquals(huge.minHeight, huge.maxHeight)
    }
}
KTS
cat > src/test/kotlin/TriggerListenerTest.kt <<'KTS'
package sample

import androidx.compose.runtime.mutableFloatStateOf
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test
import rive.generated.RiveAssets
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestViewModels
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestInstances
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestProperties
import rive.generated.collectRiveTriggerEvents
import rive.generated.viewModel

class TriggerListenerTest {
    @Test fun triggerConfigurationsPreserveBindingsAndReplaceOnlyMatchingCallbacks() {
        var count = 0
        val original = RiveAssets.Chest.Panel.Main
            .viewModel(ChestViewModels::chest, instance = ChestInstances::closed)
            .onTrigger(ChestProperties::completed) { count++ }
        assertTrue(original.bindings.isEmpty())
        val unloaded = RiveAssets.Chest.Panel.Main.viewModel(ChestViewModels::chest)
        assertTrue(unloaded.triggers.isEmpty())
        assertEquals(setOf("Completed", "Child/Dismissed"), unloaded.triggerKeys.map { it.path }.toSet())
        assertEquals(unloaded.triggerKeys, original.triggerKeys)
        val combined = original
            .bind(ChestProperties::progress, to=mutableFloatStateOf(0.5f))
            .onTrigger(ChestProperties::childDismissed) { count += 2 }
            .onTrigger(ChestProperties::completed) { count += 10 }
        assertEquals(1, combined.bindings.size)
        assertEquals(listOf("Completed", "Child/Dismissed"), combined.triggers.map { it.property.path })
        combined.triggers.forEach { it.action() }
        assertEquals(12, count)
        assertEquals(1, original.triggers.size) // configuration is immutable
        original.triggers.single().action()
        assertEquals(13, count)
    }

    @Test fun repeatedUnitEventsHaveNoInitialEmissionAndUseLatestCallbackUntilCancelled() = runBlocking {
        val events = MutableSharedFlow<Unit>()
        var count = 0
        var callback: (() -> Unit)? = null
        val job = launch(start = CoroutineStart.UNDISPATCHED) { collectRiveTriggerEvents(events) { callback } }
        assertEquals(0, count)
        // A previously unassigned handler's events are consumed without replay.
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(0, count)
        callback = { count++ }
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(2, count)
        callback = { count += 10 }
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        callback = null
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        callback = { count += 10 }
        yield()
        assertEquals(22, count)
        job.cancelAndJoin()
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        // A new subscription has no replayed events from the disposed one.
        val reentry = launch(start = CoroutineStart.UNDISPATCHED) { collectRiveTriggerEvents(events) { callback } }
        assertEquals(22, count)
        events.emit(Unit)
        yield()
        assertEquals(32, count)
        reentry.cancelAndJoin()
    }
}
KTS
run() { "${GRADLE:-gradle}" --configuration-cache --console=plain "$@"; }
fail() {
    logfile="$1"; reason="$2"; shift 2
    if run "$@" > "$logfile" 2>&1; then
        cat "$logfile"; echo "Expected build failure: $reason" >&2; exit 1
    fi
    grep -F "$reason" "$logfile"
}
generated=build/generated/riveCatalog/kotlin/RiveAssets.kt
adapter=build/generated/riveCatalog/kotlin/RiveCompose.kt
run "$@" compileDebugKotlin mergeDebugAssets testDebugUnitTest | tee first.log
python3 - <<'PYTEST'
from pathlib import Path
from xml.etree import ElementTree
result = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.BindingSyncTest.xml")).getroot()
assert result.get("tests") == "3" and result.get("failures") == "0" and result.get("errors") == "0" and result.get("skipped") == "0"
print("Binding synchronization: 3/3 passed")
identity = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.CatalogIdentityTest.xml")).getroot()
assert identity.get("tests") == "1" and identity.get("failures") == "0" and identity.get("errors") == "0" and identity.get("skipped") == "0"
print("Unified catalog identity: PASS")
workers = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.SharedWorkerPoolTest.xml")).getroot()
assert workers.get("tests") == "2" and workers.get("failures") == "0" and workers.get("errors") == "0" and workers.get("skipped") == "0"
print("Shared worker lifecycle: 2/2 passed")
presentation = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.PresentationTest.xml")).getroot()
assert presentation.get("tests") == "2" and presentation.get("failures") == "0" and presentation.get("errors") == "0" and presentation.get("skipped") == "0"
print("Presentation and authored constraints: 2/2 passed")
triggers = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.TriggerListenerTest.xml")).getroot()
assert triggers.get("tests") == "2" and triggers.get("failures") == "0" and triggers.get("errors") == "0" and triggers.get("skipped") == "0"
print("Typed trigger listeners: 2/2 passed")
PYTEST
grep -F 'AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)' "$generated"
grep -F 'AndroidRiveSource.Asset("characters/asset_panel.riv")' "$generated"
grep -F 'object AssetAlias : RiveAsset, AndroidRivePath' "$generated"
if grep -F 'val asset_' "$generated"; then exit 1; fi
if grep -E 'object (NotDeclared|OldDefault|OldAssets|IgnoredAsset|IgnoredAsset2|QualifierOnly|DebugOnly)' "$generated"; then exit 1; fi
grep -F 'rememberRiveFile(source, worker)' "$adapter"
# This compiles the real SDK, while packaging confirms the nested asset survived.
test "$(find build/intermediates -path '*/characters/asset_panel.riv' -type f | wc -l | tr -d ' ')" -gt 0
run "$@" compileDebugKotlin mergeDebugAssets testDebugUnitTest | tee repeat.log
grep -F 'Reusing configuration cache.' repeat.log
grep -F ':generateRiveCatalog UP-TO-DATE' repeat.log
python3 "$here/fixture.py" custom-res/raw/extra.riv
run "$@" compileDebugKotlin | tee added.log
grep -F 'AndroidRiveSource.Raw(AndroidResourceIds.raw.`extra`)' "$generated"
rm custom-res/raw/extra.riv
run "$@" compileDebugKotlin | tee removed.log
if grep -F 'object Extra' "$generated"; then exit 1; fi
# Compile-time prevention of independently paired resource and metadata paths.
cat > src/main/kotlin/Invalid.kt <<'KTS'
import app.rive.core.CommandQueue
import androidx.compose.runtime.Composable
import rive.generated.Rive
import rive.generated.RiveAssets
import rive.generated.viewModel
import sample.feature.R
@Composable fun invalid(worker: CommandQueue) {
    Rive(RiveAssets.NotDeclared, worker)
    Rive(R.raw.opening_panel, RiveAssets.OpeningPanel.Panel, worker)
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.ChestOther.BindingSchemas.ChestViewModels::chest) // wrong-model
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.ChestOther.BindingSchemas.ChestProperties::progress, androidx.compose.runtime.mutableFloatStateOf(0f)) // wrong-property
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest, instance = RiveAssets.ChestOther.BindingSchemas.ChestInstances::closed) // wrong-preset
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.Chest.BindingSchemas.ChestProperties::progress, androidx.compose.runtime.mutableStateOf(false)) // wrong-value-type
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).onTrigger(RiveAssets.Chest.BindingSchemas.ChestProperties::progress) {} // wrong-trigger-kind
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).onTrigger(RiveAssets.ChestOther.BindingSchemas.ChestProperties::completed) {} // wrong-trigger-owner
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.Chest.BindingSchemas.ChestProperties::completed, androidx.compose.runtime.mutableStateOf(false)) // trigger-not-scalar
}
KTS
fail invalid.log 'Invalid.kt:' "$@" compileDebugKotlin
for marker in wrong-model wrong-property wrong-preset wrong-value-type wrong-trigger-kind wrong-trigger-owner trigger-not-scalar; do
    line="$(grep -n "// $marker" src/main/kotlin/Invalid.kt | cut -d: -f1)"
    grep -F "Invalid.kt:$line:" invalid.log
done
rm src/main/kotlin/Invalid.kt
# Reject different possible bytes under the exact same Android resource ID or
# AssetManager path, before any typed path can silently select an overlay.
for conflict in custom-res/raw-night/opening_panel.riv src/debug/res/raw/opening_panel.riv; do
    python3 "$here/fixture.py" "$conflict"
    fail conflict.log 'Conflicting Android raw resource across source sets or qualifiers: opening_panel' "$@" generateRiveCatalog
    rm "$conflict"
done
python3 "$here/fixture.py" src/debug/assets/characters/asset_panel.riv
fail asset-conflict.log 'Conflicting Android asset across source sets: characters/asset_panel.riv' "$@" generateRiveCatalog
rm src/debug/assets/characters/asset_panel.riv
# Never hide a possible override merely because it is a symlink.
ln -s "$work/custom-res/raw/opening_panel.riv" src/debug/res/raw/opening_panel.riv
fail symlink.log 'Android Rive catalog cannot prove packaged resource ownership through a symbolic link' "$@" generateRiveCatalog
rm src/debug/res/raw/opening_panel.riv
# Removing bindable resources leaves ordinary playback paths unchanged.
rm src/main/kotlin/BoundConsumer.kt src/main/kotlin/PresentationConsumer.kt src/test/kotlin/BindingSyncTest.kt src/test/kotlin/CatalogIdentityTest.kt src/test/kotlin/SharedWorkerPoolTest.kt src/test/kotlin/PresentationTest.kt src/test/kotlin/TriggerListenerTest.kt custom-res/raw/chest.riv custom-assets/characters/chest_other.riv
echo '{"aliases":{"asset_panel":"assetAlias"}}' > RiveCatalog.json
run "$@" compileDebugKotlin | tee render-only.log
grep -F 'AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)' "$generated"
! grep -F 'includesMetadata' "$generated"
# An empty opted-in module still has the raw-ID overload and no invented paths.
mkdir -p saved
mv custom-res/raw/opening_panel.riv custom-assets/characters/asset_panel.riv saved/
mv RiveCatalog.json saved/
mv src/main/kotlin/Consumer.kt saved/
cat > src/main/kotlin/Consumer.kt <<'KTS'
import rive.generated.RiveAssets
fun empty() = RiveAssets.entries
KTS
run "$@" compileDebugKotlin | tee empty.log
grep -F 'val entries: List<RiveAsset> by lazy { emptyList() }' "$generated"
grep -F '@RawRes resourceId: Int' "$adapter"
mv saved/opening_panel.riv custom-res/raw/
mv saved/asset_panel.riv custom-assets/characters/
mv saved/RiveCatalog.json .
mv saved/Consumer.kt src/main/kotlin/
# Switching off adapter removes generated Android imports/source. Metadata-only
# compilation no longer needs either the Compose compiler or Rive dependency.
python3 - <<'PY'
from pathlib import Path
p = Path("build.gradle.kts")
s = p.read_text().replace('    id("org.jetbrains.kotlin.plugin.compose") version "2.1.20"\n','').replace('    buildFeatures { compose = true }\n','').replace('riveAssets { androidCompose.set(true) }','riveAssets { androidCompose.set(false) }')
s = s.split('dependencies {')[0]
p.write_text(s)
PY
cat > src/main/kotlin/Consumer.kt <<'KTS'
import rive.generated.RiveAssets
import rive.generated.RivePath
fun paths(): List<RivePath> = listOf(RiveAssets.OpeningPanel.Panel.Main, RiveAssets.AssetAlias.Panel.Main)
KTS
run "$@" compileDebugKotlin | tee metadata.log
test ! -e "$adapter"
if grep -F 'AndroidResourceIds' "$generated"; then exit 1; fi
# Matching custom Android ignore patterns remove symbols, rather than making
# nonexistent assets metadata-only. Unmatched resources remain available.
python3 "$here/fixture.py" custom-assets/skip_this.riv
python3 "$here/fixture.py" custom-assets/keep_this.riv
python3 - <<'PY2'
from pathlib import Path
p = Path("build.gradle.kts")
p.write_text(p.read_text().replace('    namespace = "sample.feature"', '    namespace = "sample.feature"\n    androidResources { ignoreAssetsPatterns.add("skip*") }'))
PY2
run "$@" compileDebugKotlin mergeDebugAssets | tee custom-ignore.log
grep -F 'object KeepThis : RiveAsset' "$generated"
if grep -F 'object SkipThis' "$generated"; then exit 1; fi
test "$(find build/intermediates -name 'skip_this.riv' -type f | wc -l | tr -d ' ')" -eq 0
test "$(find build/intermediates -name 'keep_this.riv' -type f | wc -l | tr -d ' ')" -gt 0
# ANDROID_AAPT_IGNORE also applies to Android raw resources (verified against
# the real AGP resource packaging task), not just native assets.
ANDROID_AAPT_IGNORE=opening_panel.riv run "$@" --rerun-tasks generateRiveCatalog packageDebugResources | tee environment-ignore.log
if grep -F 'object OpeningPanel' "$generated"; then exit 1; fi
if find build/intermediates/packaged_res -name opening_panel.riv | grep .; then exit 1; fi
echo "Android Compose compiler/package smoke passed (no device rendering)."
