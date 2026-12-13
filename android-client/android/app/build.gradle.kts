plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val flutterTarget = providers.gradleProperty("target").orNull.orEmpty().replace('\\', '/')
val integrationTarget = "/integration_test/" in "/$flutterTarget"
val evaluationFixture = System.getenv("HOMEWORK_PLANNER_EVALUATION_FIXTURE") == "1"
require(integrationTarget == evaluationFixture) {
    "Build integration targets only with HOMEWORK_PLANNER_EVALUATION_FIXTURE=1. Use tool/android_workflow.py for device tests."
}
val isolatedAndroid = System.getenv("HOMEWORK_PLANNER_ISOLATED_ANDROID") == "1" || evaluationFixture
val qrPreview = System.getenv("HOMEWORK_PLANNER_QR_PREVIEW") == "1"
require(!qrPreview || isolatedAndroid) { "USB QR preview requires the isolated Android app." }
val rebuiltTdLibJni = providers.environmentVariable("HOMEWORK_PLANNER_REBUILT_TDLIB_JNI").orNull
if (rebuiltTdLibJni != null) {
    require(isolatedAndroid) { "A rebuilt TDLib can only be used in the isolated Android app." }
    require(file("$rebuiltTdLibJni/arm64-v8a/libtdjson_rebuilt.so").isFile) {
        "The rebuilt ARM64 TDLib library is missing."
    }
}

android {
    namespace = "com.example.homework_planner"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    if (isolatedAndroid) {
        packaging.jniLibs.excludes += setOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
    }
    if (rebuiltTdLibJni != null) {
        sourceSets.getByName("main").jniLibs.srcDir(rebuiltTdLibJni)
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.homework_planner"
        manifestPlaceholders["plannerAppLabel"] = "homework_planner"
        manifestPlaceholders["plannerCleartext"] = (isolatedAndroid &&
            System.getenv("HOMEWORK_PLANNER_ANDROID_TRANSITION") == "1").toString()
        manifestPlaceholders["plannerQrPreviewEnabled"] = qrPreview.toString()
        manifestPlaceholders["plannerAllowBackup"] = (!isolatedAndroid).toString()
        manifestPlaceholders["plannerBackupRules"] =
            if (isolatedAndroid) "@xml/test_no_backup" else "@xml/college_backup_rules"
        manifestPlaceholders["plannerDataRules"] =
            if (isolatedAndroid) "@xml/test_no_data_extraction" else "@xml/college_data_extraction"
        manifestPlaceholders["plannerLaunchCategory"] =
            if (evaluationFixture) "com.example.homework_planner.category.DEVICE_TEST"
            else "android.intent.category.LAUNCHER"
        if (isolatedAndroid) {
            applicationIdSuffix = if (evaluationFixture) ".evaluation_fixture" else ".verification"
            manifestPlaceholders["plannerAppLabel"] =
                if (evaluationFixture) "Homework Planner Evaluation Fixture" else "Homework Planner Test"
            ndk.abiFilters.add("arm64-v8a")
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
