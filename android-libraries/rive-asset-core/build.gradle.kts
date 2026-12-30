plugins { kotlin("multiplatform") }

kotlin {
    // Portable common source; publish the verified JVM target alongside KMP metadata.
    sourceSets { jvmTest.dependencies { implementation("junit:junit:4.13.2") } }
    jvm {
        compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_1_8) }
    }
}

// With a single JVM target the default root metadata source archive is empty;
// publish the actual shared Kotlin source, not an empty classifier artifact.
tasks.named<org.gradle.api.tasks.bundling.AbstractArchiveTask>("sourcesJar") {
    from("src/commonMain/kotlin") { into("commonMain") }
}
