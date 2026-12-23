import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Assinatura: karaoke-tv/assinatura.properties + .jks (FORA do git). Sem ela sai com a chave de depuração.
val assinatura = Properties().apply {
    val f = rootProject.file("assinatura.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all { t -> (project.findProperty("robolectric.dir") as String?)?.let {
            t.systemProperty("robolectric.offline", "true"); t.systemProperty("robolectric.dependency.dir", it) } }
    }
    namespace = "br.com.nervia.karaoke"
    compileSdk = 36
    defaultConfig {
        applicationId = "br.com.nervia.karaoke"
        minSdk = 24          // Android 7.0
        targetSdk = 36
        versionCode = 2       // subir junto com site/nvkaraoke.json (codigo e nome)
        versionName = "1.1"
    }
    signingConfigs {
        if (assinatura.isNotEmpty()) create("propria") {
            storeFile = rootProject.file(assinatura.getProperty("arquivo"))
            storePassword = assinatura.getProperty("senha")
            keyAlias = assinatura.getProperty("apelido")
            keyPassword = assinatura.getProperty("senha")
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName(if (assinatura.isNotEmpty()) "propria" else "debug")
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    lint { abortOnError = true; checkReleaseBuilds = true; disable += setOf("IconLauncherShape", "GradleDependency", "NewerVersionAvailable", "SetTextI18n", "GestureBackNavigation") }
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

dependencies {
    implementation("androidx.core:core-ktx:1.17.0")   // FileProvider da atualização
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
}
