plugins {
    kotlin("multiplatform") version "2.0.21"
}

kotlin {
    // Desktop (Windows and Linux) runs on the JVM. Android and a native UI come later.
    jvm()

    sourceSets {
        commonTest.dependencies {
            implementation(kotlin("test"))
        }
    }
}
