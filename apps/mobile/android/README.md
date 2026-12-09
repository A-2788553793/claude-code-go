# Android host

Standalone package `dev.claudecodego`. This tree owns only the Android host; Dart and Node live outside it. No DSH runtime or plugin integration is used.

## Build

- JDK 17+, Flutter stable, Android platform 36+, and Flutter-selected NDK.
- Flutter 3.50.2 template: AGP 9.3.1, Kotlin 2.4.20, Gradle 9.5.0; minSdk 26, targetSdk 35, compileSdk at least 36. Like the current Flutter template, android.newDsl=false and android.builtInKotlin=false retain the external Kotlin plugin. This Gradle combination is configured, not locally APK-validated.
- [Gradle wrapper](gradlew) and the official wrapper JAR are included. The [bootstrap script](bootstrap-wrapper.sh) restores the same JAR and verifies its pinned SHA-256.
- Put `flutter.sdk=/absolute/flutter` and `sdk.dir=/absolute/android-sdk` in local.properties, or set FLUTTER_ROOT and ANDROID_HOME.

From apps/mobile:

```sh
flutter pub get
flutter build apk --debug
cd android
./gradlew :app:testDebugUnitTest
```

Release signing is intentionally not replaced with a debug key. Configure a release keystore in your distribution environment.

## Runtime configuration

Call startPhoneRpc with a separately generated 16+ character token, then startRuntime. MethodChannel is `dev.claudecodego/native` and EventChannel is `dev.claudecodego/events`, as described in [protocol](../../../docs/protocol.md).

Native execution mode needs an existing Android-compatible executable nodePath and existing host bridgePath. Linux/PRoot mode needs existing host rootfsPath and prootPath; nodePath (default /usr/bin/node) and bridgePath are **absolute guest paths inside that rootfs**. No rootfs, PRoot binary, Node binary, installer, or downloader is bundled. Android executable/SELinux restrictions still apply to configured binaries.

The PRoot launch binds /dev, /proc, /sys and this application's private runtime home at /claude-code-go, and inherits the environment. BRIDGE_TOKEN, BRIDGE_PORT, BRIDGE_STATE_DIR, CLAUDE_CONFIG_DIR, PHONE_RPC_TOKEN and PHONE_RPC_URL are injected using ProcessBuilder environment, never command arguments. Optional phoneRpcToken/phoneRpcPort on startRuntime are validated against an already running RPC instance or start that instance. Omit them to inherit the existing instance. Tokens are not persisted by Kotlin or emitted in events.

The foreground service is explicitly user-started, non-sticky, and uses a notification with Stop. Process started is distinct from Bridge health: the UI must check the Bridge health endpoint. Child output is drained and discarded to avoid recording credentials. The wakelock is scoped to the child and capped at one hour; later Android suspension is possible. Stop destroys the immediate child; PRoot descendants, OEM background policy, and full process-tree shutdown require device validation.

## Phone executor

- Native HTTP binds only 127.0.0.1:8766 by default. A 16-512 character bearer token is mandatory.
- Only POST /rpc HTTP/1.1 and JSON with Content-Length are accepted. No chunking, browser Origin, duplicate headers, or arbitrary intent extras.
- 16 KiB headers; 256 KiB request body; 2 MiB response; 4 HTTP workers and 12 queued connections. Socket reads have deadlines.
- Task/call IDs: 1-128 ASCII letters, digits, hyphen, underscore. Reusing a pair with a different canonical method/payload returns call_collision.
- Concurrent duplicates share one cached result. At most 512 calls/32 MiB per **process-lifetime** ledger. No executed entry is evicted; full ledger returns ledger_full. The ledger is not crash-persistent. After process loss, an interrupted response, or a channel change, inspect device state instead of replaying an action.
- Element IDs expire on accessibility events/new snapshots; text from password nodes is omitted. Element click, gesture, input, key and launcher intents report submitted/performed, **not business completion**.
- Screenshot uses Android 11+ AccessibilityService API, downsizes to at most 1280 pixels on the long side, returns PNG base64. Protected windows/OEM failures are returned as explicit errors. MediaProjection on Android 8-10 and custom keyboard input are deferred.
- App listing includes only visible launcher apps. Arbitrary extras, deep links, payment/SMS parameters are not accepted by phone_open_app.

## Privileged channels

[Shizuku UserService](app/src/main/kotlin/dev/claudecodego/privileged/ShizukuShellService.kt) uses real Shizuku 13.1.5 API and generated AIDL, not reflection placeholders. User permission and a connected shell/root UID are required. [RootPhoneService](app/src/main/kotlin/dev/claudecodego/privileged/RootPhoneService.kt) uses libsu 6.0.0 RootService; requestRoot({enabled:false}) independently disconnects it. Root does not change UI mode or make the Bridge process privileged.

Every privileged Binder invocation checks the app UID. Commands are accepted only via explicit root/shizuku phone_shell channel with a live granted service. Commands are bounded to 16 KiB, 100-60000 ms, and 32 KiB per stdout/stderr, with one command in flight. Binder loss reports outcome_unknown. The immediate child is terminated on timeout; descendant process cleanup is **not guaranteed**, and the result explicitly returns descendantCleanupGuaranteed:false. No chroot, kernel helpers, package installer UI, or privilege persistence is implemented.

## Validation status

On 2026-12-10 all native Kotlin sources compiled with Kotlin 2.1.0/JVM17 against real Android 14 API JAR, Flutter engine 243fd893673d44defeb76ee3f6d310a5f386b419 embedding, Shizuku 13.1.5, libsu 6.0.0, and AIDL generated by the installed aidl compiler. Only generated Android R drawable constants were substituted for this source-only compile. This was **not** an APK build, resource merge, lint run, or device execution. Host has no configured complete Android SDK.

Pure JVM tests cover ID/token/port validation, canonical request hashing, replay/collision/concurrency/ledger-cap behavior, runtime absence, native and PRoot command construction, and guest-path validation. Accessibility, screenshots, Binder privilege grants, foreground lifecycle, OEM restrictions, Node/PRoot ABI and full APK packaging still need instrumented/device validation.

API references: [Shizuku](https://github.com/RikkaApps/Shizuku-API), [libsu](https://github.com/topjohnwu/libsu), [Android screenshots](https://developer.android.com/reference/android/accessibilityservice/AccessibilityService#takeScreenshot(int,java.util.concurrent.Executor,android.accessibilityservice.AccessibilityService.TakeScreenshotCallback)).
