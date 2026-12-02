import java.net.URI
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest

import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Real release signing key — see android/key.properties (gitignored,
// never committed) for the actual secrets. Falls back to the debug
// keystore when that file is missing (e.g. a fresh clone without it)
// so `flutter run`/local builds without the real key still work; only
// an intentional release build meant for distribution needs it present.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.nox.nox_iptv"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.nox.nox_iptv"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    // Usenet engine (UsenetEngine.kt): the executable from the fetchUsenetEngine task below, and its
    // license notices (assets/usenet-licenses). Extracted on install: it is started, not loaded.
    sourceSets {
        getByName("main") {
            jniLibs.srcDir(layout.buildDirectory.dir("generated/usenet/jniLibs").get().asFile)
            assets.srcDir(rootProject.file("usenet/assets"))
        }
    }
    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += "**/libnuvio_usenet.so"
        }
    }

    buildTypes {
        debug {
            // A distinct package id (+ label override in
            // src/debug/AndroidManifest.xml) so this installs side-by-side
            // with the real release build instead of replacing it — lets a
            // debug build (real Dart stack traces, none of release's
            // stripped assertions) be used to chase a hard-to-diagnose
            // crash on a real device without disturbing the stable app or
            // its data.
            applicationIdSuffix = ".debug"
        }
        release {
            // Real key when key.properties is present (see above); falls
            // back to the debug keystore otherwise so this still builds
            // on a machine that hasn't set one up. Confirmed as a real
            // issue before this: every prior release was debug-signed,
            // which uses the same well-known shared password on every
            // dev machine — no real guarantee a downloaded APK actually
            // came from this project, and some scanners specifically
            // flag a debug-signed release build as suspicious.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.work:work-runtime:2.10.5")
    // Watch Next + the Favourites row on Android TV launchers (LauncherChannels.kt).
    implementation("androidx.tvprovider:tvprovider:1.1.0")
    // Network folder (SMB) for recordings and downloads (NetworkFolder.kt).
    implementation("com.hierynomus:smbj:0.14.0")
    testImplementation("junit:junit:4.13.2")
    // Real org.json on the JVM for UsenetEngineTest (android.jar's is a stub there).
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}

// The Nuvio usenet engine (android/usenet/README.md): the pinned Android executables, downloaded once
// into android/usenet/prebuilt (git-ignored), checked against manifest.json's SHA-256 and copied to
// build/generated/usenet/jniLibs/<abi>/libnuvio_usenet.so for the APK. ARM only (boxes and phones).
fun usenetSha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().use { input ->
        val buffer = ByteArray(65536)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

val usenetRoot = rootProject.file("usenet")
val usenetGenerated = layout.buildDirectory.dir("generated/usenet/jniLibs")
val fetchUsenetEngine = tasks.register("fetchUsenetEngine") {
    val manifestFile = File(usenetRoot, "manifest.json")
    inputs.file(manifestFile)
    outputs.dir(usenetGenerated)
    doLast {
        val manifest = groovy.json.JsonSlurper().parse(manifestFile) as Map<*, *>
        val sums = manifest["binarySha256"] as Map<*, *>
        val baseUrl = manifest["downloadBaseUrl"] as String
        check(baseUrl.matches(Regex("https://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/download/[A-Za-z0-9_.-]+"))) {
            "Invalid usenet engine release URL"
        }
        for (abi in listOf("arm64-v8a", "armeabi-v7a")) {
            val expected = sums[abi] as String
            check(expected.matches(Regex("[0-9a-f]{64}"))) { "Invalid usenet engine checksum for $abi" }
            val prebuilt = File(usenetRoot, "prebuilt/$abi/libnuvio_usenet.so")
            if (!prebuilt.exists() || usenetSha256(prebuilt) != expected) {
                check(!gradle.startParameter.isOffline) { "Usenet engine for $abi is missing: build once online" }
                prebuilt.parentFile.mkdirs()
                val part = File(prebuilt.parentFile, "libnuvio_usenet.so.part")
                logger.lifecycle("Downloading the usenet engine for $abi")
                val connection = URI("$baseUrl/libnuvio_usenet-$abi.so").toURL().openConnection()
                connection.connectTimeout = 30000
                connection.readTimeout = 120000
                connection.getInputStream().use { input -> part.outputStream().use { input.copyTo(it) } }
                check(usenetSha256(part) == expected) {
                    part.delete()
                    "Usenet engine download for $abi failed its SHA-256 check"
                }
                Files.move(part.toPath(), prebuilt.toPath(),
                    StandardCopyOption.REPLACE_EXISTING)
            }
            val out = usenetGenerated.get().file("$abi/libnuvio_usenet.so").asFile
            out.parentFile.mkdirs()
            prebuilt.copyTo(out, overwrite = true)
        }
    }
}
tasks.named("preBuild") { dependsOn(fetchUsenetEngine) }
