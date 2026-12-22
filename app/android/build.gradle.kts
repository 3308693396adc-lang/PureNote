allprojects {
    repositories {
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
    // file_picker 8.3.7 sets compileSdk 34 inside its own script. Register
    // before that script finishes so finalizeDsl can raise it to 36.
    pluginManager.withPlugin("com.android.library") {
        val components = extensions.findByName("androidComponents") ?: return@withPlugin
        val finalize = components.javaClass.methods.firstOrNull { method ->
            method.name == "finalizeDsl" &&
                method.parameterCount == 1 &&
                method.parameterTypes[0].name.contains("Action")
        } ?: return@withPlugin
        val action = object : Action<Any> {
            override fun execute(extension: Any) {
                val setter = (extension as Any).javaClass.methods.firstOrNull { method ->
                    method.name == "setCompileSdk" && method.parameterCount == 1
                } ?: return
                setter.invoke(extension, 36)
            }
        }
        finalize.invoke(components, action)
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
