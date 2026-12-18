plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "io.github.shanbei2033.prismwave.nativeapp"
    compileSdk = 36
    System.getenv("PRISMFLOW_QA_KEYSTORE")?.takeIf { it.isNotBlank() }?.let { path ->
        signingConfigs.getByName("debug").apply {
            storeFile = file(path)
        }
    }
    buildToolsVersion = "36.0.0"
    defaultConfig {
        applicationId = "io.github.shanbei2033.prismwave.nativeapp.prismflowqa"
        minSdk = 29
        targetSdk = 36
        versionCode = 13
        versionName = "0.1.0-prismflow-internal.13"
        buildConfigField("boolean", "PERSONAL_ARTWORK", "false")
        buildConfigField("boolean", "OWNER_WORD_LYRICS_DEFAULTS", "false")
        buildConfigField("boolean", "PERSONAL_UNISON_LYRICS", "false")
        buildConfigField("boolean", "PERSONAL_NETEASE_LYRICS", "false")
        buildConfigField("boolean", "ONLINE_MATERIALS_DEFAULT", "false")
    }
    // Explicit private, personal, non-commercial QA only. Normal/release builds never opt in here.
    buildTypes.getByName("debug") {
        buildConfigField("boolean", "OWNER_WORD_LYRICS_DEFAULTS",
            (providers.gradleProperty("prismflowOwnerWordLyricsDefaults").orNull == "true").toString())
        buildConfigField("boolean", "PERSONAL_ARTWORK",
            (providers.gradleProperty("prismflowPersonalArtwork").orNull == "true").toString())
        buildConfigField("boolean", "PERSONAL_NETEASE_LYRICS",
            (providers.gradleProperty("prismflowPersonalNetEaseLyrics").orNull == "true").toString())
        buildConfigField("boolean", "PERSONAL_UNISON_LYRICS",
            (providers.gradleProperty("prismflowPersonalLyrics").orNull == "true").toString())
        buildConfigField("boolean", "ONLINE_MATERIALS_DEFAULT",
            (providers.gradleProperty("prismflowOwnerWordLyricsDefaults").orNull == "true" &&
                providers.gradleProperty("prismflowPersonalArtwork").orNull == "true" &&
                providers.gradleProperty("prismflowPersonalNetEaseLyrics").orNull == "true" &&
                providers.gradleProperty("prismflowPersonalLyrics").orNull == "true").toString())
    }
    buildTypes.create("localtest") {
        initWith(buildTypes.getByName("debug"))
        applicationIdSuffix = ".localtest"
        matchingFallbacks += listOf("debug")
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
dependencies {
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.ui:ui:1.10.3")
    implementation("androidx.compose.ui:ui-graphics:1.10.3")
    implementation("androidx.compose.foundation:foundation:1.10.3")
    implementation("androidx.compose.animation:animation:1.10.3")
    implementation("androidx.compose.material3:material3:1.4.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.9.4")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("androidx.media3:media3-common:1.8.1")
    implementation("androidx.media3:media3-exoplayer:1.8.1")
    implementation("androidx.media3:media3-session:1.8.1")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("io.github.kyant0:backdrop:1.0.6")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
