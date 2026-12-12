allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

buildscript {
    repositories {
        google()
        mavenCentral()
    }
    dependencies {
        // Google Services plugin — processes android/app/google-services.json
        classpath("com.google.gms.google-services:com.google.gms.google-services.gradle.plugin:4.4.4")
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

// AGP 9 requires every Android library in the build graph to compile against API 36+.
// Some Flutter plugins (e.g. file_picker 8.3.7) still pin compileSdk 34 in their own
// build.gradle, which fails :<plugin>:checkReleaseAarMetadata. Raise compileSdk for
// library subprojects only; the app module keeps flutter.compileSdkVersion.
subprojects {
    plugins.withId("com.android.library") {
        @Suppress("UNCHECKED_CAST")
        val androidComponents =
            extensions.findByName("androidComponents")
                as? com.android.build.api.variant.AndroidComponentsExtension<*, *, *>
        androidComponents?.finalizeDsl { ext ->
            val api = 36
            val applied = listOf(
                Int::class.javaPrimitiveType!!,
                Integer::class.java,
            ).any { type ->
                try {
                    ext.javaClass.getMethod("setCompileSdk", type).invoke(ext, api)
                    true
                } catch (_: Exception) {
                    false
                }
            } || runCatching {
                ext.javaClass.getMethod("setCompileSdkVersion", String::class.java)
                    .invoke(ext, "android-$api")
            }.isSuccess
            if (!applied) {
                logger.warn("Unable to raise compileSdk for ${project.name}")
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
