import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// 2.12: endereço do Supabase e chave publicável, os mesmos do site (site/config.js), para o resumo de uso (nv_sinal)
val configJs = rootProject.file("../site/config.js").readText()
fun lerConfig(nome: String): String =
    Regex("""$nome\s*:\s*["']([^"']+)["']""").find(configJs)?.groupValues?.get(1)
        ?: throw GradleException("$nome não encontrado em site/config.js")

// Assinatura própria: iptv-tv/assinatura.properties (fora do git; mesmas chaves do midia-tv). Sem ele, chave de depuração.
val assinatura = Properties().apply {
    val f = rootProject.file("assinatura.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    // Robolectric (TelaTest) precisa dos recursos do app nos testes de unidade
    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all { t -> (project.findProperty("robolectric.dir") as String?)?.let {
            t.systemProperty("robolectric.offline", "true"); t.systemProperty("robolectric.dependency.dir", it) } }
    }
    namespace = "app.iptv.player"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.iptv.player"
        minSdk = 24          // Android 7.0
        targetSdk = 36
        versionCode = 40
        versionName = "2.38"
        buildConfigField("String", "SUPABASE_URL", "\"${lerConfig("SUPABASE_URL")}\"")
        buildConfigField("String", "SUPABASE_CHAVE", "\"${lerConfig("SUPABASE_ANON_KEY")}\"")
    }
    buildFeatures { buildConfig = true }

    // Dois sabores da mesma base: "tv" (NVPlayer da TV, applicationId original) e "celular" (NVPlayer Lite, app de toque
    // para celular — pedido do Marco em 27/11/2026). O Lite tem applicationId próprio, então os dois coexistem no mesmo
    // aparelho. Toda a camada de dados (Xtream, M3U, Repositório, Rede, Licença, Telemetria, EPG) é compartilhada por
    // src/main; cada sabor traz só a sua tela (MainActivity para a TV, CelularActivity para o Lite, em src/celular).
    flavorDimensions += "tela"
    productFlavors {
        create("tv") {
            dimension = "tela"
            // applicationId herdado: app.iptv.player (instala por cima das versões anteriores da TV)
        }
        create("celular") {
            dimension = "tela"
            applicationId = "app.iptv.player.lite"
            versionCode = 7
            versionName = "1.6"
        }
    }

    signingConfigs {
        if (assinatura.isNotEmpty()) {
            create("propria") {
                storeFile = rootProject.file(assinatura.getProperty("arquivo"))
                storePassword = assinatura.getProperty("senha")
                keyAlias = assinatura.getProperty("apelido")
                keyPassword = assinatura.getProperty("senha_chave") ?: assinatura.getProperty("senha")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = if (assinatura.isNotEmpty()) signingConfigs.getByName("propria") else signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    lint { abortOnError = true; checkReleaseBuilds = true; disable += setOf("IconLauncherShape", "GradleDependency", "NewerVersionAvailable", "SetTextI18n") }
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

dependencies {
    val media3 = "1.11.1"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-exoplayer-hls:$media3")
    implementation("androidx.media3:media3-exoplayer-dash:$media3")
    implementation("androidx.media3:media3-ui:$media3")
    implementation("androidx.media3:media3-datasource-okhttp:$media3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.squareup.okhttp3:okhttp-dnsoverhttps:4.12.0")
    implementation("androidx.recyclerview:recyclerview:1.4.0")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.activity:activity-ktx:1.11.0")
    implementation("com.google.zxing:core:3.5.3")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("androidx.test:core:1.6.1")
}
