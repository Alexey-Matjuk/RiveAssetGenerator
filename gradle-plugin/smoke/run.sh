#!/usr/bin/env bash
# Consumer resolves a real published plugin marker and matching host ZIP.
# Usage: GRADLE=gradle ./smoke/run.sh REPOSITORY_URL VERSION [--host-archive MACOS_ARM_ZIP] [--offline]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="${1:?Maven repository URL required}"
version="${2:?Publication version required}"
shift 2
host_archive=""
if [[ "${1:-}" == --host-archive ]]; then
    host_archive="${2:?Staged macOS ARM archive required}"
    test "$(uname -s):$(uname -m)" = Darwin:arm64
    export RIVE_SMOKE_HOST_DIGEST="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$host_archive")"
    shift 2
fi
export RIVE_SMOKE_REPOSITORY="$repo" RIVE_SMOKE_VERSION="$version"
unset RIVE_CATALOG_EXECUTABLE
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > settings.gradle.kts <<'KTS'
pluginManagement {
    repositories {
        maven {
            url = uri(System.getenv("RIVE_SMOKE_REPOSITORY"))
            content { includeGroup("io.github.alexey-matjuk"); includeGroup("io.github.alexey-matjuk.rive-assets") }
        }
        gradlePluginPortal()
        mavenCentral()
    }
    // Also works offline when KGP module is cached but its plugin marker is not.
    resolutionStrategy.eachPlugin {
        if (requested.id.id == "org.jetbrains.kotlin.jvm") {
            useModule("org.jetbrains.kotlin:kotlin-gradle-plugin:${requested.version}")
        }
        if (requested.id.id == "io.github.alexey-matjuk.rive-assets") {
            useVersion(System.getenv("RIVE_SMOKE_VERSION"))
        }
    }
}
dependencyResolutionManagement {
    repositories {
        maven {
            url = uri(System.getenv("RIVE_SMOKE_REPOSITORY"))
            content { includeGroup("io.github.alexey-matjuk") }
        }
        mavenCentral()
    }
}
rootProject.name = "rive-assets-smoke"
KTS
cat > build.gradle.kts <<'KTS'
import java.security.MessageDigest

plugins {
    kotlin("jvm") version "2.2.21"
    id("io.github.alexey-matjuk.rive-assets") version "0.0.0"
}
riveAssets {
    packageName.set("example.generated")
}
tasks.register<JavaExec>("verifyRiveSizes") {
    classpath = sourceSets["main"].runtimeClasspath
    mainClass.set("UsePathKt")
}
tasks.register<JavaExec>("verifyBindingMetadata") {
    classpath = sourceSets["main"].runtimeClasspath
    mainClass.set("ConfiguredPathKt")
}
KTS
mkdir -p src/main/kotlin
cat > src/main/kotlin/UseCatalog.kt <<'KTS'
import example.generated.RiveAssets
fun assetWidth() = RiveAssets.entries.firstOrNull()?.metadata?.artboards?.firstOrNull()?.width
KTS
cat > src/main/kotlin/UsePath.kt <<'KTS'
import example.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.core.RivePath
import io.github.alexeymatjuk.riveassets.core.RiveSize

fun filePath(): RivePath = RiveAssets.Sample
fun boardPath(): RivePath = RiveAssets.Sample.Panel
fun machinePath(): RivePath = RiveAssets.Sample.Panel.Main
fun main() {
    val defaultSize: RiveSize = filePath().size
    val otherSize: RiveSize = RiveAssets.Sample.Other.size
    val otherMachineSize: RiveSize = RiveAssets.Sample.Other.OtherMachine.size
    check(defaultSize == RiveSize(320.0, 540.0))
    check(boardPath().size == defaultSize && machinePath().size == defaultSize)
    check(otherSize == RiveSize(640.0, 360.0) && otherMachineSize == otherSize)
    check(RiveAssets.entries.single() === RiveAssets.Sample)
    check(RiveAssets.Sample.Panel.asset === RiveAssets.Sample)
    check(RiveAssets.Sample.Panel.Main.artboard === RiveAssets.Sample.Panel)
    check(RiveAssets.Sample.Panel.Main.asset === RiveAssets.Sample)
    check(RiveAssets.Sample.Panel.metadata === RiveAssets.Sample.metadata.artboards[0])
    check(RiveAssets.Sample.Panel.Main.metadata === RiveAssets.Sample.Panel.metadata.stateMachines[0])
    println("Kotlin scoped size PASS")
    println("Unified catalog identity: PASS")
}
KTS
python3 "$here/fixture.py" src/main/resources/sample.riv
if [[ -n "$host_archive" ]]; then
    cat >> build.gradle.kts <<'KTS'
