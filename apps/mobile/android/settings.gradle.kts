pluginManagement {
    val flutterSdkPath = run {
        // pluginManagement is compiled in an isolated settings-script stage.
        val properties = java.util.Properties()
        val localProperties = file("local.properties")
        if (localProperties.exists()) localProperties.inputStream().use { properties.load(it) }
        properties.getProperty("flutter.sdk") ?: System.getenv("FLUTTER_ROOT")
            ?: error("Set flutter.sdk in android/local.properties or FLUTTER_ROOT to a Flutter stable SDK")
    }
    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}
include(":app")
