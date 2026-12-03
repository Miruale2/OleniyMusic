plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.oleniy.oleniy_music"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Preserve the existing Android application ID.
        applicationId = "dev.oleniy.music"
        manifestPlaceholders["appLabel"] = "Олений Music"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("distribution") {
            System.getenv("OLENIY_KEYSTORE")?.let { storeFile = file(it) }
            storePassword = System.getenv("OLENIY_STORE_PASSWORD")
            keyAlias = System.getenv("OLENIY_KEY_ALIAS")
            keyPassword = System.getenv("OLENIY_KEY_PASSWORD")
        }
    }
    buildTypes {
        debug {
            // CI/developer debug keys vary by machine. Keep test builds beside
            // the installed release instead of conflicting with its signer.
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
            manifestPlaceholders["appLabel"] = "Олений Music · Debug"
        }
        release {
            signingConfig = if (System.getenv("OLENIY_KEYSTORE").isNullOrBlank())
                signingConfigs.getByName("debug") else signingConfigs.getByName("distribution")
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

dependencies {
    // Public MediaBrowser/Controller APIs used by SystemMediaBridge.
    implementation("androidx.media:media:1.7.0")
}
