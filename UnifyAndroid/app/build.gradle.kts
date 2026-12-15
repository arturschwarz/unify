import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

/** The version shown to people; the same as the Mac and iPhone apps' (MARKETING_VERSION in project.yml). */
val appVersion = "2.2.1"

/**
 * The release key: `.signing/signing.properties` names the keystore in `.signing/` (`storeFile`) and
 * the key (`keyAlias`). The passwords come from the environment, UNIFY_ANDROID_STORE_PASSWORD and
 * UNIFY_ANDROID_KEY_PASSWORD (the store's when unset), or from `storePassword` and `keyPassword` in
 * the file. `.signing/` is never committed. Without the file or a password, release builds take the
 * debug key; scripts/release-android.sh asks for the password and refuses an APK signed with the debug key.
 */
val releaseKey: Properties? = rootProject.file(".signing/signing.properties").takeIf { it.isFile }
    ?.let { file -> Properties().apply { file.inputStream().use { load(it) } } }

android {
    namespace = "de.arturschwarz.unify"
    compileSdk = 37

    defaultConfig {
        // The same identifier as the Mac and iPhone apps.
        applicationId = "de.arturschwarz.unify"
        minSdk = 29
        targetSdk = 36
        // 2.0.0 is 20000: each release's code is higher than the last, as Android needs for an update.
        versionCode = appVersion.split(".").map { it.toInt() }.let { (major, minor, patch) -> major * 10_000 + minor * 100 + patch }
        versionName = appVersion
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        val storePassword = System.getenv("UNIFY_ANDROID_STORE_PASSWORD") ?: releaseKey?.getProperty("storePassword")
        // Only with its password at hand: a build without it (installRelease on a test phone) takes the debug key.
        val buildsRelease = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
        if (releaseKey != null && storePassword == null && buildsRelease) {
            logger.quiet("Warning: release builds are signed with the DEBUG key: set UNIFY_ANDROID_STORE_PASSWORD for the release key.")
        }
        if (releaseKey != null && storePassword != null) {
            create("release") {
                storeFile = rootProject.file(".signing/" + releaseKey.getProperty("storeFile", "unify-release.jks"))
                this.storePassword = storePassword
                keyAlias = releaseKey.getProperty("keyAlias", "unify")
                keyPassword = System.getenv("UNIFY_ANDROID_KEY_PASSWORD") ?: releaseKey.getProperty("keyPassword") ?: storePassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // The release key when it is set up (scripts/release-android.sh insists on it); otherwise the debug key,
            // so a release build still installs on a test phone.
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests {
            isReturnDefaultValues = true
        }
    }

    packaging {
        resources {
            excludes += setOf("META-INF/INDEX.LIST", "META-INF/DEPENDENCIES", "META-INF/*.kotlin_module")
        }
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-process:2.9.4")
    implementation("androidx.compose.material3:material3:1.5.0-beta02")
    implementation("androidx.media3:media3-exoplayer:1.11.1")
    implementation("androidx.media3:media3-exoplayer-hls:1.11.1")
    implementation("androidx.media3:media3-session:1.11.1")
    implementation("androidx.media3:media3-datasource-okhttp:1.11.1")
    implementation("androidx.media3:media3-ui:1.11.1")
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.10.2")
    implementation("io.github.dokar3:quickjs-kt-android:1.0.14")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlin:kotlin-test-junit:2.3.20")
    testImplementation("org.json:json:20250517")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
}
