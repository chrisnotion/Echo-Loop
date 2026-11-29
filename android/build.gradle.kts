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
    configurations.configureEach {
        resolutionStrategy.eachDependency {
            if (requested.group == "com.posthog" &&
                (requested.name == "posthog-android" || requested.name == "posthog")
            ) {
                useVersion("3.38.0")
                because("posthog_flutter 5.23.1 误写闭区间导致拉取不兼容的 4.0.0")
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
