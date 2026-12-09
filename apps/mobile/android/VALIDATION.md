# Native validation record

Date: 2026-12-10 (Asia/Shanghai).

- Final native source-only compile: **passed**, exit 0, `NATIVE_KOTLIN_COMPILE_OK`.
- Compiler: Kotlin 2.1.0, JVM target 17; host OpenJDK 21.
- Classpath: Android 14 API from `/opt/android-all-14.jar`, real Flutter embedding for engine `243fd893673d44defeb76ee3f6d310a5f386b419`, Shizuku 13.1.5, libsu 6.0.0, AndroidX lifecycle/annotations.
- Binder source: generated from the checked-in AIDL using the installed `aidl`, then compiled with `javac`.
- Sole generated-resource stand-in: `R.drawable.ic_launcher=1`. No business API or service was replaced with a test stand-in.
- JVM tests: **9 passed**, `RpcPolicyTest` (5) and `RuntimeConfigTest` (4). Final run: `OK (9 tests)`, exit 0.
- XML and whitespace/control-character static validation: **26 files passed**, 12 main Kotlin sources.
- Gradle 9.5.0 wrapper checksum: **passed**; `497c8c2a7e5031f6aa847f88104aa80a93532ec32ee17bdb8d1d2f67a194a9c7`.

Configured app build toolchain is Flutter 3.50.2 / AGP 9.3.1 / Kotlin 2.4.20 / Gradle 9.5.0, with the Flutter template compatibility flags. This configuration has **not** been validated by a complete local APK build; source-only compilation with Kotlin 2.1.0 is a separate check. Local resource merge, AGP tasks, packaging and device execution remain unvalidated.

CI should run from `apps/mobile`: `flutter build apk --debug`; then from `apps/mobile/android`: `./gradlew :app:testDebugUnitTest --no-daemon`.

Temporary compiler/dependency JARs and generated class files were confined to `apps/mobile/android/.validation/`, excluded by the Android `.gitignore`, and removed after validation. The official `gradle/wrapper/gradle-wrapper.jar` is an intentional source distribution build asset.
