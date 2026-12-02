// Rave It Out for Android (android-port branch). The engine is libraveitout.so,
// started by NativeActivity; RaveItOutActivity (Java) only adds immersive mode.
plugins {
    id("com.android.application")
}

android {
    namespace = "io.github.raveitoutofficial.raveitout"
    compileSdk = 36
    ndkVersion = "30.0.16248370"

    defaultConfig {
        applicationId = "io.github.raveitoutofficial.raveitout"
        minSdk = 31          // Android 12+: AAudio, ANativeWindow_setFrameRate
        targetSdk = 36
        versionCode = 1
        versionName = "0.1-dev"
        ndk { abiFilters += "arm64-v8a" }   // Pixel 10 Pro XL (Tensor G5)
        externalNativeBuild {
            cmake { arguments += listOf("-DANDROID_STL=c++_shared") }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.31.6"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("debug")   // personal sideload only
        }
    }
}
