import org.gradle.api.publish.maven.MavenPublication

plugins {
    kotlin("multiplatform") version "2.1.20" apply false
    kotlin("android") version "2.1.20" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.1.20" apply false
    id("com.android.library") version "8.13.2" apply false
}

val release = providers.gradleProperty("releaseVersion").orElse("0.2.0-SNAPSHOT")
val releaseCommit = providers.gradleProperty("releaseSourceCommit").orNull
val releaseTree = providers.gradleProperty("releaseSourceTree").orNull
require((releaseCommit == null) == (releaseTree == null)) { "Release source identity must be supplied together" }
if (releaseCommit != null) require(releaseCommit.matches(Regex("[0-9a-f]{40}")) && releaseTree!!.matches(Regex("[0-9a-f]{40}")))
val publicationRoot = providers.gradleProperty("publicationRepository").orElse(rootProject.projectDir.resolve("../gradle-plugin/build/test-repository").canonicalPath)

subprojects {
    group = "io.github.alexey-matjuk"
    version = release.get()
    apply(plugin = "maven-publish")
    // Kotlin API documentation is provided in the source KDoc and developer-facing guides.
    val apiDocs = tasks.register<Jar>("apiDocsJar") {
        archiveClassifier.set("javadoc")
        from(rootProject.projectDir.parentFile) {
            include("docs/android.md", "docs/advanced.md")
        }
    }
    tasks.withType<org.gradle.api.tasks.bundling.AbstractArchiveTask>().configureEach {
        from(rootProject.projectDir.parentFile) { include("LICENSE", "LICENSE.Rive"); into("META-INF") }
    }
    extensions.configure<PublishingExtension> {
        repositories.maven { name = "localTest"; url = uri(publicationRoot.get()) }
        publications.withType<MavenPublication>().configureEach {
            artifact(apiDocs)
            pom {
                name.set("RiveAssetGenerator")
                description.set(if (project.name == "rive-asset-core") "Portable Kotlin typed Rive metadata and property descriptors." else "Android Compose Rive asset rendering and bindings.")
                url.set("https://github.com/Alexey-Matjuk/RiveAssetGenerator")
                developers { developer { id.set("Alexey-Matjuk"); name.set("Alexey Matjuk"); url.set("https://github.com/Alexey-Matjuk") } }
                scm {
                    connection.set("scm:git:https://github.com/Alexey-Matjuk/RiveAssetGenerator.git")
                    developerConnection.set("scm:git:ssh://git@github.com/Alexey-Matjuk/RiveAssetGenerator.git")
                    url.set("https://github.com/Alexey-Matjuk/RiveAssetGenerator")
                    tag.set("source/${project.version}")
                }
                if (releaseCommit != null) { properties.put("rive.sourceCommit", releaseCommit); properties.put("rive.sourceTree", releaseTree!!) }
                licenses { license { name.set("MIT"); url.set("https://opensource.org/license/mit"); distribution.set("repo") } }
            }
        }
    }
}
