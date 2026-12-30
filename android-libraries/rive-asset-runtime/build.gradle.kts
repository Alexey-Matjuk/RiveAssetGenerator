plugins {
    id("com.android.library")
    kotlin("android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "io.github.alexeymatjuk.riveassets.runtime"
    compileSdk = 36
    defaultConfig { minSdk = 21 }
    buildFeatures { compose = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    publishing { singleVariant("release") { withSourcesJar() } }
}
kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    api(project(":rive-asset-core"))
    api("app.rive:rive-android:11.17.2")
    api("androidx.compose.runtime:runtime:1.9.5")
    api("androidx.compose.ui:ui:1.9.5")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    testImplementation("junit:junit:4.13.2")
}

afterEvaluate {
    publishing.publications.create<MavenPublication>("release") { from(components["release"]) }
}
