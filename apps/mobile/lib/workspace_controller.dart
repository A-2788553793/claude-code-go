import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'bridge_client.dart';
import 'bridge_errors.dart';
import 'event_reducer.dart';
import 'localization.dart';
import 'model_catalog.dart';
import 'models.dart';
import 'native_gateway.dart';
import 'storage.dart';
import 'runtime_bootstrap.dart';

enum BridgeConnection { disconnected, connecting, connected, reconnecting }

class _ManagedCancelled implements Exception {
  const _ManagedCancelled();
}

typedef BridgeFactory = BridgeClient Function(ConnectionProfile profile);
typedef ModelCatalogFactory = ModelCatalog Function();

class WorkspaceController extends ChangeNotifier {
  WorkspaceController({
    required this.store,
    required this.native,
    BridgeFactory? bridgeFactory,
    ModelCatalogFactory? modelCatalogFactory,
    LanguageStore? languageStore,
    this.managedStartupTimeout = const Duration(seconds: 60),
    this.managedInstallTimeout = const Duration(minutes: 20),
    this.managedPollInterval = const Duration(milliseconds: 500),
  }) : languageStore = languageStore ?? DeviceLanguageStore(),
       _bridgeFactory = bridgeFactory ?? BridgeClient.new,
       _modelCatalogFactory = modelCatalogFactory ?? ModelCatalog.new;
  final LanguageStore languageStore;
  final Duration managedStartupTimeout,
      managedInstallTimeout,
      managedPollInterval;
  RuntimeBootstrap bootstrap = const RuntimeBootstrap({});
  bool managedBusy = false, cancellingInstall = false;
  bool _installCancelled = false;
  int _managedGeneration = 0;
  String? managedDiagnostic;
  bool get managedStarting => managedBusy && !bootstrap.installing;
  bool get needsLocalSetup =>
      profile.managedRuntime ||
      (profile.bridgeToken.isEmpty &&
          const [
            '127.0.0.1',
            'localhost',
            '::1',
          ].contains(Uri.tryParse(profile.bridgeUrl)?.host));
  String _languageCode = 'zh', _persistedLanguageCode = 'zh';
  int _languageGeneration = 0;
  Future<void> _languageWrites = Future<void>.value();
  String get languageCode => _languageCode;

  /// Change only presentation; do not reconnect or replace the current workspace.
  Future<void> setLanguage(String code) async {
    if (code != 'zh' && code != 'en') {
      throw ArgumentError.value(code, 'code', 'Supported languages: zh, en');
    }
    if (_disposed || code == _languageCode) return;
    final generation = ++_languageGeneration;
    _languageCode = code;
    _notify();
    // Serialize writes so rapid selections are also durable in selection order.
    final write = _languageWrites.then((_) async {
      await languageStore.save(code);
      _persistedLanguageCode = code;
    });
    _languageWrites = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    try {
      await write;
    } catch (_) {
      if (!_disposed && generation == _languageGeneration) {
        _languageCode = _persistedLanguageCode;
        error = 'Language preference could not be saved. Please try again.';
        _notify();
      }
    }
  }

  final ProfileStore store;
  final NativeGateway native;
  final BridgeFactory _bridgeFactory;
  final ModelCatalogFactory _modelCatalogFactory;
  final _uuid = const Uuid();
  bool initialized = false, busy = false, sending = false, _disposed = false;
  String? selectedSessionId;
  String? _error;

  /// Input the Bridge rejected (VALIDATION_ERROR `field`) for [error].
  String? errorField;

  /// English template (or sanitized raw text) of the current error; render
  /// it with [localizedError].
  String? get error => _error;
  set error(String? value) {
    _error = value;
    errorField = null;
  }

  /// [error] in [languageCode], naming the invalid field when known.
  String? localizedError(String languageCode) {
    final value = _error;
    if (value == null) return null;
    return errorField == null
        ? translate(languageCode, value)
        : localizeBridgeError(
            languageCode,
            message: value,
            code: 'VALIDATION_ERROR',
            field: errorField,
          );
  }

  /// Records [cause], mapping Bridge error codes to localized templates.
  void _fail(Object cause) {
    if (cause is BridgeException &&
        bridgeErrorTemplates.containsKey(cause.code)) {
      error = bridgeErrorTemplates[cause.code];
      if (cause.code == 'VALIDATION_ERROR') errorField = cause.field;
    } else {
      error = _sanitize(cause);
    }
  }

