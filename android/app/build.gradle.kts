import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKeys = Properties().apply {
    rootProject.file("key.properties").takeIf { it.isFile }?.inputStream()?.use { load(it) }
}
val hasReleaseKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    .all { !releaseKeys.getProperty(it).isNullOrBlank() }

android {
    namespace = "com.example.flutter_lina"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // 本地通知插件要求开启 desugaring（用于在旧版安卓上支持定时通知）。
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.flutter_lina"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = 110
        versionName = "1.0.0"
    }

    signingConfigs {
        if (hasReleaseKeys) {
            create("distribution") {
                storeFile = rootProject.file(releaseKeys.getProperty("storeFile"))
                storePassword = releaseKeys.getProperty("storePassword")
                keyAlias = releaseKeys.getProperty("keyAlias")
                keyPassword = releaseKeys.getProperty("keyPassword")
            }
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("distribution")
            proguardFiles("wrist-workmanager-proguard.pro")
        }
    }
}

val verifyReleaseInputs = tasks.register("verifyReleaseInputs") {
    doLast {
        val env = rootProject.file("../.env")
        val lines = if (env.isFile) env.readLines().map { it.trim() }.filter { it.isNotEmpty() } else emptyList()
        val version = Regex("""APP_VERSION\s*=\s*\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.+-]+)?""")
        // No userinfo, query, fragment, inline comment or extra field in bundled release assets.
        val endpoint = Regex("""LINA_API_BASE_URL\s*=\s*https://[A-Za-z0-9.-]+(?::\d+)?(?:/[A-Za-z0-9._~/-]*)?""")
        check(lines.size == 2 && lines.any(version::matches) && lines.any(endpoint::matches)) {
            "Distribution .env must contain only APP_VERSION and a public HTTPS LINA_API_BASE_URL; use a clean build directory."
        }
        check(hasReleaseKeys && rootProject.file(releaseKeys.getProperty("storeFile")).isFile) {
            "Configure the distribution keystore in android/key.properties. No debug-signing fallback."
        }
    }
}
tasks.matching { it.name == "preReleaseBuild" || it.name == "compileFlutterBuildRelease" }
    .configureEach { dependsOn(verifyReleaseInputs) }

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
