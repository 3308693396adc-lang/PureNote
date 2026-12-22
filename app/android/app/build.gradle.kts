import java.io.FileInputStream
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.Properties
import org.gradle.api.DefaultTask
import org.gradle.api.GradleException
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.TaskAction

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

abstract class VerifyReleaseSigningTask : DefaultTask() {
    @get:Input
    abstract val signingValid: Property<Boolean>

    @get:Input
    abstract val diagnosticMessage: Property<String>

    @TaskAction
    fun verify() {
        if (!signingValid.get()) {
            throw GradleException(diagnosticMessage.get())
        }
    }
}

fun envTrimmedOrNull(vararg names: String): String? {
    for (n in names) {
        val v = providers.environmentVariable(n).orNull?.trim()
        if (!v.isNullOrEmpty()) return v
    }
    return null
}

fun envSecretOrNull(vararg names: String): String? {
    for (n in names) {
        val v = providers.environmentVariable(n).orNull
        if (!v.isNullOrEmpty()) return v
    }
    return null
}

fun requiresReleaseOrProfileSigning(taskLeafLower: String): Boolean {
    if (taskLeafLower.startsWith("clean") ||
        taskLeafLower.contains("unittest") ||
        taskLeafLower.startsWith("lint")
    ) {
        return false
    }
    if (!taskLeafLower.contains("release") && !taskLeafLower.contains("profile")) {
        return false
    }
    return taskLeafLower.startsWith("assemble") ||
        taskLeafLower.startsWith("bundle") ||
        taskLeafLower.startsWith("package") ||
        taskLeafLower.startsWith("sign") ||
        taskLeafLower.startsWith("validatesigning") ||
        taskLeafLower.startsWith("publish") ||
        taskLeafLower.startsWith("install")
}

val requestedTasks = gradle.startParameter.taskNames
val isPureNonSigningInvocation = requestedTasks.isNotEmpty() && requestedTasks.all { taskName ->
    val lower = taskName.lowercase()
    val leaf = lower.substringAfterLast(':')
    leaf.startsWith("clean") ||
        leaf == "tasks" ||
        leaf == "help" ||
        leaf == "projects" ||
        leaf == "dependencies" ||
        leaf.contains("unittest") ||
        leaf.startsWith("lint") ||
        (lower.contains("debug") && !requiresReleaseOrProfileSigning(leaf))
}
val isDirectReleaseOrProfileSigningRequest = requestedTasks.any { taskName ->
    val leaf = taskName.substringAfterLast(':').lowercase()
    requiresReleaseOrProfileSigning(leaf)
}

val userHomePath = envTrimmedOrNull("USERPROFILE") ?: System.getProperty("user.home") ?: ""
val signingDir = envTrimmedOrNull("PURENOTE_SIGNING_DIR", "RECORDING_SIGNING_DIR")?.let { File(it) }
    ?: File(userHomePath, ".recording-release")
val releaseKeyFile = File(signingDir, "key.properties")
val dpapiFile = File(signingDir, "credentials.dpapi")

val releaseKeys = Properties()
if (releaseKeyFile.isFile) {
    FileInputStream(releaseKeyFile).use { releaseKeys.load(it) }
}
fun propTrimmedOrNull(key: String): String? = releaseKeys.getProperty(key)?.trim()?.takeIf { it.isNotEmpty() }
fun propSecretOrNull(key: String): String? = releaseKeys.getProperty(key)?.takeIf { it.isNotEmpty() }

val explicitStorePass = envSecretOrNull("PURENOTE_KEYSTORE_PASSWORD", "RECORDING_KEYSTORE_PASSWORD")
    ?: propSecretOrNull("storePassword")
val explicitKeyPass = envSecretOrNull("PURENOTE_KEY_PASSWORD", "RECORDING_KEY_PASSWORD")
    ?: propSecretOrNull("keyPassword")

var dpapiStorePass: String? = null
var dpapiKeyPass: String? = null
if (!isPureNonSigningInvocation &&
    (explicitStorePass == null || explicitKeyPass == null) &&
    dpapiFile.isFile &&
    System.getProperty("os.name").lowercase().contains("win")
) {
    val execOut = providers.exec {
        isIgnoreExitValue = true
        environment("_PS_DPAPI_FILE", dpapiFile.absolutePath)
        commandLine(
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "Add-Type -AssemblyName System.Security; " +
                "\$raw = [System.IO.File]::ReadAllBytes(\$env:_PS_DPAPI_FILE); " +
                "\$dec = [System.Security.Cryptography.ProtectedData]::Unprotect(\$raw, \$null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser); " +
                "\$obj = [System.Text.Encoding]::UTF8.GetString(\$dec) | ConvertFrom-Json; " +
                "Write-Output ('SP:' + [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes([string]\$obj.storePassword))); " +
                "Write-Output ('KP:' + [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes([string]\$obj.keyPassword)))"
        )
    }
    if (execOut.result.get().exitValue == 0) {
        for (line in execOut.standardOutput.asText.get().lines().map { it.trim() }) {
            if (line.startsWith("SP:")) {
                val b64 = line.removePrefix("SP:")
                if (b64.isNotEmpty()) {
                    dpapiStorePass = String(Base64.getDecoder().decode(b64), StandardCharsets.UTF_8)
                }
            } else if (line.startsWith("KP:")) {
                val b64 = line.removePrefix("KP:")
                if (b64.isNotEmpty()) {
                    dpapiKeyPass = String(Base64.getDecoder().decode(b64), StandardCharsets.UTF_8)
                }
            }
        }
    }
}

