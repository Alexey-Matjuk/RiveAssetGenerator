#!/usr/bin/env bash
# Verify commonMain resource ownership through real KMP JVM compilation and jar.
# Usage: GRADLE=gradle ./smoke/kmp.sh REPOSITORY_URL VERSION [--offline]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
export RIVE_SMOKE_REPOSITORY="${1:?Maven repository URL required}" RIVE_SMOKE_VERSION="${2:?Publication version required}"
shift 2
unset RIVE_CATALOG_EXECUTABLE
work="$(mktemp -d)"
trap 'rc=$?; if [ "$rc" -eq 0 ]; then rm -rf "$work"; else echo "KMP smoke logs: $work" >&2; fi' EXIT
cd "$work"
cat > settings.gradle.kts <<'KTS'
pluginManagement {
    resolutionStrategy.eachPlugin {
        if (requested.id.id == "org.jetbrains.kotlin.multiplatform")
            useModule("org.jetbrains.kotlin:kotlin-gradle-plugin:${requested.version}")
        if (requested.id.id == "io.github.alexey-matjuk.rive-assets")
            useVersion(System.getenv("RIVE_SMOKE_VERSION"))
    }
    repositories {
        maven {
            url = uri(System.getenv("RIVE_SMOKE_REPOSITORY"))
            content { includeGroup("io.github.alexey-matjuk"); includeGroup("io.github.alexey-matjuk.rive-assets") }
        }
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
        mavenCentral()
    }
}
rootProject.name = "rive-kmp-smoke"
KTS
cat > build.gradle.kts <<'KTS'
plugins {
    kotlin("multiplatform") version "2.2.21"
    id("io.github.alexey-matjuk.rive-assets") version "0.0.0"
}
kotlin {
    jvm()
    sourceSets {
        commonMain { resources.setSrcDirs(listOf("common-res")); resources.exclude("excluded/**") }
        jvmMain { resources.setSrcDirs(listOf("platform-res")) }
    }
}
KTS
python3 "$here/fixture.py" common-res/panel.riv
python3 "$here/fixture.py" common-res/excluded/not_packaged.riv
python3 "$here/fixture.py" platform-res/platform_only.riv
python3 "$here/fixture.py" src/commonMain/resources/old_default.riv
python3 "$here/fixture.py" src/commonTest/resources/test_only.riv
mkdir -p src/commonMain/kotlin
cat > src/commonMain/kotlin/Consumer.kt <<'KTS'
import rive.generated.RiveAssets
import io.github.alexeymatjuk.riveassets.core.RivePath
fun panel(): RivePath = RiveAssets.Panel.Panel.Main
KTS
run() { "${GRADLE:-gradle}" --configuration-cache --console=plain "$@" jvmJar; }
generated=build/generated/riveCatalog/kotlin/RiveAssets.kt
run "$@" | tee first.log
grep -F 'object Panel : RiveAsset' "$generated"
"${GRADLE:-gradle}" --console=plain "$@" dependencies --configuration jvmCompileClasspath > core-dependencies.log
grep -F 'rive-asset-core' core-dependencies.log
if grep -E 'rive-asset-runtime|app\.rive:rive-android|androidx\.compose' core-dependencies.log; then exit 1; fi
if grep -E 'object (NotPackaged|PlatformOnly|OldDefault|TestOnly)' "$generated"; then exit 1; fi
jar tf "$(find build/libs -name '*.jar' | head -1)" > contents.log
grep -x 'panel.riv' contents.log
grep -x 'platform_only.riv' contents.log
if grep -E '(not_packaged|old_default|test_only)\.riv' contents.log; then exit 1; fi
run "$@" | tee repeat.log
grep -F 'Reusing configuration cache.' repeat.log
grep -F ':generateRiveCatalog UP-TO-DATE' repeat.log
python3 "$here/fixture.py" common-res/new.riv
run "$@" | tee added.log
grep -F 'object New : RiveAsset' "$generated"
rm common-res/new.riv
run "$@" | tee removed.log
if grep -F 'object New' "$generated"; then exit 1; fi
echo 'KMP commonMain resource discovery, JVM compilation/package and incremental checks passed.'
