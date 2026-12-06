import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val firebaseDefines = (project.findProperty("dart-defines") as? String).orEmpty()
    .split(",").filter { it.isNotEmpty() }.mapNotNull {
        val value = String(Base64.getDecoder().decode(it), Charsets.UTF_8).split("=", limit = 2)
        if (value.size == 2) value[0] to value[1] else null
    }.toMap()

android {
    namespace = "com.example.kitchentable"
    buildFeatures { resValues = true }
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        resValue("string", "app_check_site_key", firebaseDefines["KT_APPCHECK_SITE_KEY"].orEmpty())
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.kitchentable"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        mapOf("google_app_id" to "KT_FIREBASE_APP", "google_api_key" to "KT_FIREBASE_API_KEY",
            "gcm_defaultSenderId" to "KT_FIREBASE_SENDER", "project_id" to "KT_FIREBASE_PROJECT")
            .forEach { (resource, define) ->
                firebaseDefines[define]?.takeIf { it.isNotBlank() }?.let { resValue("string", resource, it) }
            }
    }

    val releaseStore = System.getenv("KT_STORE_FILE")
    signingConfigs {
        if (releaseStore != null) {
            create("kitchenTableRelease") {
                storeFile = file(releaseStore)
                storePassword = System.getenv("KT_STORE_PASSWORD")
                keyAlias = "kitchentable"
                keyPassword = storePassword
            }
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("kitchenTableRelease")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}


dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.mockito:mockito-core:5.14.2")
    implementation(platform("com.google.firebase:firebase-bom:35.2.0"))
    implementation("com.google.firebase:firebase-messaging")
    implementation("com.google.firebase:firebase-auth")
    implementation("com.google.firebase:firebase-firestore")
    implementation("com.google.firebase:firebase-appcheck-recaptcha")
}
