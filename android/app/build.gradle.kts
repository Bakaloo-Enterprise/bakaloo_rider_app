import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

val releaseProperties = rootProject.file("key.properties")
val releaseKeys = Properties().apply {
    if (releaseProperties.isFile) {
        releaseProperties.inputStream().use { load(it) }
    }
}
val qaReleaseApk = providers.environmentVariable("BAKALOO_RIDER_QA_APK").orNull == "1"

android {
    namespace = "com.grolin.rider"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Required by flutter_local_notifications (uses java.time APIs
        // that need core-library desugaring on minSdk < 26).
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.grolin.rider"
        // Geolocator + flutter_secure_storage require API 23+.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseProperties.isFile) {
            create("riderUpload") {
                storeFile = rootProject.file(releaseKeys.getProperty("storeFile"))
                storePassword = releaseKeys.getProperty("storePassword")
                keyAlias = releaseKeys.getProperty("keyAlias")
                keyPassword = releaseKeys.getProperty("keyPassword")
            }
        }
    }

    // Three flavors. All point at the same live backend (https://api.bakaloo.in).
    // They differ only in app id suffix, app name, and a BuildConfig flag the
    // Dart side can read via --dart-define=FLAVOR=...
    flavorDimensions += "env"
    productFlavors {
        create("dev") {
            dimension = "env"
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            resValue("string", "app_name", "Bakaloo Rider Dev")
            signingConfig = signingConfigs.getByName("debug")
        }
        create("staging") {
            dimension = "env"
            applicationIdSuffix = ".staging"
            versionNameSuffix = "-staging"
            resValue("string", "app_name", "Bakaloo Rider Staging")
            signingConfig = signingConfigs.getByName("debug")
        }
        create("prod") {
            dimension = "env"
            resValue("string", "app_name", "Bakaloo Rider")
            signingConfig = signingConfigs.findByName("riderUpload")
                ?: if (qaReleaseApk) signingConfigs.getByName("debug") else null
        }
    }

}

flutter {
    source = "../.."
}

dependencies {
    // Core library desugaring runtime, required by
    // flutter_local_notifications. Version pinned per the package's
    // android docs (>= 2.1.4 for AGP 8 + JDK 17).
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