  BridgeConnection connection = BridgeConnection.disconnected;
  List<ConnectionProfile> profiles = [];
  late ConnectionProfile profile;
  List<GoSession> sessions = [];
  final Map<String, SessionTimeline> _timelines = {};
  JsonMap capabilities = {}, runtime = {}, health = {};
  BridgeClient? _client;
  BridgeSocket? _events;
  StreamSubscription<Object?>? _eventSubscription;
  StreamSubscription<JsonMap>? _nativeSubscription;
  Timer? _reconnect;
  int _generation = 0, _attempt = 0;
  bool get connected => connection == BridgeConnection.connected;
  GoSession? get session {
    for (final item in sessions) {
      if (item.id == selectedSessionId) return item;
    }
    return null;
  }

  SessionTimeline? get timeline =>
      selectedSessionId == null ? null : _timeline(selectedSessionId!);
  SessionTimeline _timeline(String id) =>
      _timelines.putIfAbsent(id, () => SessionTimeline(id));
  BridgeClient? get client => _client;
  String get executionStatus =>
      timeline?.status == 'running' ? 'running' : session?.status ?? 'idle';

  Future<void> initialize() async {
    try {
      final saved = await languageStore.load();
      _languageCode = saved == 'en' ? 'en' : 'zh';
    } catch (_) {
      // A damaged/missing locale preference must not block secure profile loading.
      _languageCode = 'zh';
    }
    _persistedLanguageCode = _languageCode;
    try {
      final selected = await store.selectedId();
      profiles = await store.load();
      if (profiles.isEmpty) profiles = [ConnectionProfile(id: _uuid.v4())];
      // One built-in runtime per installation: managed profiles share tokens.
      profiles = withInstallTokens(profiles, installTokens(profiles, selected));
      profile = profiles.firstWhere(
        (p) => p.id == selected,
        orElse: () => profiles.first,
      );
    } catch (_) {
      // Do not leak a plugin exception, since storage errors can contain key aliases.
      error =
          'Secure profile storage could not be read. New changes will be saved only after storage succeeds.';
      profiles = [ConnectionProfile(id: _uuid.v4())];
      profile = profiles.first;
    }
    initialized = true;
    _notify();
    _nativeSubscription = native.events.listen(
      _nativeEvent,
      onError: (Object _) {},
    );
    await refreshNative();
    // Only explicitly enabled managed profiles resume automatically. Remote and
    // legacy manual profiles still perform no implicit external connection.
    if (profile.managedRuntime && profile.autoStartRuntime) {
      await startManagedRuntime();
    }
  }

  Future<void> refreshNative() async {
    try {
      capabilities = await native.invoke('capabilities');
      _nativeSnapshot(await native.invoke('runtimeStatus'));
      _nativeSnapshot(await native.invoke('runtimeInstallStatus'));
    } catch (_) {
      capabilities = {'platform': 'unavailable'};
      runtime = {
        'running': false,
        'message': 'Android native bridge is not available on this platform.',
      };
    }
    _notify();
  }

  void _nativeEvent(JsonMap event) {
    final payload = objectMap(event['payload']);
    switch (event['type']) {
      case 'output_error':
        error = 'Could not export a file. Check storage space and permissions.';
      case 'bootstrap':
        bootstrap = RuntimeBootstrap(payload);
      case 'runtime':
        _nativeSnapshot(payload);
      default:
        return;
    }
    _notify();
  }

  void _nativeSnapshot(JsonMap snapshot) {
    if (snapshot['bootstrap'] is Map) {
      bootstrap = RuntimeBootstrap(objectMap(snapshot['bootstrap']));
    }
    final state = Map<String, dynamic>.of(snapshot)..remove('bootstrap');
    if (state.isNotEmpty) {
      if (state['running'] == false ||
          state['state'] == 'exited' ||
          state['state'] == 'error') {
        state['healthy'] = false;
        if (profile.managedRuntime && connected) unawaited(disconnect());
      }
      runtime = {...runtime, ...state};
    }
    _notify();
  }

  Future<void> setAutoStartRuntime(bool enabled) async {
    if (managedBusy || !profile.managedRuntime) return;
    await _guard(() async {
      await _persistManagedProfile(profile.copyWith(autoStartRuntime: enabled));
    });
  }

