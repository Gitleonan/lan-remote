plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

// Local builds retain the previous debug-signing behavior. Release automation
// requires the real signing key, and fails rather than silently using debug.
val requiredSigning = providers.environmentVariable("LAN_REMOTE_REQUIRE_RELEASE_SIGNING").orNull == "1"
val signingVars = listOf(
    "ANDROID_KEYSTORE_PATH", "ANDROID_KEYSTORE_PASSWORD",
    "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD"
).associateWith { providers.environmentVariable(it).orNull }
val haveReleaseSigning = signingVars.values.all { !it.isNullOrBlank() }
if (requiredSigning || signingVars.values.any { it != null }) {
    check(haveReleaseSigning) { "Incomplete release signing configuration" }
}
val arm64Only = providers.environmentVariable("LAN_REMOTE_ARM64_ONLY").orNull == "1"

android {
    namespace = "cn.leo.lanremote"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "cn.leo.lanremote"
        minSdk = 26
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    signingConfigs {
        if (haveReleaseSigning) {
            create("lanRemoteRelease") {
                storeFile = file(signingVars.getValue("ANDROID_KEYSTORE_PATH")!!)
                storePassword = signingVars.getValue("ANDROID_KEYSTORE_PASSWORD")!!
                keyAlias = signingVars.getValue("ANDROID_KEY_ALIAS")!!
                keyPassword = signingVars.getValue("ANDROID_KEY_PASSWORD")!!
                check(storeFile!!.isFile) { "Release signing keystore missing" }
            }
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (haveReleaseSigning) "lanRemoteRelease" else "debug")
        }
    }
    testOptions { unitTests.all { it.useJUnitPlatform() } }
    packaging {
        resources.excludes += setOf("META-INF/LICENSE*", "META-INF/versions/**")
        // Some Android libraries supply their own native artifacts for ABIs
        // Flutter did not target. Do not ship those incomplete ABIs in CI.
        if (arm64Only) {
            jniLibs.excludes += setOf(
                "**/armeabi-v7a/*.so", "**/armeabi/*.so",
                "**/x86/*.so", "**/x86_64/*.so"
            )
        }
    }
}
kotlin { compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 } }
flutter { source = "../.." }
dependencies {
    testImplementation("org.junit.jupiter:junit-jupiter:5.11.4")
    testRuntimeOnly("org.junit.platform:junit-platform-launcher:1.11.4")
    implementation(project(":protocol"))
    implementation("androidx.datastore:datastore-preferences:1.1.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
}
