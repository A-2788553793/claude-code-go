# Claude Code Go · Flutter client

Independent Flutter app, not a DSH plugin. Dart 3.9+ / Flutter 3.35+.

## Run and validate

	dart format lib test tool
	PUB_HOSTED_URL=https://pub.flutter-io.cn flutter pub get
	flutter analyze --no-pub
	flutter test --no-pub --concurrency=1
	flutter build apk --debug --no-pub --target-platform android-arm64

The Android project is in the adjacent android directory. Android SDK and Java 17 are required for APK builds. A successful compile does not demonstrate native permissions, root, Shizuku, screen capture, PRoot, or relay compatibility on a device.

## Connection

The app starts disconnected and never sends a prompt automatically. Open Settings, set the authenticated Bridge URL and Bridge token, optionally enter an Anthropic-compatible relay base URL / credential / model, then Save & connect. An empty relay credential keeps the bridge's existing configuration. All HTTP and WebSocket credentials use Authorization headers, not URL query parameters.

Create a Desktop session for structured chat, tools and per-request approvals, or a CLI session for a real xterm PTY. Switching mode asks the bridge to release the previous executor. Network reconnect replays events after each session's cursor and de-duplicates sequence numbers. Messages, terminal input, native operations and approval actions are never automatically resent.

Profiles store public preferences with shared_preferences and secrets with flutter_secure_storage. The phone RPC token is distinct from the bridge and relay credentials. Settings generates a missing phone token; save it before starting a local runtime. Start phone RPC + runtime starts the native loopback RPC first and passes the same token to the runtime environment. Existing runtime paths are required; there is no hidden download or fake runtime fallback.

## Source map

- [Controller](lib/workspace_controller.dart): explicit lifecycle, reconnect, mutation handling.
- [Reducer](lib/event_reducer.dart): pure replay, stream assembly and permission lifetime.
- [Bridge client](lib/bridge_client.dart): typed REST and authenticated WebSockets.
- [Native gateway](lib/native_gateway.dart): protocol MethodChannel / EventChannel adapter.
- [Workspace UI](lib/ui/workspace_screen.dart): phone drawer and tablet sidebar.
- [Terminal](lib/ui/terminal_pane.dart): xterm, resize, control keyboard, no input replay.
- [Settings](lib/ui/settings_screen.dart): secure profiles and native capability controls.

## Tests and preview

The test suites inject in-memory profiles, fake native channels, MockClient and socket streams; they need no platform plugins or relay credentials. A standalone pure-Dart smoke check is also available:

	dart tool/reducer_check.dart

Optional clearly labelled synthetic design capture (not production data):

	GO_FLUTTER_ROOT=/path/to/flutter flutter test --no-pub tool/preview_test.dart

This writes `test/artifacts/mobile-preview.png`, loading readable fonts from the existing SDK. The preview fixture is test-only; the production app has no sample messages and accurately shows its disconnected state.

## Validation recorded

Validated with Flutter 3.50.2 stable / Dart 3.14.2 on Linux ARM64: dependency resolution succeeded (89 packages), all Dart files formatted, `flutter analyze --no-pub` reported no issues, and `flutter test --no-pub --concurrency=1` passed all 22 tests. Coverage includes reducers, replay de-duplication, header-only WebSocket auth, no mutation retries, late/lost HTTP acknowledgements, native call ordering, disconnected phone settings (390 × 844), and tablet chat (1280 × 900). The Material import has a local deprecation suppression solely to retain the declared Flutter 3.35 compatibility; minimum-version compilation has not been exercised. This records source/static/widget validation only, not an APK/device/real-relay run.
