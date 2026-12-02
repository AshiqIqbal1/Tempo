import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The release key comes from android/key.properties (never
// committed). Without it the release build fails, unless the explicit opt-in
// TEMPO_ALLOW_DEBUG_SIGNING=true (env var) or -Ptempo.allowDebugSigning=true
// (Gradle property) is set, which signs with the debug key so CI can build
// APKs without the owner's secret. See README, "Release builds".
val keyPropsFile = rootProject.file("key.properties")
val allowDebugSigning =
    System.getenv("TEMPO_ALLOW_DEBUG_SIGNING") == "true" ||
        project.findProperty("tempo.allowDebugSigning") == "true"

fun releaseKeyProblem(): String? {
    if (!keyPropsFile.exists()) {
        return "Release signing is not configured: ${keyPropsFile.path} not found. " +
            "Create it (see README, \"Release builds\") or, for an unofficial " +
            "debug-signed build such as CI, set TEMPO_ALLOW_DEBUG_SIGNING=true."
    }
    val props = Properties().apply { keyPropsFile.inputStream().use { load(it) } }
    val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .filter { props.getProperty(it).isNullOrBlank() }
    if (missing.isNotEmpty()) {
        return "${keyPropsFile.path} is missing: ${missing.joinToString(", ")}."
    }
    val store = file(props.getProperty("storeFile"))
    if (!store.isFile) {
        return "Keystore not found: ${store.path} (storeFile in ${keyPropsFile.path}, " +
            "resolved relative to android/app)."
    }
    return null
}

// A key.properties that exists must be valid; the opt-in only covers its absence.
val useReleaseKey = keyPropsFile.exists()
val keyProblem = if (useReleaseKey || !allowDebugSigning) releaseKeyProblem() else null

android {
    namespace = "com.example.frontend"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.frontend"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (useReleaseKey && keyProblem == null) {
            create("release") {
                val props = Properties().apply { keyPropsFile.inputStream().use { load(it) } }
                storeFile = file(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }
}

// Fail before any compilation when a release artifact is requested without a
// usable key. Debug builds, tests and analysis never need key.properties.
gradle.taskGraph.whenReady {
    val releaseRequested = allTasks.any { it.project == project && it.name.endsWith("Release") }
    if (releaseRequested && keyProblem != null) {
        throw GradleException(keyProblem)
    }
    if (releaseRequested && !useReleaseKey) {
        logger.warn("WARNING: release APK is signed with the DEBUG key (TEMPO_ALLOW_DEBUG_SIGNING). Do not distribute it.")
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