  Future<void> _persistManagedProfile(ConnectionProfile next) async {
    final updated = withInstallTokens(
      [
        for (final p in profiles)
          if (p.id == next.id) next else p,
      ],
      next.managedRuntime
          ? (bridge: next.bridgeToken, phone: next.phoneToken)
          : installTokens(profiles),
    );
    next = updated.firstWhere((p) => p.id == next.id);
    await store.save(updated, next.id);
    profiles = updated;
    profile = next;
    _notify();
  }

  String _newRuntimeToken() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> installAndStartManagedRuntime() => _runManaged(install: true);
  Future<void> startManagedRuntime() => _runManaged(install: false);

  Future<void> cancelRuntimeInstall() async {
    if (!managedBusy || !bootstrap.installing || cancellingInstall) return;
    cancellingInstall = true;
    _installCancelled = true;
    _notify();
    try {
      _nativeSnapshot(await native.invoke('cancelRuntimeInstall'));
    } catch (e) {
      error =
          'Installation cancellation failed. Check runtime status and retry.';
      managedDiagnostic = _sanitize(e);
    } finally {
      cancellingInstall = false;
      _notify();
    }
  }

  void _checkManaged(int generation) {
    if (_disposed || generation != _managedGeneration || _installCancelled) {
      throw const _ManagedCancelled();
    }
  }

  Future<void> _waitForInstallation(int generation) async {
    final clock = Stopwatch()..start();
    while (true) {
      _checkManaged(generation);
      if (bootstrap.ready) return;
      if (bootstrap.state == 'cancelled') throw const _ManagedCancelled();
      if (bootstrap.state == 'error') {
        throw const BridgeException(
          'Runtime installation failed. Retry installation.',
        );
      }
      if (clock.elapsed >= managedInstallTimeout) {
        throw const BridgeException(
          'Runtime installation timed out. Retry installation.',
        );
      }
      await Future<void>.delayed(managedPollInterval);
      _checkManaged(generation);
      _nativeSnapshot(await native.invoke('runtimeInstallStatus'));
    }
  }

  Future<void> _waitForHealthy(int generation) async {
    final clock = Stopwatch()..start();
    while (true) {
      _checkManaged(generation);
      if (runtime['healthy'] == true) return;
      if (runtime['state'] == 'error' || runtime['state'] == 'exited') {
        throw const BridgeException(
          'Runtime stopped before becoming ready. Retry startup.',
        );
      }
      if (clock.elapsed >= managedStartupTimeout) {
        throw const BridgeException(
          'Runtime startup timed out. Check free storage and runtime diagnostics, then retry.',
        );
      }
      await Future<void>.delayed(managedPollInterval);
      _checkManaged(generation);
      _nativeSnapshot(await native.invoke('runtimeStatus'));
    }
  }

