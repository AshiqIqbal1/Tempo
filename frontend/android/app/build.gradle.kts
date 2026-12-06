import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The release key comes from android/key.properties (never
// committed). Without it the release build fails, unless the explicit opt-in
// TEMPO_ALLOW_DEBUG_SIGNING=true is set, which signs with the debug key so CI
// can build APKs without the owner's secret. See README, "Release builds".
val keyPropsFile = rootProject.file("key.properties")
val keyProps: Properties? =
    if (keyPropsFile.exists()) Properties().apply { keyPropsFile.inputStream().use { load(it) } } else null
val keyStoreFile = keyProps?.getProperty("storeFile")?.takeIf { it.isNotBlank() }?.let { file(it) }
val allowDebugSigning = System.getenv("TEMPO_ALLOW_DEBUG_SIGNING") == "true"

fun releaseKeyProblem(): String? {
    val props = keyProps
        ?: return "Release signing is not configured: ${keyPropsFile.path} not found. " +
            "Create it (see README, \"Release builds\") or, for an unofficial " +
            "debug-signed build such as CI, set TEMPO_ALLOW_DEBUG_SIGNING=true."
    val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .filter { props.getProperty(it).isNullOrBlank() }
    if (missing.isNotEmpty()) {
        return "${keyPropsFile.path} is missing: ${missing.joinToString(", ")}."
    }
    val store = keyStoreFile!!
    if (!store.isFile) {
        return "Keystore not found: ${store.path} (storeFile in ${keyPropsFile.path}, " +
            "resolved relative to android/app)."
    }
    return null
}

// A key.properties that exists must be valid; the opt-in only covers its absence.
val keyProblem = if (keyProps != null || !allowDebugSigning) releaseKeyProblem() else null

android {
    namespace = "io.github.ashiqiqbal1.tempo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // A different id from the 2.x app, so 3.0 installs next to it as its
        // own app.
        applicationId = "io.github.ashiqiqbal1.tempo"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keyProps != null && keyProblem == null) {
            create("release") {
                storeFile = keyStoreFile
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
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
    if (releaseRequested && keyProps == null) {
        logger.quiet("WARNING: release APK is signed with the DEBUG key (TEMPO_ALLOW_DEBUG_SIGNING). Do not distribute it.")
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // JVM unit tests for the native logic that does not touch Android
    // (src/test/kotlin). Not part of the app.
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}
