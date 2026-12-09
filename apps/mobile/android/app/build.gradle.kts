plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}
val stableDebugKeystorePath = System.getenv("CCG_DEBUG_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }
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
    if (stableDebugKeystorePath != null) {
        signingConfigs {
            create("ccgStableDebug") {
                storeFile = file(stableDebugKeystorePath)
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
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
            // Supply a release keystore before distribution; do not ship debug signing.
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
