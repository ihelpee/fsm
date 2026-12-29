plugins {
    kotlin("jvm") version "2.0.21"
}

group = "io.github.ihelpee"
version = "0.2.0"

// Maven Central publishing metadata (POM): author Alex Gotardi.
// The publishing plugin wiring lands with the first release; these values
// are the canonical ones for io.github.ihelpee:fsm.
extra["pomName"] = "fsm (Kotlin)"
extra["pomDescription"] = "Kotlin implementation of the fsm state machine"
extra["pomUrl"] = "https://github.com/ihelpee/fsm"
extra["pomScm"] = "https://github.com/ihelpee/fsm"
extra["pomLicense"] = "Apache-2.0"
extra["pomDeveloperId"] = "alexgotardi"
extra["pomDeveloperName"] = "Alex Gotardi"
extra["pomDeveloperUrl"] = "https://github.com/alexgotardi"

repositories {
    mavenCentral()
}

dependencies {
    implementation("com.fasterxml.jackson.module:jackson-module-kotlin:2.18.2")
    testImplementation(kotlin("test"))
}

tasks.test {
    useJUnitPlatform()
}

kotlin {
    jvmToolchain(21)
}
tasks.jar {
    archiveBaseName.set("ihelpee-fsm")
}
