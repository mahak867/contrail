import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

fun prop(name: String): String = providers.gradleProperty(name).orNull.orEmpty()

android {
    namespace = "app.contrail"
    compileSdk = 36

    defaultConfig {
        applicationId = prop("contrail.applicationId")
        minSdk = 26
        targetSdk = 36
        versionCode = prop("contrail.versionCode").toInt()
        versionName = prop("contrail.versionName")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("String", "SERVER_URL", "\"${prop("contrail.serverUrl")}\"")
        buildConfigField("String", "PRODUCT_MONTHLY", "\"${prop("contrail.productMonthly")}\"")
        buildConfigField("String", "PRODUCT_YEARLY", "\"${prop("contrail.productYearly")}\"")
    }

    signingConfigs {
        // Test builds only: a well-known password and no rights on Google Play. Sharing it lets a newer test build
        // install over an older one, whoever built it.
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
        // The Play upload key stays with the owner (see RELEASE.md). Nothing about it is in the repository.
        val upload = System.getenv("CONTRAIL_UPLOAD_STORE")
        if (!upload.isNullOrBlank()) {
            create("upload") {
                storeFile = file(upload)
                storePassword = System.getenv("CONTRAIL_UPLOAD_STORE_PASSWORD")
                keyAlias = System.getenv("CONTRAIL_UPLOAD_KEY_ALIAS")
                keyPassword = System.getenv("CONTRAIL_UPLOAD_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("upload")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    lint {
        warningsAsErrors = false
        abortOnError = true
        // Newer library versions are a choice to make on purpose, not a build failure.
        disable += setOf("OldTargetApi", "UseKtx", "GradleDependency", "NewerVersionAvailable", "AndroidGradlePluginVersion")
        textReport = true
    }

    packaging {
        resources.excludes += setOf("/META-INF/{AL2.0,LGPL2.1}", "META-INF/INDEX.LIST", "META-INF/DEPENDENCIES")
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.foundation)
    implementation(libs.compose.material3)
    implementation(libs.compose.icons)
    implementation(libs.activity.compose)
    implementation(libs.core.ktx)
    implementation(libs.coroutines.android)
    implementation(libs.work.runtime)
    implementation(libs.billing)
    implementation(libs.coil.compose)
    implementation(libs.exif)
    implementation(libs.splash)
    constraints {
        // Play Billing's own libraries ask for a Fragment too old for the photo picker and the alerts prompt.
        implementation(libs.fragment)
    }

    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test.junit4)
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.junit)
    debugImplementation(libs.compose.ui.test.manifest)
}
