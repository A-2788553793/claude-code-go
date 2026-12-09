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

## Offline first-run runtime

The APK carries `assets/bootstrap/manifest.json`, a gzip-compressed tar stream at `assets/bootstrap/runtime.payload` (neutral suffix keeps AAPT from renaming it), and ABI-specific `libccg_proot.so` / `libccg_loader.so` in jniLibs. Build preparation produces these assets outside the Android host source; no private-repository URL, shell, DSH process or on-device download is needed. Native executables are extracted by Android into nativeLibraryDir (extractNativeLibs and legacy JNI packaging), not executed from filesDir.

MethodChannel: `dev.claudecodego/native`; EventChannel: `dev.claudecodego/events`.

- `runtimeInstallStatus` → `{bootstrap: status}`.
- `installManagedRuntime` starts the foreground install service and immediately returns `{bootstrap: status}`.
- `cancelRuntimeInstall` requests cancellation; the final state follows extraction cleanup.
- `startManagedRuntime({bridgeToken, phoneRpcToken, port:8765, phoneRpcPort:8766})` launches only the installed APK-owned runtime.
- `runtimeStatus` includes running/state/message/rpcPort, healthy, bounded redacted diagnostic, and bootstrap.
- Bootstrap events retain `{type:"bootstrap",payload:status}`; runtime events retain `{type:"runtime",payload:status}`.

Bootstrap states: not_installed/checking/extracting/verifying/ready/cancelled/error. Progress includes phase/message/progress/bytes/totalBytes and optional errorCode/installedVersion/availableBytes, plus archiveBytes/unpackedBytes/requiredBytes. Manifest schemaVersion=1, ABI arm64-v8a or x86_64; archive is a gzip tar of Linux root contents, without a rootfs prefix. SHA-256 and byte size are checked before extraction. PAX/GNU long paths, regular files, directories, sparse files, hardlinks and guest absolute symlinks are supported. Tar traversal, symlink-parent writes, escaping hardlinks, duplicate files and special device/FIFO members are rejected. File mode restoration strips setuid/setgid bits.

Installation uses `filesDir/managed-runtime/staging/<id>`, then atomic version commit and active pointer replacement. Interrupted staging is detected at startup and removed on the next explicit install in a worker, not on the Activity UI thread. Previous versions are retained. Home reuses `filesDir/runtime` at guest /claude-code-go; its workspace subdirectory persists at guest /workspace. Reinstall and upgrades do not erase profiles or workspace.

Runtime starts PRoot from nativeLibraryDir, binds /dev,/proc,/sys, home and workspace, sets PROOT_LOADER and PROOT_TMP_DIR, puts /opt/node/bin first on PATH, and supplies CLAUDE_EXECUTABLE from manifest. Android ConnectivityManager supplies current network/VPN DNS into a separate atomic home/resolv.conf; PRoot binds it over the safely resolved guest /etc/resolv.conf target. Missing Android DNS uses an explicit public fallback and reports networkWarning in runtime status. BRIDGE_TOKEN/PHONE_RPC_TOKEN are environment-only, never argv, persisted native status, logcat, or event values. Repeating a start with the same complete configuration and tokens returns current starting/running status; changing them returns runtime_conflict. The service is non-sticky: no implicit credential/session replay after process death.

Only successful authenticated HTTP `GET /v1/health` with `{ok:true}` sets healthy=true. A spawned process remains starting until then; startup times out after 60 seconds. The service checks port availability before spawning, and failure retains at most eight redacted bounded output lines. Its partial wakelock is capped at one hour. PRoot is launched with `--kill-on-exit` and the service force-stops its PRoot process on destruction; exact descendant termination and OEM background behavior still need physical-device validation.

## Advanced manual configuration

`startRuntime` remains available for existing Android-native nodePath+bridgePath, or existing host rootfsPath+prootPath with guest nodePath/bridgePath. Optional loaderPath and claudePath configure manual PRoot launches. Manual paths never replace the bundled manifest/install path. Optional phoneRpcToken/phoneRpcPort start or reuse exactly the same authenticated RPC instance. See [protocol](../../../docs/protocol.md).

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

Pure JVM tests cover ID/token/port validation, replay/collision/ledger limits, managed environment construction, manifest/schema validation, tar traversal/symlinks/hardlinks/PAX/cancellation/limits, atomic version commits/recovery/data preservation, authenticated health, bounded redaction, and DNS symlink isolation/fallback. The real instrumentation smoke installs actual APK assets, launches packaged PRoot + Node Bridge, verifies Bearer health and wrong-token behavior, checks idempotent/conflicting starts and Activity recreation, runs official CLI --version, then runs the full bundled Node/PTY/Bridge/SDK fixture. Accessibility, privilege grants, OEM restrictions and full device execution remain separate validation items.

Prepare the ABI-matched payload and JNI libraries, then run on an API35 x86_64 emulator:

```sh
./gradlew :app:connectedDebugAndroidTest -Ptarget-platform=android-x64 \
  -Pandroid.testInstrumentationRunnerArguments.class=dev.claudecodego.ManagedRuntimeSmokeTest \
  -Pandroid.testInstrumentationRunnerArguments.expectedAbi=x86_64 \
  -Pandroid.testInstrumentationRunnerArguments.installTimeoutMs=900000
```

The method is installsBundledAssetsRunsNodeBridgeAndOfficialCli. Optional arguments: bridgePort (8765), phoneRpcPort (8766), runtimeSmokePort (18765). There are no mock fallbacks or skipped payload assertions; missing assets/native executables cause test failure.

API references: [Shizuku](https://github.com/RikkaApps/Shizuku-API), [libsu](https://github.com/topjohnwu/libsu), [Android screenshots](https://developer.android.com/reference/android/accessibilityservice/AccessibilityService#takeScreenshot(int,java.util.concurrent.Executor,android.accessibilityservice.AccessibilityService.TakeScreenshotCallback)).
