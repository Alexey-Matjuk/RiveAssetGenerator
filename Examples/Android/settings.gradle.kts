pluginManagement {
    val useSource = providers.gradleProperty("riveExampleUseSource").orNull == "true"
    if (useSource) {
        includeBuild("../../gradle-plugin")
    } else {
        plugins {
            id("io.github.alexey-matjuk.rive-assets") version
                providers.gradleProperty("riveExamplePluginVersion").getOrElse("0.2.0")
        }
    }
    repositories {
        providers.gradleProperty("riveExampleRepository").orNull?.let { repository ->
            maven {
                url = uri(repository)
                content {
                    includeGroup("io.github.alexey-matjuk")
                    includeGroup("io.github.alexey-matjuk.rive-assets")
                }
            }
        }
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        providers.gradleProperty("riveExampleRepository").orNull?.let { repository ->
            maven {
                url = uri(repository)
                content { includeGroup("io.github.alexey-matjuk") }
            }
        }
        google()
        mavenCentral()
    }
}

if (providers.gradleProperty("riveExampleUseSource").orNull == "true") {
    includeBuild("../../android-libraries")
}
rootProject.name = "RiveAssetGeneratorExample"
include(":app")
