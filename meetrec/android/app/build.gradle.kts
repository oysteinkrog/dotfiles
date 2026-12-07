import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Hosts the app may reach over plain HTTP. The company tailnet has no TLS
// certificates, so the desktop is reached with http://. The list lives in
// local.properties (not committed), for example:
//   meetrec.cleartextHosts=my-desktop,my-desktop.tailnet.example,100.64.0.1
val localProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val cleartextHosts: List<String> =
    (localProps.getProperty("meetrec.cleartextHosts") ?: "")
        .split(",").map { it.trim() }.filter { it.isNotEmpty() }

abstract class NetworkConfigTask : DefaultTask() {
    @get:Input abstract val hosts: ListProperty<String>
    @get:OutputDirectory abstract val outDir: DirectoryProperty

    @TaskAction
    fun write() {
        val domains = hosts.get().joinToString("\n") {
            "        <domain includeSubdomains=\"false\">$it</domain>"
        }
        val xml = """<?xml version="1.0" encoding="utf-8"?>
<!-- Generated from meetrec.cleartextHosts in local.properties. -->
<network-security-config>
    <base-config cleartextTrafficPermitted="false" />
    <domain-config cleartextTrafficPermitted="true">
$domains
    </domain-config>
</network-security-config>
"""
        val f = outDir.get().file("xml/network_security_config.xml").asFile
        f.parentFile.mkdirs()
        f.writeText(xml)
    }
}

val networkConfig = tasks.register<NetworkConfigTask>("meetrecNetworkConfig") {
    hosts.set(cleartextHosts.ifEmpty { listOf("localhost") })
    outDir.set(layout.buildDirectory.dir("generated/meetrec-res"))
}

android {
    namespace = "app.meetrec.recorder"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        applicationId = "app.meetrec.recorder"
        minSdk = 34
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        buildConfigField("String", "CLEARTEXT_HOSTS", "\"${cleartextHosts.joinToString(",")}\"")
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Sideloaded on one phone. The debug key on the build machine signs it, so
            // updates install over the old version.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }
}

androidComponents {
    onVariants { variant ->
        variant.sources.res?.addGeneratedSourceDirectory(networkConfig, NetworkConfigTask::outDir)
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2026.12.00")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.animation:animation")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.1")
    implementation("androidx.lifecycle:lifecycle-process:2.11.1")
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("com.google.android.gms:play-services-code-scanner:16.1.0")
    // The code scanner brings an old Fragment; activity results need 1.3 or later.
    implementation("androidx.fragment:fragment-ktx:1.9.1")
    debugImplementation("androidx.compose.ui:ui-tooling")
    testImplementation("junit:junit:4.13.2")
}
