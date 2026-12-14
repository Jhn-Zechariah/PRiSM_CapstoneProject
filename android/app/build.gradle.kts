import java.io.FileInputStream
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Release signing credentials live in android/key.properties (gitignored).
// See android/key.properties.example for the expected keys.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        FileInputStream(keystorePropertiesFile).use { load(it) }
    }
}
val hasReleaseKeystore = keystorePropertiesFile.exists()

// Fail fast instead of silently producing an unsigned or debug-signed release.
if (!hasReleaseKeystore &&
    gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
) {
    throw GradleException(
        "Release signing is not configured: android/key.properties is missing. " +
            "Copy android/key.properties.example to android/key.properties and fill it in."
    )
}

// Flutter forwards --dart-define values to Gradle as comma-separated Base64 entries.
val dartDefines = providers.gradleProperty("dart-defines").orNull.orEmpty()
    .split(',')
    .filter { it.isNotEmpty() }
    .map { Base64.getDecoder().decode(it).toString(Charsets.UTF_8) }
val githubUpdatesEnabled = dartDefines.any { it.startsWith("PRISM_UPDATE_MANIFEST_URL=https://") }

android {
    namespace = "com.codeVibers.prism_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    signingConfigs {
        // Shared debug key: kept in git on purpose so every teammate's debug build
        // has the SHA-1 registered in Firebase (needed for Google Sign-In).
        // It must never be used for release builds.
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }


    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // 1. Enable core library desugaring
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.codeVibers.prism_app"
        // 2. Set minSdk to at least 21
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("boolean", "GITHUB_UPDATES_ENABLED", "false")
    }

    buildFeatures {
        buildConfig = true
    }

    if (githubUpdatesEnabled) {
        sourceSets.getByName("release").manifest.srcFile("src/githubUpdate/AndroidManifest.xml")
    }

    buildTypes {
        getByName("debug") {
            applicationIdSuffix = ".debug"
        }
        release {
            buildConfigField("boolean", "GITHUB_UPDATES_ENABLED", githubUpdatesEnabled.toString())
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
            // R8: shrink, optimize and obfuscate the Java/Kotlin side.
            // (Dart code is obfuscated separately with --obfuscate at build time.)
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}

dependencies {
    // 3. Add the desugar_jdk_libs dependency
    // We use the string-based 'add' to ensure compatibility with Gradle's DependencyHandler
    add("coreLibraryDesugaring", "com.android.tools:desugar_jdk_libs:2.0.4")
    
    implementation(platform("com.google.firebase:firebase-bom:33.10.0"))
    implementation("com.google.firebase:firebase-analytics")
}