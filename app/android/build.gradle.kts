// 版本都写在 gradle/libs.versions.toml。Kotlin 插件的版本由这里声明的两个插件决定。
plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.compose) apply false
}
