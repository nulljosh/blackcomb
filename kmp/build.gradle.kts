plugins {
    kotlin("multiplatform") version "2.0.21"
}

// JavaFX ships one build per system, so pick the one for this machine.
val os = System.getProperty("os.name").lowercase()
val javafxPlatform = when {
    os.startsWith("windows") -> "win"
    os.startsWith("mac") -> "mac"
    else -> "linux"
} + if (System.getProperty("os.arch") == "aarch64") "-aarch64" else ""

kotlin {
    // Desktop (Windows and Linux) runs on the JVM. Android is in android/.
    jvm()

    sourceSets {
        commonTest.dependencies {
            implementation(kotlin("test"))
        }
        jvmMain.dependencies {
            for (module in listOf("base", "graphics", "controls", "media", "web")) {
                implementation("org.openjfx:javafx-$module:17.0.13:$javafxPlatform")
            }
        }
    }
}

// `gradle run` opens the desktop browser.
tasks.register<JavaExec>("run") {
    val main = kotlin.targets.getByName("jvm").compilations.getByName("main")
    classpath(main.output.allOutputs, configurations.named("jvmRuntimeClasspath"))
    mainClass.set("nulljosh.blackcomb.DesktopKt")
}
