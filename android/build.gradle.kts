allprojects {
    repositories {
        google()
        mavenCentral()
        // Only present once android/unityLibrary is a real Gradle module
        // (see settings.gradle.kts) — it holds unityLibrary's own .jar/.aar
        // dependencies under libs/.
        val unityLibraryProject = rootProject.findProject(":unityLibrary")
        if (unityLibraryProject != null) {
            flatDir {
                dirs("${unityLibraryProject.projectDir}/libs")
            }
        }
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
// One NDK for every module: the Unity export builds with the NDK r27c bundled
// with the Unity editor (unity.androidNdkPath in gradle.properties), so Flutter
// plugins with native code (e.g. jni) use it too instead of Flutter's default
// NDK, which isn't installed. Plugins asking for an older compileSdk (jni and
// jni_flutter ask for 35, which the Unity-bundled SDK lacks) compile against
// 36, as the app and unityLibrary do. Must be registered before :app is
// evaluated.
val unityNdkPath = providers.gradleProperty("unity.androidNdkPath").orNull
if (unityNdkPath != null) {
    subprojects {
        if (name != "app") {
            afterEvaluate {
                extensions.findByName("android")?.withGroovyBuilder {
                    setProperty("ndkVersion", "27.2.12479018")
                    setProperty("ndkPath", unityNdkPath)
                    val compileSdk = getProperty("compileSdk") as Int?
                    if (compileSdk != null && compileSdk < 36) {
                        setProperty("compileSdk", 36)
                    }
                }
            }
        }
    }
}
// unityLibrary's CMake build (GameActivity, libgame.so) nests paths deep
// enough under this project's long folder path to pass Windows' 260-character
// limit, which ninja can't handle. Stage it under the Gradle user home instead.
findProject(":unityLibrary")?.let { unity ->
    unity.plugins.withId("com.android.library") {
        unity.extensions.getByName("android").withGroovyBuilder {
            "externalNativeBuild" {
                "cmake" {
                    setProperty(
                        "buildStagingDirectory",
                        File(gradle.gradleUserHomeDir, "cxx/um_ar_nav"),
                    )
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
