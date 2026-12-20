plugins {
    id("com.android.application") version "8.7.3"
    id("org.jetbrains.kotlin.android") version "2.0.21"
    id("com.google.devtools.ksp") version "2.0.21-1.0.25"
}

android {
    namespace = "plus.aimo.jotfinch"
    compileSdk = 35
    sourceSets["test"].resources.srcDir(rootProject.file("../../docs/fixtures"))
    buildFeatures { buildConfig = true }
    ndkVersion = providers.gradleProperty("jotfinchNdkVersion").orElse("28.2.13676358").get()
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }
    packaging { jniLibs.useLegacyPackaging = false }
    defaultConfig {
        applicationId = "plus.aimo.jotfinch"
        ndk { abiFilters += "arm64-v8a" }
        minSdk = 26
        targetSdk = 35
        testInstrumentationRunner = "plus.aimo.jotfinch.DeviceTests"
        versionCode = System.getenv("VERSION_CODE")?.toInt() ?: 300
        versionName = System.getenv("VERSION_NAME") ?: "0.3.0"
    }
    val releaseKey = System.getenv("ANDROID_KEYSTORE_PATH")?.takeIf { it.isNotBlank() }
    if (releaseKey != null) {
        signingConfigs.create("distribution") {
            storeFile = rootProject.file(releaseKey)
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
        }
    }
    buildTypes {
        debug { applicationIdSuffix = ".debug"; versionNameSuffix = "-debug" }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            if (releaseKey != null) signingConfig = signingConfigs.getByName("distribution")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("androidx.room:room-runtime:2.6.1")
    ksp("com.google.devtools.ksp:symbol-processing-api:2.0.21-1.0.25")
    ksp("com.google.guava:guava:33.3.1-jre")
    ksp("androidx.room:room-compiler:2.6.1")
    implementation("androidx.core:core:1.15.0")
    implementation("androidx.lifecycle:lifecycle-service:2.8.7")
    implementation("androidx.work:work-runtime:2.10.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20180813")
}