  Future<void> _runManaged({required bool install}) async {
    if (managedBusy || busy || _disposed) return;
    final generation = ++_managedGeneration;
    managedBusy = true;
    _installCancelled = false;
    error = null;
    managedDiagnostic = null;
    _notify();
    try {
      await _requestNotificationPermission();
      _checkManaged(generation);
      _nativeSnapshot(await native.invoke('runtimeInstallStatus'));
      _checkManaged(generation);
      if (!bootstrap.ready) {
        if (!install) {
          throw const BridgeException(
            'The built-in runtime is not installed. Select Install and start.',
          );
        }
        _nativeSnapshot(await native.invoke('installManagedRuntime'));
        await _waitForInstallation(generation);
      }
      _checkManaged(generation);
      // The runtime may already run with another managed profile's tokens.
      final shared = installTokens(profiles, profile.id);
      final bridgeToken = shared.bridge.isNotEmpty
          ? shared.bridge
          : profile.bridgeToken.isEmpty
          ? _newRuntimeToken()
          : profile.bridgeToken;
      var phoneToken = shared.bridge.isNotEmpty
          ? shared.phone
          : profile.phoneToken;
      if (phoneToken.isEmpty) {
        do {
          phoneToken = _newRuntimeToken();
        } while (phoneToken == bridgeToken);
      }
      await _persistManagedProfile(
        profile.copyWith(
          managedRuntime: true,
          autoStartRuntime: profile.managedRuntime
              ? profile.autoStartRuntime
              : true,
          bridgeUrl: 'http://127.0.0.1:8765',
          bridgeToken: bridgeToken,
          phoneToken: phoneToken,
        ),
      );
      _checkManaged(generation);
      _nativeSnapshot(await native.invoke('runtimeStatus'));
      _checkManaged(generation);
      if (runtime['running'] != true && runtime['state'] != 'starting') {
        _nativeSnapshot(
          await native.invoke('startManagedRuntime', {
            'bridgeToken': profile.bridgeToken,
            'phoneRpcToken': profile.phoneToken,
            'port': 8765,
            'phoneRpcPort': 8766,
          }),
        );
      }
      await _waitForHealthy(generation);
      _checkManaged(generation);
      // Native health requires authenticated HTTP; connect independently verifies
      // /v1/health again before configuring the model or creating a socket.
      await connect();
    } on _ManagedCancelled {
      // Cancel does not generate credentials or turn on automatic startup.
    } catch (e) {
      if (!_disposed && generation == _managedGeneration) {
        error = e is BridgeException
            ? e.message
            : 'Runtime setup failed. Open diagnostics and retry.';
        final detail = [
          bootstrap.errorCode,
          bootstrap.message,
          runtime['message'],
          _sanitize(e),
        ].where((v) => v != null && v.toString().isNotEmpty).join('\n');
        managedDiagnostic = _sanitize(detail);
      }
    } finally {
      if (!_disposed && generation == _managedGeneration) {
        managedBusy = false;
        _notify();
      }
    }
  }

  /// Android 13+ hides the foreground-service notification (with its Stop and
  /// Cancel actions) until POST_NOTIFICATIONS is granted. Denial is fine.
  Future<void> _requestNotificationPermission() async {
    if (capabilities['platform'] == 'unavailable') return;
    try {
      await native.invoke('requestNotificationPermission');
    } catch (_) {
      // Older hosts or other platforms do not implement it.
    }
  }

  Future<void> nativeAction(String method, [JsonMap? arguments]) async {
    await _guard(() async {
      final result = await native.invoke(method, arguments);
      _nativeSnapshot(result);
      await refreshNative();
    });
  }

  Future<void> startLocalRuntime() async {
    if (profile.managedRuntime) return startManagedRuntime();
    await _startManualRuntime();
  }

  Future<void> _startManualRuntime() async => _guard(() async {
    if (profile.bridgeToken.isEmpty || profile.phoneToken.isEmpty) {
      throw const BridgeException(
        'Save bridge and phone RPC tokens before starting.',
      );
    }
    final host = Uri.parse(profile.bridgeUrl).host;
    if (!['127.0.0.1', 'localhost', '::1'].contains(host)) {
      throw const BridgeException(
        'Local runtime requires a loopback bridge URL. Use Connect for a remote bridge.',
      );
    }
    await native.invoke('startPhoneRpc', {
      'token': profile.phoneToken,
      'port': 8766,
    });
    runtime = await native.invoke('startRuntime', profile.runtimeConfig());
    await refreshNative();
  });

  Future<void> saveProfile(ConnectionProfile value) async {
    if (managedBusy) throw StateError('Wait for runtime setup to finish.');
    final shared = installTokens(profiles, value.id);
    if (value.managedRuntime &&
        value.bridgeToken.isEmpty &&
        shared.bridge.isNotEmpty) {
      value = value.copyWith(
        bridgeToken: shared.bridge,
        phoneToken: shared.phone,
      );
    }
    final next = withInstallTokens(
      [
        for (final p in profiles)
          if (p.id != value.id) p,
        value,
      ],
      value.managedRuntime && value.bridgeToken.isNotEmpty
          ? (bridge: value.bridgeToken, phone: value.phoneToken)
          : shared,
    );
    await store.save(next, value.id);
    await disconnect();
    profiles = next;
    value = next.last;
    profile = value;
    _timelines.clear();
    sessions = [];
    selectedSessionId = null;
    _notify();
  }

