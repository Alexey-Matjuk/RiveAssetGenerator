plugins {
    `java-gradle-plugin`
    `maven-publish`
}

group = "io.github.alexey-matjuk"
version = providers.gradleProperty("releaseVersion").orElse("0.2.0-SNAPSHOT").get()

repositories {
    google()
    mavenCentral()
    gradlePluginPortal()
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
    withSourcesJar()
    withJavadocJar()
}

dependencies {
    // KGP owns the Kotlin source sets. Do not bundle or choose a Kotlin version for consumers.
    compileOnly("org.jetbrains.kotlin:kotlin-gradle-plugin:2.2.21")
    // Optional adapter uses the public Android source-set and namespace DSL.
    compileOnly("com.android.tools.build:gradle-api:8.13.2")
    implementation(localGroovy())
    testImplementation("junit:junit:4.13.2")
}

gradlePlugin {
    plugins {
        create("riveAssets") {
            id = "io.github.alexey-matjuk.rive-assets"
            implementationClass = "io.github.alexeymatjuk.riveassets.RiveAssetsPlugin"
            displayName = "Rive asset catalog generator"
            description = "Generate typed Kotlin metadata from Rive assets with rive-catalog."
        }
    }
}

publishing {
    repositories {
        maven {
            name = "localTest"
            url = layout.buildDirectory.dir("test-repository").get().asFile.toURI()
        }
    }
}

// Include the project license and preserved upstream notice in every JAR publication.
tasks.withType<Jar>().configureEach {
    from(rootProject.projectDir.parentFile) {
        include("LICENSE", "LICENSE.Rive")
        into("META-INF")
    }
}

val releaseSourceCommit = providers.gradleProperty("releaseSourceCommit").orNull
val releaseSourceTree = providers.gradleProperty("releaseSourceTree").orNull
require((releaseSourceCommit == null) == (releaseSourceTree == null)) {
    "Release source commit and tree must be supplied together"
}
if (releaseSourceCommit != null) {
    require(releaseSourceCommit.matches(Regex("[0-9a-f]{40}")) &&
        releaseSourceTree!!.matches(Regex("[0-9a-f]{40}"))) { "Invalid release source identity" }
}

publishing.publications.withType<MavenPublication>().configureEach {
    pom {
        name.set("RiveAssetGenerator")
        description.set("Build-time typed Rive asset catalog generation.")
        url.set("https://github.com/Alexey-Matjuk/RiveAssetGenerator")
        developers {
            developer {
                id.set("Alexey-Matjuk")
                name.set("Alexey Matjuk")
                url.set("https://github.com/Alexey-Matjuk")
            }
        }
        scm {
            connection.set("scm:git:https://github.com/Alexey-Matjuk/RiveAssetGenerator.git")
            developerConnection.set("scm:git:ssh://git@github.com/Alexey-Matjuk/RiveAssetGenerator.git")
            url.set("https://github.com/Alexey-Matjuk/RiveAssetGenerator")
            tag.set("source/${project.version}")
        }
        if (releaseSourceCommit != null) {
            properties.put("rive.sourceCommit", releaseSourceCommit)
            properties.put("rive.sourceTree", releaseSourceTree!!)
        }
        licenses {
            license {
                name.set("MIT")
                url.set("https://opensource.org/license/mit")
                distribution.set("repo")
            }
        }
    }
}

tasks.processResources {
    inputs.property("version", project.version)
    filesMatching("rive-assets-plugin-version.properties") {
        expand("version" to project.version)
    }
}

// Optional release publication: CI builds each host binary first and provides
// ZIPs with root rive-catalog and project/upstream license notices, plus static SDK
// notices on Linux. Plugin and CLI share a version.
providers.gradleProperty("cliArtifactsDir").orNull?.let { artifactsDir ->
    publishing.publications.create<MavenPublication>("cli") {
        artifactId = "rive-catalog-cli"
        // This module consists of classified host ZIPs, not a Java library.
        pom { packaging = "pom" }
        val supportedHosts = setOf("macos-aarch64", "linux-x86_64")
        val hosts = providers.gradleProperty("cliHosts").orElse(supportedHosts.joinToString(",")).get().split(",")
        require(hosts.isNotEmpty() && hosts.toSet().size == hosts.size && hosts.all { it in supportedHosts }) {
            "Unsupported or duplicate CLI host: ${hosts.joinToString()}"
        }
        for (host in hosts) {
            artifact(file("$artifactsDir/rive-catalog-$host.zip")) {
                classifier = host
                extension = "zip"
            }
        }
    }
}