tasks.register("verifyMacHostArchive") {
    val generate = tasks.named<io.github.alexeymatjuk.riveassets.GenerateRiveCatalog>("generateRiveCatalog")
    dependsOn(generate)
    doLast {
        val task = generate.get()
        check(!task.executable.isPresent) { "Executable override bypassed Maven host resolution" }
        val archive = task.hostArchive.singleFile
        val expectedName = "rive-catalog-cli-${System.getenv("RIVE_SMOKE_VERSION")}-macos-aarch64.zip"
        check(archive.name == expectedName) { "Unexpected host archive: ${archive.name}" }
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(archive.readBytes()).joinToString("") { "%02x".format(it) }
        check(digest == System.getenv("RIVE_SMOKE_HOST_DIGEST")) { "Resolved archive differs from staged release CLI" }
        println("macOS ARM Maven CLI archive: PASS")
    }
}
KTS
    "${GRADLE:-gradle}" --no-daemon --no-configuration-cache --console=plain --stacktrace "$@" \
        verifyMacHostArchive verifyRiveSizes | tee host.log
    grep -F 'macOS ARM Maven CLI archive: PASS' host.log
    grep -F 'Kotlin scoped size PASS' host.log
    grep -F 'Unified catalog identity: PASS' host.log
    exit 0
fi
python3 "$here/fixture.py" src/main/assets/not_declared.riv
python3 "$here/fixture.py" src/main/res/raw/not_declared_raw.riv
python3 "$here/fixture.py" src/test/resources/test_only.riv
run() { "${GRADLE:-gradle}" --no-daemon --configuration-cache --console=plain "$@" compileKotlin; }
generated=build/generated/riveCatalog/kotlin/RiveAssets.kt
run "$@" | tee first.log
"${GRADLE:-gradle}" --no-daemon --configuration-cache --console=plain "$@" verifyRiveSizes | tee sizes.log
grep -F "Kotlin scoped size PASS" sizes.log
grep -F "Unified catalog identity: PASS" sizes.log
"${GRADLE:-gradle}" --no-daemon --console=plain "$@" dependencies --configuration compileClasspath > core-dependencies.log
grep -F 'rive-asset-core' core-dependencies.log
if grep -E 'rive-asset-runtime|app\.rive:rive-android|androidx\.compose' core-dependencies.log; then exit 1; fi
if grep -F 'val asset_' "$generated"; then exit 1; fi
grep -F 'object Sample : RiveAsset' "$generated"
grep -F 'import io.github.alexeymatjuk.riveassets.core.*' "$generated"
if grep -E 'object (NotDeclared|NotDeclaredRaw|TestOnly) : RiveAsset' "$generated"; then exit 1; fi
grep -F '320.0' "$generated"
grep -F 'object Sample : RiveAsset' "$generated"
grep -F 'import io.github.alexeymatjuk.riveassets.core.*' "$generated"
grep -F 'object Panel : RiveArtboardPath' "$generated"
grep -F 'object Main : RiveStateMachinePath' "$generated"
grep -F 'RiveTimeline("Idle"' "$generated"
if grep -E 'data class Rive(Selection|Phase)|val selection:' "$generated"; then
    echo "Unexpected generated playback configuration types" >&2; exit 1
fi
run "$@" | tee repeat.log
grep -F ':generateRiveCatalog UP-TO-DATE' repeat.log
grep -F 'Reusing configuration cache.' repeat.log
# A nested authored name must never shadow Kotlin's types, annotations or
# the catalog's metadata constructors. Exercise all scopes through real compilation.
for asset in string rive-asset list size rive-size; do
    python3 "$here/fixture.py" "src/main/resources/$asset.riv" --shadowing
