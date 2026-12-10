# Native validation record

Date: 2026-12-10 (Asia/Shanghai).

## 0.2.0 standalone runtime

- ARM64 APK compilation, embedded-runtime asset/SHA256 verification, fixed project signing and **32/32 Gradle JVM tests** passed in [CI 48412913341](https://github.com/A-2788553793/claude-code-go/actions/runs/48412913341). That workflow overall failed its emulator startup preflight and is not end-to-end acceptance.
- [CI 48473466364](https://github.com/A-2788553793/claude-code-go/actions/runs/48473466364) passed offline installation/retry/reinstall, workspace preservation, authenticated Bridge health, RPC rejection, Activity recreation and the official CLI version check, then failed because stopping PRoot left Bridge alive. The pinned PRoot ignores SIGTERM; the reproducible native build now routes SIGTERM through its existing tracee cleanup, with idempotence/source-drift regressions.
- [CI 48476816570](https://github.com/A-2788553793/claude-code-go/actions/runs/48476816570), commit `0d2bc56`, passed actual service shutdown and immediate same-port RPC restart, then failed with HTTP500 while saving the SDK fixture profile. The same extracted ARM64 APK payload passed the whole Linux-host fixture; that is not Android acceptance.
- [CI 48480242777](https://github.com/A-2788553793/claude-code-go/actions/runs/48480242777), commit `928c849`, isolated the failure to `rename=ENOSYS`; `chmod=OK`. The workflow failed and is not acceptance.
- [Candidate CI 48486262932](https://github.com/A-2788553793/claude-code-go/actions/runs/48486262932), commit `4bcf436`, reuses the pinned renameat fallback only for a legacy rename ENOSYS result. Seven actual rename checks run in the bound workspace before Bridge startup. Host checks, source patch regressions and a compiled C guard contract passed; final Android acceptance is pending.
- The instrumentation uses actual bundled APK assets, PRoot/Node/Claude/PTY/Bridge/SDK, not MethodChannel mocks; its model endpoint is synthetic loopback SSE. This is distinct from real model credentials or physical ARM64/OEM/phone-permission acceptance.
- Current consolidated results: [validation record](../../../docs/validation.md).

## 0.1.0 historical host-only checks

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
