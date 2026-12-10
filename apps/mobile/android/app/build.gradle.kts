import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}
val stableDebugKeystorePath = System.getenv("CCG_DEBUG_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }

// Release signing: android/key.properties (git-ignored; storeFile, storePassword, keyAlias,
// keyPassword) or the CCG_RELEASE_STORE_FILE / CCG_RELEASE_STORE_PASSWORD /
// CCG_RELEASE_KEY_ALIAS / CCG_RELEASE_KEY_PASSWORD environment variables. Never commit secrets.
val releaseKeyProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}
fun releaseSigningValue(property: String, env: String): String? =
    (releaseKeyProperties.getProperty(property) ?: System.getenv(env))?.takeIf { it.isNotBlank() }
val releaseStoreFile = releaseSigningValue("storeFile", "CCG_RELEASE_STORE_FILE")
val releaseStorePassword = releaseSigningValue("storePassword", "CCG_RELEASE_STORE_PASSWORD")
val releaseKeyAlias = releaseSigningValue("keyAlias", "CCG_RELEASE_KEY_ALIAS")
val releaseKeyPassword = releaseSigningValue("keyPassword", "CCG_RELEASE_KEY_PASSWORD")
val releaseSigningConfigured = listOf(releaseStoreFile, releaseStorePassword, releaseKeyAlias, releaseKeyPassword).all { it != null }
if (!releaseSigningConfigured) {
    logger.warn("claude-code-go: release signing is not configured (android/key.properties or CCG_RELEASE_* env vars); release builds keep the default signing behavior and must not be distributed.")
}
android {
    namespace = "dev.claudecodego"
    compileSdk = maxOf(36, flutter.compileSdkVersion)
    ndkVersion = flutter.ndkVersion
    defaultConfig {
        applicationId = "dev.claudecodego"
        minSdk = 26
        targetSdk = 35
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { aidl = true }
    signingConfigs {
        if (stableDebugKeystorePath != null) {
            create("ccgStableDebug") {
                storeFile = file(stableDebugKeystorePath)
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
            }
        }
        if (releaseSigningConfigured) {
            create("ccgRelease") {
                // Relative paths resolve against android/, where key.properties lives.
                storeFile = rootProject.file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    buildTypes {
        getByName("debug") {
            if (stableDebugKeystorePath != null) {
                signingConfig = signingConfigs.getByName("ccgStableDebug")
            }
        }
        getByName("release") {
            if (releaseSigningConfigured) signingConfig = signingConfigs.getByName("ccgRelease")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
    testOptions { unitTests.isReturnDefaultValues = true }
    packaging { jniLibs { useLegacyPackaging = true } }
}
kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}
flutter { source = "../.." }
dependencies {
    implementation("androidx.annotation:annotation:1.9.1")
    implementation("org.apache.commons:commons-compress:1.27.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:rules:1.6.1")
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    implementation("com.github.topjohnwu.libsu:core:6.0.0")
    implementation("com.github.topjohnwu.libsu:service:6.0.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
