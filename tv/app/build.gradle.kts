plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "cafe.getapps.vietsub.tv"
    compileSdk = 35
    defaultConfig {
        applicationId = "cafe.getapps.vietsub.tv"
        minSdk = 26 // Bravia Google TV (2021+) chạy Android 10+
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("com.squareup.okhttp3:okhttp:4.12.0") // WebSocket tới Mac
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303") // org.json thật cho unit test (bản Android chỉ là stub)
}