  /// Saves only the model connection of the current profile (onboarding
  /// step 2). Allowed while the runtime installs: the managed start-up
  /// connects with these settings when it finishes.
  Future<void> saveModelConnection(ConnectionProfile edited) async {
    final next = profile.copyWith(
      baseUrl: edited.baseUrl,
      protocol: edited.protocol,
      authType: edited.authType,
      credential: edited.credential,
      model: edited.model,
      smallModel: edited.smallModel,
      models: edited.models,
    );
    final updated = [
      for (final p in profiles)
        if (p.id == next.id) next else p,
    ];
    if (!updated.any((p) => p.id == next.id)) updated.add(next);
    await store.save(updated, next.id);
    profiles = updated;
    profile = next;
    _notify();
    if (managedBusy || _disposed) return;
    if (connected ||
        !needsLocalSetup ||
        (profile.managedRuntime && runtime['healthy'] == true)) {
      await connect();
    }
  }

  Future<void> selectProfile(ConnectionProfile value) async {
    if (managedBusy) return;
    await store.save(profiles, value.id);
    await disconnect();
    profile = value;
    sessions = [];
    selectedSessionId = null;
    _timelines.clear();
    _notify();
  }

  Future<void> connect() async {
    if (profile.managedRuntime && runtime['healthy'] != true) {
      if (!managedBusy) await startManagedRuntime();
      return;
    }
    await disconnect();
    final generation = ++_generation;
    connection = BridgeConnection.connecting;
    error = null;
    final client = _bridgeFactory(profile);
    _client = client;
    _notify();
    try {
      health = await client.health();
      if (generation != _generation) return;
      if (health['ok'] != true) {
        throw const BridgeException('Bridge is not ready.');
      }
      // A blank credential leaves an externally configured bridge unchanged.
      if (profile.credential.isNotEmpty) await client.configure();
      if (generation != _generation) return;
      final next = await client.sessions();
      if (generation != _generation) return;
      sessions = next;
      connection = BridgeConnection.connected;
      _attempt = 0;
      _notify();
      if (sessions.isNotEmpty) await selectSession(sessions.first.id);
    } catch (e) {
      if (generation != _generation) return;
      connection = BridgeConnection.disconnected;
      _fail(e);
      _notify();
    }
  }

  Future<void> disconnect() async {
    ++_generation;
    _reconnect?.cancel();
    _reconnect = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await _events?.close();
    _events = null;
    _client?.dispose();
    _client = null;
    connection = BridgeConnection.disconnected;
    _notify();
  }

  Future<void> refreshSessions() async {
    await _guard(() async {
      final client = _client;
      if (client == null) return;
      sessions = await client.sessions();
    });
  }

  Future<void> selectSession(String id) async {
    if (_client == null) return;
    final generation = ++_generation;
    _reconnect?.cancel();
    await _eventSubscription?.cancel();
    await _events?.close();
    selectedSessionId = id;
    _timeline(id);
    _notify();
    await _attachEvents(id, generation);
  }

  Future<void> _attachEvents(String id, int generation) async {
    final client = _client;
    if (client == null || generation != _generation || _disposed) return;
    try {
      final data = await client.events(id, _timeline(id).lastSeq);
      if (generation != _generation) return;
      if (data['truncated'] == true) _timeline(id).historyGap();
      for (final raw in data['events'] as List? ?? []) {
        _apply(BridgeEvent.fromJson(objectMap(raw)));
      }
      final socket = client.eventSocket(id, _timeline(id).lastSeq);
      _events = socket;
      _eventSubscription = socket.stream.listen(
        (raw) {
          if (generation != _generation || _disposed) return;
          try {
            _apply(decodeEvent(raw));
          } catch (_) {
            error = 'An invalid bridge event was ignored.';
            _notify();
          }
        },
        onError: (Object e) => _scheduleReconnect(id, generation, e),
        onDone: () => _scheduleReconnect(
          id,
          generation,
          const BridgeException('Event stream disconnected.'),
        ),
      );
      await socket.ready;
      if (generation != _generation) {
        await socket.close();
        return;
      }
      _attempt = 0;
      connection = BridgeConnection.connected;
      error = null;
      _notify();
    } catch (e) {
      _scheduleReconnect(id, generation, e);
    }
  }

  void _scheduleReconnect(String id, int generation, Object cause) {
    if (generation != _generation ||
        _client == null ||
        _disposed ||
        _reconnect?.isActive == true) {
      return;
    }
    connection = BridgeConnection.reconnecting;
    _fail(cause);
    final seconds = min(20, 1 << min(_attempt++, 4));
    _reconnect = Timer(Duration(seconds: seconds), () async {
      await _eventSubscription?.cancel();
      await _events?.close();
      if (generation == _generation) await _attachEvents(id, generation);
    });
    _notify();
  }

