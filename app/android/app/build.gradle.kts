plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// 自动构建时用运行序号作版本号，后一包可以直接覆盖安装前一包。
val buildNumber = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt()

// 测试签名的密钥不进仓库，说明见 keystore/README.md。
// 自动构建把它从仓库的密钥设置里取出来放到这个位置；这个文件不存在时退回调试签名。
val sharedKeystore = rootProject.file("keystore/sport-test.jks")
val sharedKeystorePassword = System.getenv("SPORT_KEYSTORE_PASSWORD")?.takeIf { it.isNotEmpty() } ?: "sport-test"

android {
    namespace = "sport.app"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.sport.vbt"
        minSdk = 31
        targetSdk = 35
        versionCode = buildNumber
        versionName = "0.1.$buildNumber"
    }

    signingConfigs {
        // 固定的测试签名：签名相同，后一包才能直接覆盖安装前一包。
        if (sharedKeystore.exists()) {
            create("shared") {
                storeFile = sharedKeystore
                storePassword = sharedKeystorePassword
                keyAlias = "sport-test"
                keyPassword = sharedKeystorePassword
            }
        }
    }

    buildTypes {
        debug {
            signingConfigs.findByName("shared")?.let { signingConfig = it }
        }
        // 装到手机上验证的是这一种：开启优化、不可调试，测到的性能才有意义。
        release {
            isMinifyEnabled = false
            // 没有固定签名时用构建机临时生成的调试签名：能装，但每次签名不同，装新包前要先卸载旧包。
            signingConfig = signingConfigs.findByName("shared") ?: signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    lint {
        // 自动构建只负责编译、测试和打包。静态检查以后单独加一步，不让它拦住安装包。
        checkReleaseBuilds = false
    }
}

dependencies {
    implementation(project(":kernel"))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
}
