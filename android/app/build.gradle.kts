plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.um_ar_mobile_app"
    // compileSdk 36 and NDK r27c (27.2.12479018) match the Unity export in
    // android/unityLibrary/build.gradle. The NDK is the one bundled with the
    // Unity editor (unity.androidNdkPath in gradle.properties).
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "27.2.12479018"
    providers.gradleProperty("unity.androidNdkPath").orNull?.let { ndkPath = it }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.um_ar_mobile_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // The Unity export requires minSdk 34 (Android 14) and ships
        // native code for arm64-v8a only.
        minSdk = 34
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += "arm64-v8a"
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Only present once android/unityLibrary is a real Gradle module (see
// settings.gradle.kts) — otherwise this project reference wouldn't resolve.
if (rootProject.findProject(":unityLibrary") != null) {
    dependencies {
        implementation(project(":unityLibrary"))
    }
}
