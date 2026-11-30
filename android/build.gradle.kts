allprojects {
    repositories {
        // 阿里云镜像优先，避免依赖下载卡在 Google 源（同 settings.gradle.kts）。
        maven("https://maven.aliyun.com/repository/google")
        maven("https://maven.aliyun.com/repository/public")
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// 个别第三方插件（如 flutter_pcm_sound）自己写死了较低的 compileSdk，
// 和 Flutter 引擎带的 androidx 依赖不兼容。统一抬到 Flutter 默认的 36。
subprojects {
    if (name != "app") {
        afterEvaluate {
            extensions.findByName("android")?.let { ext ->
                (ext as? com.android.build.gradle.LibraryExtension)?.let { lib ->
                    val current = lib.compileSdk ?: 0
                    if (current < 36) {
                        lib.compileSdk = 36
                    }
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
