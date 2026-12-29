plugins {
    id("com.android.application") version "8.5.2"
    kotlin("android") version "2.0.21"
}

android {
    namespace = "nulljosh.blackcomb"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.nulljosh.lucarne"
        minSdk = 26
        targetSdk = 34
        versionCode = 3
        versionName = "2.2.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

// The same rules and storage as the desktop window. Only its JavaFX screen stays out.
kotlin.sourceSets.getByName("main").kotlin {
    srcDirs("../src/commonMain/kotlin", "../src/jvmMain/kotlin")
    exclude("**/Desktop.kt")
}
