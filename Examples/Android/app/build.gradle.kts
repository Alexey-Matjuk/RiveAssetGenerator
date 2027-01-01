plugins {
    id("com.android.application") version "8.13.2"
    id("org.jetbrains.kotlin.android") version "2.1.20"
    id("org.jetbrains.kotlin.plugin.compose") version "2.1.20"
    id("io.github.alexey-matjuk.rive-assets")
}

val includeUiFixtures = providers.gradleProperty("riveExampleUiTests").map(String::toBoolean).orElse(false)

android {
    namespace = "example.riveassets.demo"
    compileSdk = 36

    defaultConfig {
        applicationId = "example.riveassets.demo"
        minSdk = 23
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // The additional authored station fixture and debug Activity exist only in
    // the UI-test build. They are not packaged in a normal example APK.
    if (includeUiFixtures.get()) {
        sourceSets.getByName("main").res.srcDir("src/uiTest/res")
        sourceSets.getByName("debug").java.srcDir("src/uiTest/kotlin")
        sourceSets.getByName("debug").manifest.srcFile("src/uiTest/AndroidManifest.xml")
        sourceSets.getByName("androidTest").java.srcDir("src/uiTest/androidTest")
    }

    buildFeatures { compose = true }
    packaging.resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }
}

riveAssets {
    androidCompose.set(true)
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.11.01"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.startup:startup-runtime:1.2.0")

    androidTestImplementation("androidx.test:core:1.7.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