done
cat > src/main/kotlin/ShadowPaths.kt <<'KTS'
import io.github.alexeymatjuk.riveassets.core.RiveAsset
import example.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.core.RivePath

fun shadowFiles(): List<RivePath> = listOf(RiveAssets.String_2, RiveAssets.RiveAsset_2, RiveAssets.List_2)
fun shadowBoards(): List<RivePath> = listOf(RiveAssets.String_2.String_2, RiveAssets.RiveAsset_2.Deprecated_2,
    RiveAssets.List_2.DeprecationLevel_2, RiveAssets.List_2.RiveAsset_2, RiveAssets.List_2.List_2)
fun shadowMachines(): List<RivePath> = listOf(RiveAssets.String_2.String_2.String_2,
    RiveAssets.String_2.String_2.Deprecated_2, RiveAssets.String_2.String_2.DeprecationLevel_2,
    RiveAssets.RiveAsset_2.String_2.RiveAsset_2, RiveAssets.List_2.String_2.List_2)
fun shadowSizes(): List<RivePath> = listOf(RiveAssets.SizeAsset.Size_2.Size_2,
    RiveAssets.RiveSize_2.RiveSize_2.RiveSize_2, RiveAssets.String_2.String_2.Size_2,
    RiveAssets.String_2.String_2.RiveSize_2)
fun shadowOwnership(): List<RivePath> = listOf(RiveAssets.String_2.Metadata_2,
    RiveAssets.String_2.Metadata_2.Metadata_2, RiveAssets.String_2.Metadata_2.Asset_2,
    RiveAssets.String_2.Metadata_2.Artboard_2, RiveAssets.String_2.Metadata_2.Identifier_2)
fun metadataStillCompiles(): List<RiveAsset> = RiveAssets.entries
KTS
run "$@" | tee shadowing.log
cat > src/main/kotlin/AmbiguousPaths.kt <<'KTS'
import example.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.core.RivePath

fun rejectAmbiguousArtboardNameWithinOwner(): RivePath = RiveAssets.String_2.Duplicate
fun rejectAmbiguousStateMachineNameWithinOwner(): RivePath = RiveAssets.String_2.String_2.Duplicate
KTS
if run "$@" > ambiguous.log 2>&1; then
    cat ambiguous.log
    echo "Expected ambiguous named paths to fail compilation" >&2
    exit 1
fi
if ! grep -F 'Artboard name "Duplicate" is ambiguous in its owner' ambiguous.log; then
    cat ambiguous.log
    echo "Expected compiler rejection missing: ambiguous artboard name within its owning file" >&2
    exit 1
fi
echo "Expected compiler rejection: ambiguous artboard name within its owning file PASS"
if ! grep -F 'State machine name "Duplicate" is ambiguous in its owner' ambiguous.log; then
    cat ambiguous.log
    echo "Expected compiler rejection missing: ambiguous state machine name within its owning artboard" >&2
    exit 1
