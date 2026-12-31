import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名：读取 android/key.properties「不入库 | 模板 android/key.properties.example」。
// 缺失时直接失败，绝不回退 debug 签名 —— 与音乐项目共用同一张 Rinagi 发布者证书。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (!keystorePropertiesFile.exists()) {
    throw GradleException(
        "缺少 android/key.properties：Android 正式签名配置不存在。" +
            "参考 android/key.properties.example 补全「密钥库见 _setup/codesign/PASSWORD_ANDROID.txt」。"
    )
}
keystoreProperties.load(FileInputStream(keystorePropertiesFile))

android {
    namespace = "im.rinagi.telegram_client"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "im.rinagi.telegram_client"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 本包只产出 arm64-v8a（Flutter 侧用 --target-platform android-arm64 编译，jniLibs 也仅放 arm64-v8a）。
        ndk {
            abiFilters.clear()
            abiFilters.add("arm64-v8a")
        }
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = file(keystoreProperties["storeFile"] as String)
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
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
    // 本地轻量二维码解码核心，仅用于设备管理里的「扫码关联桌面设备」
    implementation(files("libs/zxing-core-3.5.3.jar"))
    // 通话媒体引擎 ntgcalls 的 Java 接口与 WebRTC Java 类（原生库在 jniLibs/arm64-v8a）
    implementation(files("libs/ntgcalls-classes.jar"))
    implementation(files("libs/webrtc.jar"))
    // FCM：不依赖 google-services 插件，google-services.json 由 configure_fcm.ps1 放入 assets 后运行时解析。
    implementation(platform("com.google.firebase:firebase-bom:33.7.0"))
    implementation("com.google.firebase:firebase-messaging")
}