  final _unsupportedAuto = <String>{};
  String get _providerKey =>
      '${profile.id}/${profile.protocol}/${profile.baseUrl}';
  bool get autoUnavailable => _unsupportedAuto.contains(_providerKey);

  void _apply(BridgeEvent event) {
    if (event.sessionId != selectedSessionId) return;
    if (!_timeline(event.sessionId).apply(event)) return;
    if (event.type == 'permission_mode' &&
        event.payload['unavailable'] == 'auto') {
      _unsupportedAuto.add(_providerKey);
    }
    if (profile.managedRuntime && event.type == 'generated_files') {
      unawaited(
        native.invoke('syncOutput').catchError((_) => <String, dynamic>{}),
      );
    }
    if (event.type == 'session_updated') {
      final updated = GoSession.fromJson(objectMap(event.payload['session']));
      sessions = [
        for (final s in sessions)
          if (s.id == updated.id) updated else s,
      ];
    } else if (event.type == 'status' ||
        event.type == 'result' ||
        event.type == 'error') {
      final status = _timeline(event.sessionId).status;
      sessions = [
        for (final s in sessions)
          if (s.id == event.sessionId) s.withStatus(status) else s,
      ];
    }
    _notify();
  }

  /// A blank [title] lets the Bridge title the session from the first message.
  Future<void> createSession(String title, String cwd, SessionMode mode) async {
    await _guard(() async {
      final client = _client;
      if (client == null || !connected) {
        throw const BridgeException('Connect to your bridge first.');
      }
      final created = await client.createSession(title, cwd, mode);
      if (_client != client || _disposed) return;
      sessions = [created, ...sessions];
      await selectSession(created.id);
    });
  }

  Future<void> renameSession(String id, String title) async {
    if (title.trim().isEmpty) return;
    await _guard(() async {
      final client = _client;
      if (client == null) {
        throw const BridgeException('Connect to your bridge first.');
      }
      final updated = await client.renameSession(id, title);
      if (_client != client || _disposed) return;
      sessions = [
        for (final s in sessions)
          if (s.id == updated.id) updated else s,
      ];
    });
  }

  /// Deletes the session and its history; the Bridge stops its executor first.
  Future<void> deleteSession(String id) async {
    await _guard(() async {
      final client = _client;
      if (client == null) {
        throw const BridgeException('Connect to your bridge first.');
      }
      await client.deleteSession(id);
      if (_client != client || _disposed) return;
      sessions = [
        for (final s in sessions)
          if (s.id != id) s,
      ];
      _timelines.remove(id);
      if (selectedSessionId == id) {
        ++_generation;
        _reconnect?.cancel();
        await _eventSubscription?.cancel();
        _eventSubscription = null;
        await _events?.close();
        _events = null;
        selectedSessionId = null;
        if (connection == BridgeConnection.reconnecting) {
          connection = BridgeConnection.connected;
        }
      }
    });
  }

  /// Remembers the interface preselected for new sessions (onboarding step 3).
  Future<void> setDefaultMode(SessionMode mode) async {
    if (profile.defaultMode == mode) return;
    final next = profile.copyWith(defaultMode: mode);
    final updated = [
      for (final p in profiles)
        if (p.id == next.id) next else p,
    ];
    try {
      await store.save(updated, next.id);
    } catch (_) {
      // Still use the choice for this run; it is only a preselection.
    }
    profiles = updated;
    profile = next;
    _notify();
  }

  /// Lists provider models from the phone (works before the runtime exists).
  Future<List<String>> fetchModels(ConnectionProfile value) async {
    final catalog = _modelCatalogFactory();
    try {
      return await catalog.fetch(
        baseUrl: value.baseUrl,
        protocol: value.protocol,
        authType: value.effectiveAuthType,
        credential: value.credential,
      );
    } finally {
      catalog.close();
    }
  }