fi
echo "Expected compiler rejection: ambiguous state machine name within its owning artboard PASS"
rm src/main/kotlin/ShadowPaths.kt src/main/kotlin/AmbiguousPaths.kt
rm src/main/resources/string.riv src/main/resources/rive-asset.riv src/main/resources/list.riv src/main/resources/size.riv src/main/resources/rive-size.riv
python3 "$here/fixture.py" src/main/resources/sample.riv 480
run "$@" | tee changed.log
grep -F '480.0' "$generated"
if grep -F ':generateRiveCatalog UP-TO-DATE' changed.log; then exit 1; fi
python3 "$here/fixture.py" src/main/resources/nested/extra.riv
run "$@" | tee added.log
grep -F 'object Extra : RiveAsset' "$generated"
rm src/main/resources/nested/extra.riv
run "$@" | tee removed.log
if grep -F 'object Extra : RiveAsset' "$generated"; then exit 1; fi
rm src/main/kotlin/UsePath.kt
rm src/main/resources/sample.riv
run "$@" | tee empty.log
grep -F 'val entries: List<RiveAsset> by lazy { emptyList() }' "$generated"
if grep -F 'object Sample : RiveAsset' "$generated"; then exit 1; fi
grep -F 'import io.github.alexeymatjuk.riveassets.core.*' "$generated"
python3 "$here/fixture.py" src/main/resources/restored.riv
run "$@" | tee restored.log
grep -F 'object Restored : RiveAsset' "$generated"
# The target declares another resource directory via its ordinary Gradle DSL,
# including a source-set exclusion. Config only supplies an alias/metadata.
cat >> build.gradle.kts <<'KTS'
sourceSets.main {
    resources.srcDir("DeclaredAnimations")
    resources.exclude("excluded/**")
}
KTS
python3 "$here/fixture.py" DeclaredAnimations/outside.riv --bindings
python3 "$here/fixture.py" DeclaredAnimations/excluded/ignored.riv
cat > RiveCatalog.json <<'JSON'
{"aliases":{"outside":"specialPanel"}}
JSON
cat > src/main/kotlin/ConfiguredPath.kt <<'KTS'
import example.generated.RiveAssets
fun configuredPath() = RiveAssets.SpecialPanel.Panel.Main
fun configuredTimeline() = RiveAssets.SpecialPanel.metadata.artboards.first().timelines.first().duration
fun main() {
    val metadata = RiveAssets.SpecialPanel.metadata
    check(metadata.artboards[0].viewModelIndex == 0)
    check(metadata.viewModels.map { it.name } == listOf("Chest", "Details", "Theme"))
    val model = metadata.viewModels[0]
    check(model.instances.map { it.name } == listOf("Closed", "Open"))
    check(model.instances.map { it.index } == listOf(0, 1))
    check(model.instances.map { it.isDefault } == listOf(true, false))
    check(model.properties.map { it.name } == listOf("Progress", "Child", "Mode"))
    check(model.properties[1].viewModelIndex == 1 && model.properties[2].enumIndex == 1)
    check(metadata.viewModels[1].instances.isEmpty() && metadata.viewModels[2].isGlobal)
    check(metadata.enums[1].cases == listOf("Light", "Dark"))
    println("Kotlin binding metadata: PASS")
}
KTS
run "$@" | tee paths.log
"${GRADLE:-gradle}" --no-daemon --configuration-cache --console=plain "$@" verifyBindingMetadata | tee binding-metadata.log
grep -F 'Kotlin binding metadata: PASS' binding-metadata.log
grep -F 'object SpecialPanel : RiveAsset' "$generated"
grep -F 'RiveTimeline("Idle"' "$generated"
if grep -F 'object Ignored : RiveAsset' "$generated"; then exit 1; fi
run "$@" | tee paths-repeat.log
grep -F ':generateRiveCatalog UP-TO-DATE' paths-repeat.log
grep -F 'Reusing configuration cache.' paths-repeat.log
python3 "$here/fixture.py" DeclaredAnimations/new.riv
run "$@" | tee declared-added.log
grep -F 'object New : RiveAsset' "$generated"
# Files the target does not own must not be read by the catalog CLI.
printf 'NOT A RIVE FILE' > src/main/assets/not_declared.riv
printf 'NOT A RIVE FILE' > DeclaredAnimations/excluded/ignored.riv
run "$@" | tee excluded-changed.log
grep -F ':generateRiveCatalog UP-TO-DATE' excluded-changed.log
rm DeclaredAnimations/new.riv DeclaredAnimations/outside.riv
run "$@" > alias-removed.log 2>&1 && { cat alias-removed.log; exit 1; }
grep -F 'Configured resources missing: outside' alias-removed.log
rm src/main/kotlin/ConfiguredPath.kt RiveCatalog.json
cat > rive-catalog.json <<'JSON'
{"aliases":{"restored":"restoredAlias"}}
JSON
cat >> build.gradle.kts <<'KTS'
riveAssets {
    configFile.set(layout.projectDirectory.file("rive-catalog.json"))
}
KTS
cat > src/main/kotlin/AliasPath.kt <<'KTS'
import example.generated.RiveAssets
fun aliasPath() = RiveAssets.RestoredAlias.Panel.Main
KTS
run "$@" | tee configured.log
grep -F 'object RestoredAlias : RiveAsset' "$generated"
grep -F 'override val resource: String = "restored"' "$generated"
rm src/main/resources/restored.riv
fail_config() {
    local log="$1" pattern="$2"
    shift 2
    if run "$@" > "$log" 2>&1; then
        cat "$log"
        echo "Expected invalid config to fail: $log" >&2
        exit 1
    fi
    grep -F "$pattern" "$log"
}
# The CLI still validates explicit configs in an otherwise empty module.
fail_config missing-alias.log 'Configured resources missing: restored' "$@"
rm src/main/kotlin/AliasPath.kt
# A genuinely configured empty module still reports unknown keys. Warnings
# are visible on a successful Gradle invocation and do not alter the catalog.
cat > rive-catalog.json <<'JSON'
{"aliases":{}}
JSON
run "$@" | tee configured-empty.log
grep -F 'val entries: List<RiveAsset> by lazy { emptyList() }' "$generated"
cp "$generated" before-configuration.kt
cat > rive-catalog.json <<'JSON'
{"unexpected":true,"includeMetadata":false}
JSON
run "$@" >default-warning.log 2>&1 || { cat default-warning.log; exit 1; }
grep -F 'warning: Unknown catalog configuration keys: "includeMetadata", "unexpected"' default-warning.log
cmp before-configuration.kt "$generated"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":false,"paths":null}
JSON
run "$@" >explicit-warning.log 2>&1 || { cat explicit-warning.log; exit 1; }
grep -F 'warning: Unknown catalog configuration keys: "paths"' explicit-warning.log
cmp before-configuration.kt "$generated"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":true}
JSON
run "$@" | tee strict-valid.log
cmp before-configuration.kt "$generated"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":true,"resourceDirectories":["/not-a-resource-directory"]}
JSON
fail_config unknown-directory-key.log 'error: Unknown catalog configuration keys: "resourceDirectories"' "$@"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":true,"assets":{"restored":{}}}
JSON
fail_config unknown-asset-key.log 'error: Unknown catalog configuration keys: "assets"' "$@"
cat > rive-catalog.json <<'JSON'
{"unexpected":true,"configurationWarningsAsErrors":true}
JSON
fail_config unknown-key.log 'error: Unknown catalog configuration keys: "unexpected"' "$@"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":true,"paths":null}
JSON
fail_config null-paths.log 'error: Unknown catalog configuration keys: "paths"' "$@"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":true,"paths":["DeclaredAnimations"]}
JSON
fail_config unknown-paths.log 'error: Unknown catalog configuration keys: "paths"' "$@"
cat > rive-catalog.json <<'JSON'
{"aliases":null}
JSON
fail_config invalid-aliases.log 'at "aliases":' "$@"
cat > rive-catalog.json <<'JSON'
{"configurationWarningsAsErrors":"true"}
JSON
fail_config invalid-policy.log 'at "configurationWarningsAsErrors":' "$@"
printf '{' >rive-catalog.json
fail_config invalid-json.log 'error: Invalid catalog configuration' "$@"
cmp before-configuration.kt "$generated"
# Even a declared resource directory built by another task needs the host CLI.
rm rive-catalog.json
python3 - <<'PYBUILD'
from pathlib import Path
p = Path("build.gradle.kts")
p.write_text(p.read_text().replace('    configFile.set(layout.projectDirectory.file("rive-catalog.json"))\n', ''))
PYBUILD
python3 "$here/fixture.py" source-animation/generated.riv
cat >> build.gradle.kts <<'KTS'
val prepareDeclaredRive by tasks.registering(Copy::class) {
    from("source-animation")
    into(layout.buildDirectory.dir("declared-generated"))
}
sourceSets.main { resources.srcDir(prepareDeclaredRive) }
KTS
run "$@" | tee generated-resource.log
grep -F 'object Generated : RiveAsset' "$generated"
grep -F ':prepareDeclaredRive' generated-resource.log
printf 'Local/remote Maven resolution, typed paths and Kotlin compilation, name shadowing and ambiguity diagnostics, mandatory metadata, declared resources and configuration-cache paths, add/change/delete/empty, missing alias, configuration warnings and rejected invalid configuration passed.\n'
