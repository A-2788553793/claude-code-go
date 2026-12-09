allprojects {
    repositories { google(); mavenCentral(); maven { url = uri("https://jitpack.io") } }
}
val sharedBuildDir = rootProject.layout.projectDirectory.dir("../build")
rootProject.layout.buildDirectory.set(sharedBuildDir)
subprojects {
    layout.buildDirectory.set(sharedBuildDir.dir(project.name))
    evaluationDependsOn(":app")
}
tasks.register<Delete>("clean") { delete(rootProject.layout.buildDirectory) }