val rawStorePath = envTrimmedOrNull("PURENOTE_KEYSTORE_FILE", "RECORDING_KEYSTORE_FILE") ?: propTrimmedOrNull("storeFile")
val resolvedStoreFile: File? = rawStorePath?.let { p ->
    val candidate = File(p)
    if (candidate.isAbsolute) candidate else File(signingDir, p)
}
val resolvedStorePassword = explicitStorePass ?: dpapiStorePass
val resolvedKeyAlias = envTrimmedOrNull("PURENOTE_KEY_ALIAS", "RECORDING_KEY_ALIAS")
    ?: propTrimmedOrNull("keyAlias")
val resolvedKeyPassword = explicitKeyPass ?: dpapiKeyPass ?: resolvedStorePassword

val missingItems = mutableListOf<String>()
if (resolvedStoreFile == null) {
    missingItems.add("storeFile (未设置 PURENOTE_KEYSTORE_FILE/RECORDING_KEYSTORE_FILE 且未找到 ${releaseKeyFile.absolutePath})")
} else if (!resolvedStoreFile.isFile) {
    missingItems.add("storeFile 指向的密钥库文件不存在: ${resolvedStoreFile.absolutePath}")
}
if (resolvedStorePassword.isNullOrEmpty()) missingItems.add("storePassword")
if (resolvedKeyAlias.isNullOrEmpty()) missingItems.add("keyAlias")
if (resolvedKeyPassword.isNullOrEmpty()) missingItems.add("keyPassword")

val hasValidReleaseSigning = missingItems.isEmpty()
val signingErrorText =
    "[PureNote Signing Gate] Release/Profile 构建缺少正式签名凭据，禁止静默回退 Debug 签名或生成未签名 APK。\n" +
        "缺失项: ${missingItems.joinToString("; ")}\n" +
        "请配置环境变量 (PURENOTE_KEYSTORE_* / RECORDING_KEYSTORE_*) 或确认仓外目录 ${signingDir.absolutePath} 完整。"

if (isDirectReleaseOrProfileSigningRequest && !hasValidReleaseSigning) {
    throw GradleException(signingErrorText)
}

val verifyReleaseSigning = tasks.register("verifyReleaseSigning", VerifyReleaseSigningTask::class.java) {
    signingValid.set(hasValidReleaseSigning)
    diagnosticMessage.set(signingErrorText)
}

tasks.configureEach {
    val taskLeaf = name.lowercase()
    if (name != "verifyReleaseSigning" && requiresReleaseOrProfileSigning(taskLeaf)) {
        dependsOn(verifyReleaseSigning)
    }
}

android {
    namespace = "app.recording.recording"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        val requestedAbi = providers.environmentVariable("RECORDING_ANDROID_ABI").orNull
        val supportedAbis = setOf("armeabi-v7a", "arm64-v8a", "x86_64")
        if (requestedAbi != null && requestedAbi !in supportedAbis) error("Unsupported Recording ABI")
        ndk {
            abiFilters.clear()
            abiFilters.addAll(if (requestedAbi == null) supportedAbis else setOf(requestedAbi))
        }
        applicationId = "app.recording.recording"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Keep only supported app locales to avoid bundling 80+ unused AndroidX/Play Services locales.
        resourceConfigurations += listOf("zh", "zh-rCN", "zh-rTW", "en")
    }

    packaging {
        jniLibs {
            // Compress native .so libraries inside the APK (DEFLATE) to shrink APK size by ~60%+.
            useLegacyPackaging = true
        }
        resources {
            excludes += setOf(
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/LICENSE.txt",
                "META-INF/NOTICE",
                "META-INF/NOTICE.txt",
                "META-INF/*.kotlin_module",
                "DebugProbesKt.bin",
                "kotlin-tooling-metadata.json",
            )
        }
    }

    signingConfigs {
        create("release") {
            if (hasValidReleaseSigning && resolvedStoreFile != null) {
                storeFile = resolvedStoreFile
                storePassword = resolvedStorePassword
                keyAlias = resolvedKeyAlias
                keyPassword = resolvedKeyPassword
            }
        }
    }

    buildTypes {
        getByName("profile") { signingConfig = signingConfigs.getByName("release") }
        release {
            // The keystore stays outside the project. A missing key fails the release build
            // instead of silently signing with the debug key.
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
    // Bundled engines: no Google Play Services installation or model download required.
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    implementation("com.google.mlkit:text-recognition:16.0.1")
    implementation("androidx.exifinterface:exifinterface:1.4.1")
}