  Future<bool> runCommand(
    String id,
    String text, {
    bool confirmed = false,
  }) async {
    final client = _client;
    if (!connected ||
        client == null ||
        id != selectedSessionId ||
        sending ||
        executionStatus == 'running' ||
        session?.mode != SessionMode.desktop) {
      return false;
    }
    sending = true;
    error = null;
    _notify();
    try {
      final response = await client.command(id, text, confirmed: confirmed);
      if (_client != client || _disposed) return false;
      if (response['session'] != null) {
        final updated = GoSession.fromJson(objectMap(response['session']));
        sessions = [for (final s in sessions) s.id == id ? updated : s];
        if (text.startsWith('/model ') && updated.model != null) {
          await rememberModel(profile, updated.model!);
        }
      }
      return true;
    } catch (e) {
      if (_client == client) _fail(e);
      return false;
    } finally {
      sending = false;
      _notify();
    }
  }

  Future<bool> sendMessage(String text) async {
    final client = _client;
    final id = selectedSessionId;
    if (!connected ||
        client == null ||
        id == null ||
        sending ||
        text.trim().isEmpty ||
        executionStatus == 'running') {
      return false;
    }
    final localId = _uuid.v4();
    final target = _timeline(id);
    target.addUser(localId, text.trim());
    final beforeSeq = target.lastSeq;
    sending = true;
    error = null;
    _notify();
    try {
      // Mutating requests are never retried, even after a lost response.
      await client.sendMessage(id, text.trim());
      target.markUser(localId, 'sent');
      if (_client == client) {
        sessions = [
          for (final s in sessions)
            if (s.id == id)
              s.withStatus(
                target.lastSeq == beforeSeq ? 'running' : target.status,
              )
            else
              s,
        ];
      }
      return true;
    } catch (e) {
      if (target.entries.any(
        (entry) => entry.id == localId && entry.state == 'confirmed',
      )) {
        // The durable event is authoritative even if the HTTP response was lost.
        return true;
      }
      target.markUser(
        localId,
        'Delivery unknown — check session before resending',
      );
      _fail(e);
      return false;
    } finally {
      sending = false;
      _notify();
    }
  }

  Future<void> interrupt() async => _guard(() async {
    if (_client != null && selectedSessionId != null) {
      await _client!.interrupt(selectedSessionId!);
    }
  });
  Future<void> changeSession({String? model, String? permissionMode}) =>
      _guard(() async {
        final active = _client, id = selectedSessionId;
        if (active == null || id == null) return;
        final updated = await active.change(id, {
          'model': ?model,
          'permissionMode': ?permissionMode,
        });
        if (active != _client || _disposed) return;
        sessions = [for (final s in sessions) s.id == id ? updated : s];
        if (model != null) await rememberModel(profile, model);
      });
  SessionMode? switching;
  Future<void> switchMode(SessionMode mode) async => _guard(() async {
    switching = mode;
    _notify();
    try {
      if (_client == null || selectedSessionId == null) return;
      final client = _client!;
      final updated = await client.switchMode(selectedSessionId!, mode);
      if (_client != client || _disposed) return;
      sessions = [
        for (final s in sessions)
          if (s.id == updated.id) updated else s,
      ];
      await selectSession(updated.id);
    } finally {
      switching = null;
    }
  });
  Future<void> approve(
    ChatEntry entry,
    bool allow, {
    JsonMap? updatedInput,
  }) async => _guard(() async {
    final id = selectedSessionId;
    if (_client == null || id == null || entry.requestId == null) return;
    final client = _client!;
    await client.approve(id, entry.requestId!, allow, updatedInput);
    if (_client != client || _disposed) return;
    _timeline(id).resolveApproval(entry.requestId!, allow);
  });

  Future<void> _guard(Future<void> Function() action) async {
    if (busy) return;
    busy = true;
    error = null;
    _notify();
    try {
      await action();
    } catch (e) {
      _fail(e);
    } finally {
      busy = false;
      _notify();
    }
  }

  void dismissError() {
    error = null;
    _notify();
  }

  String _sanitize(Object value) {
    var message = value.toString();
    for (final secret in [
      profile.bridgeToken,
      profile.credential,
      profile.phoneToken,
    ]) {
      if (secret.isNotEmpty) message = message.replaceAll(secret, '[redacted]');
    }
    return message;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    ++_managedGeneration;
    _disposed = true;
    ++_generation;
    _reconnect?.cancel();
    unawaited(_eventSubscription?.cancel());
    unawaited(_nativeSubscription?.cancel());
    unawaited(_events?.close());
    _client?.dispose();
    super.dispose();
  }
}
