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
            "com.android.application", "com.android.library" -> useModule("com.android.tools.build:gradle:${requested.version}")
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
include(":second-catalog")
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
    implementation(project(":second-catalog"))
    testImplementation("junit:junit:4.13.2")
}
KTS
printf 'sdk.dir=%s\n' "$sdk" > local.properties
# AGP packages the native SDK and two generated catalogs in this consumer;
# use the same bounded build heap as the Android library and example.
cat > gradle.properties <<'PROPERTIES'
android.useAndroidX=true
org.gradle.jvmargs=-Xmx2g -Dfile.encoding=UTF-8
PROPERTIES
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
mkdir -p second-catalog/src/main/res/raw
python3 "$here/fixture.py" second-catalog/src/main/res/raw/independent_panel.riv
printf '%s\n' '<manifest xmlns:android="http://schemas.android.com/apk/res/android" />' > second-catalog/src/main/AndroidManifest.xml
cat > second-catalog/build.gradle.kts <<'KTS'
plugins {
    id("com.android.library")
    kotlin("android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("io.github.alexey-matjuk.rive-assets")
}
android {
    namespace = "sample.independent"
    compileSdk = 36
    defaultConfig { minSdk = 21 }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    buildFeatures { compose = true }
}
riveAssets { packageName.set("other.generated"); androidCompose.set(true) }
kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
KTS
cat > src/main/kotlin/CrossCatalog.kt <<'KTS'
package sample
import androidx.compose.runtime.Composable
import io.github.alexeymatjuk.riveassets.core.RivePath
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import other.generated.RiveAssets as OtherAssets
fun catalogPaths(): List<RivePath> = listOf(RiveAssets.OpeningPanel, OtherAssets.IndependentPanel)
@Composable fun CrossCatalogViews() {
    RiveAssetView(RiveAssets.OpeningPanel.Panel.Main)
    RiveAssetView(OtherAssets.IndependentPanel.Panel.Main)
}
KTS
cat > src/main/kotlin/Consumer.kt <<'KTS'
package sample
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import app.rive.Fit
import app.rive.Alignment
import app.rive.rememberRiveWorker
import io.github.alexeymatjuk.riveassets.runtime.Rive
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
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestViewModels
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestInstances
import rive.generated.RiveAssets.Chest.BindingSchemas.ChestProperties
import io.github.alexeymatjuk.riveassets.runtime.RiveBindingInitialSource
import io.github.alexeymatjuk.riveassets.runtime.viewModel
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
import rive.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.runtime.*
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
# Retain the nested AGP worker exception for packaging/compilation failures,
# while preserving the configuration-cache checks and original exit status.
run() { "${GRADLE:-gradle}" --configuration-cache --console=plain --stacktrace "$@"; }
run_consumer_build() {
    local logfile="$1"; shift
    if run "$@" compileDebugKotlin mergeDebugAssets testDebugUnitTest assembleDebug 2>&1 | tee "$logfile"; then
        return 0
    else
        local status=$?
        if [[ -n "${GITHUB_OUTPUT:-}" ]] &&
            grep -Fq 'Caused by: java.lang.OutOfMemoryError: Java heap space' "$logfile"; then
            printf '%s\n' 'failure_kind=gradle_java_heap_exhausted' >> "$GITHUB_OUTPUT"
        fi
        return "$status"
    fi
}
fail() {
    logfile="$1"; reason="$2"; shift 2
    if run "$@" > "$logfile" 2>&1; then
        cat "$logfile"; echo "Expected build failure: $reason" >&2; exit 1
    fi
    if ! grep -F "$reason" "$logfile"; then
        cat "$logfile"; echo "Expected diagnostic missing: $reason" >&2; exit 1
    fi
}
generated=build/generated/riveCatalog/kotlin/RiveAssets.kt
adapter=build/generated/riveCatalog/kotlin/RiveCompose.kt
run_consumer_build first.log "$@"
python3 - <<'PYTEST'
from pathlib import Path
from xml.etree import ElementTree
identity = ElementTree.parse(Path("build/test-results/testDebugUnitTest/TEST-sample.CatalogIdentityTest.xml")).getroot()
assert identity.get("tests") == "1" and identity.get("failures") == "0" and identity.get("errors") == "0" and identity.get("skipped") == "0"
print("Unified catalog identity: PASS")
PYTEST
grep -F 'AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)' "$generated"
grep -F 'AndroidRiveSource.Asset("characters/asset_panel.riv")' "$generated"
grep -F 'object AssetAlias : AndroidRiveAsset' "$generated"
if grep -F 'val asset_' "$generated"; then exit 1; fi
if grep -E 'object (NotDeclared|OldDefault|OldAssets|IgnoredAsset|IgnoredAsset2|QualifierOnly|DebugOnly)' "$generated"; then exit 1; fi
test ! -e "$adapter"
test ! -e second-catalog/build/generated/riveCatalog/kotlin/RiveCompose.kt
grep -F 'import io.github.alexeymatjuk.riveassets.runtime.*' second-catalog/build/generated/riveCatalog/kotlin/RiveAssets.kt
# This compiles the real SDK, while packaging confirms the nested asset survived.
test "$(find build/intermediates -path '*/characters/asset_panel.riv' -type f | wc -l | tr -d ' ')" -gt 0
python3 - <<'PYAPK'
from pathlib import Path
from zipfile import ZipFile
apk = next(Path("build/outputs/apk/debug").glob("*.apk"))
with ZipFile(apk) as archive:
    names = archive.namelist()
    assert any(name.endswith("/independent_panel.riv") for name in names), "Second catalog raw resource was not packaged"
    assert any(name.endswith("/opening_panel.riv") for name in names), "App catalog raw resource was not packaged"
    assert any(name.endswith("/librive-android.so") for name in names), "Native Rive SDK missing"
print("Two independent catalogs packaged against the same published runtime")
PYAPK
run_consumer_build repeat.log "$@"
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
import io.github.alexeymatjuk.riveassets.runtime.Rive
import rive.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.runtime.viewModel
import sample.feature.R
@Composable fun rejectInvalidAssetAndBindingCombinations(worker: CommandQueue) {
    Rive(RiveAssets.NotDeclared, worker) // An undeclared asset must not have a generated symbol.
    Rive(R.raw.opening_panel, RiveAssets.OpeningPanel.Panel, worker) // A raw resource ID cannot be paired with a separate typed path.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.ChestOther.BindingSchemas.ChestViewModels::chest) // wrong-model: Reject a ViewModel owned by another asset.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.ChestOther.BindingSchemas.ChestProperties::progress, androidx.compose.runtime.mutableFloatStateOf(0f)) // wrong-property: Reject a property key owned by another asset.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest, instance = RiveAssets.ChestOther.BindingSchemas.ChestInstances::closed) // wrong-preset: Reject a preset owned by another asset.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.Chest.BindingSchemas.ChestProperties::progress, androidx.compose.runtime.mutableStateOf(false)) // wrong-value-type: Reject a Boolean state for a numeric Rive property.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).onTrigger(RiveAssets.Chest.BindingSchemas.ChestProperties::progress) {} // wrong-trigger-kind: Reject a numeric property as a Trigger callback.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).onTrigger(RiveAssets.ChestOther.BindingSchemas.ChestProperties::completed) {} // wrong-trigger-owner: Reject a Trigger key owned by another asset.
    RiveAssets.Chest.Panel.Main.viewModel(RiveAssets.Chest.BindingSchemas.ChestViewModels::chest).bind(RiveAssets.Chest.BindingSchemas.ChestProperties::completed, androidx.compose.runtime.mutableStateOf(false)) // trigger-not-scalar: Reject a Trigger key as a persistent Boolean binding.
}
KTS
fail invalid.log 'Invalid.kt:' "$@" compileDebugKotlin
for marker in wrong-model wrong-property wrong-preset wrong-value-type wrong-trigger-kind wrong-trigger-owner trigger-not-scalar; do
    contract="$(grep -nF "// $marker: " src/main/kotlin/Invalid.kt)"
    line="${contract%%:*}"
    description="${contract#*// $marker: }"
    if ! grep -F "Invalid.kt:$line:" invalid.log; then
        cat invalid.log
        echo "Expected compiler rejection missing: $description ($marker)" >&2
        exit 1
    fi
    echo "Expected compiler rejection: $description PASS"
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
rm src/main/kotlin/CrossCatalog.kt src/main/kotlin/BoundConsumer.kt src/main/kotlin/PresentationConsumer.kt src/test/kotlin/CatalogIdentityTest.kt custom-res/raw/chest.riv custom-assets/characters/chest_other.riv
echo '{"aliases":{"asset_panel":"assetAlias"}}' > RiveCatalog.json
run "$@" compileDebugKotlin | tee render-only.log
grep -F 'AndroidRiveSource.Raw(AndroidResourceIds.raw.`opening_panel`)' "$generated"
# An empty opted-in module still has the raw-ID overload and no invented paths.
mkdir -p saved
mv custom-res/raw/opening_panel.riv custom-assets/characters/asset_panel.riv saved/
mv RiveCatalog.json saved/
mv src/main/kotlin/Consumer.kt saved/
cat > src/main/kotlin/Consumer.kt <<'KTS'
import androidx.compose.runtime.Composable
import app.rive.core.CommandQueue
import io.github.alexeymatjuk.riveassets.runtime.Rive
import rive.generated.RiveAssets
fun empty() = RiveAssets.entries
@Composable fun available(worker: CommandQueue) = Rive(0, worker)
KTS
run "$@" compileDebugKotlin | tee empty.log
grep -F 'val entries: List<RiveAsset> by lazy { emptyList() }' "$generated"
test ! -e "$adapter"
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
settings = Path("settings.gradle.kts")
settings.write_text(settings.read_text().replace('include(":second-catalog")\n', ''))
PY
cat > src/main/kotlin/Consumer.kt <<'KTS'
import rive.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.core.RivePath
fun paths(): List<RivePath> = listOf(RiveAssets.OpeningPanel.Panel.Main, RiveAssets.AssetAlias.Panel.Main)
KTS
run "$@" compileDebugKotlin | tee metadata.log
test ! -e "$adapter"
"${GRADLE:-gradle}" --console=plain "$@" :dependencies --configuration debugCompileClasspath > metadata-dependencies.log
if grep -E 'rive-asset-runtime|app\.rive:rive-android|androidx\.compose' metadata-dependencies.log; then exit 1; fi
if grep -F 'AndroidResourceIds'  "$generated"; then exit 1; fi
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
