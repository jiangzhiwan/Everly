plugins {
    id("com.android.application")
}

val iosProject = rootProject.layout.projectDirectory.file("../Everly.xcodeproj/project.pbxproj")
val iosSettings = providers.fileContents(iosProject).asText.get()

fun iosVersion(setting: String): String {
    val values = Regex("""(?m)^\s*$setting\s*=\s*([^;]+);""")
        .findAll(iosSettings)
        .map { it.groupValues[1].trim().trim('"') }
        .toSet()
    return values.singleOrNull() ?: error("Expected one iOS value for $setting, found $values")
}

android {
    namespace = "com.everlyai.everly"
    buildFeatures.buildConfig = true
    compileSdk {
        version = release(37) { minorApiLevel = 0 }
    }
    defaultConfig {
        applicationId = "com.everlyai.everly"
        minSdk = 26
        targetSdk = 36
        versionName = iosVersion("MARKETING_VERSION")
        versionCode = iosVersion("CURRENT_PROJECT_VERSION").toInt()
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
}

dependencies {
    implementation("androidx.activity:activity:1.11.0")
    implementation("androidx.core:core:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
    testImplementation("org.json:json:20250517")
}
