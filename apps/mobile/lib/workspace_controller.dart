import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'bridge_client.dart';
import 'event_reducer.dart';
import 'models.dart';
import 'native_gateway.dart';
import 'storage.dart';

enum BridgeConnection { disconnected, connecting, connected, reconnecting }

typedef BridgeFactory = BridgeClient Function(ConnectionProfile profile);

class WorkspaceController extends ChangeNotifier {
  WorkspaceController({
    required this.store,
    required this.native,
    BridgeFactory? bridgeFactory,
    LanguageStore? languageStore,
  }) : languageStore = languageStore ?? DeviceLanguageStore(),
       _bridgeFactory = bridgeFactory ?? BridgeClient.new;
  final LanguageStore languageStore;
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
  final _uuid = const Uuid();
  bool initialized = false, busy = false, sending = false, _disposed = false;
  String? error, selectedSessionId;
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
      profiles = await store.load();
      if (profiles.isEmpty) profiles = [ConnectionProfile(id: _uuid.v4())];
      final selected = await store.selectedId();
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
    _nativeSubscription = native.events.listen((event) {
      runtime = {...runtime, ...event};
      _notify();
    }, onError: (Object _) {});
    await refreshNative();
    // Explicit Connect only: no hidden network call on first launch.
  }

  Future<void> refreshNative() async {
    try {
      capabilities = await native.invoke('capabilities');
      runtime = await native.invoke('runtimeStatus');
    } catch (_) {
      capabilities = {'platform': 'unavailable'};
      runtime = {
        'running': false,
        'message': 'Android native bridge is not available on this platform.',
      };
    }
    _notify();
  }

  Future<void> nativeAction(String method, [JsonMap? arguments]) async {
    await _guard(() async {
      final result = await native.invoke(method, arguments);
      runtime = {...runtime, ...result};
      await refreshNative();
    });
  }

  Future<void> startLocalRuntime() async => _guard(() async {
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
    await store.save([
      for (final p in profiles)
        if (p.id != value.id) p,
      value,
    ], value.id);
    await disconnect();
    profiles = [
      for (final p in profiles)
        if (p.id != value.id) p,
      value,
    ];
    profile = value;
    _timelines.clear();
    sessions = [];
    selectedSessionId = null;
    _notify();
  }

  Future<void> selectProfile(ConnectionProfile value) async {
    await store.save(profiles, value.id);
    await disconnect();
    profile = value;
    sessions = [];
    selectedSessionId = null;
    _timelines.clear();
    _notify();
  }

  Future<void> connect() async {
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
      error = _sanitize(e);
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
    error = _sanitize(cause);
    final seconds = min(20, 1 << min(_attempt++, 4));
    _reconnect = Timer(Duration(seconds: seconds), () async {
      await _eventSubscription?.cancel();
      await _events?.close();
      if (generation == _generation) await _attachEvents(id, generation);
    });
    _notify();
  }

  void _apply(BridgeEvent event) {
    if (event.sessionId != selectedSessionId) return;
    if (!_timeline(event.sessionId).apply(event)) return;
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
      error = _sanitize(e);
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
  Future<void> switchMode(SessionMode mode) async => _guard(() async {
    if (_client == null || selectedSessionId == null) return;
    final client = _client!;
    final updated = await client.switchMode(selectedSessionId!, mode);
    if (_client != client || _disposed) return;
    sessions = [
      for (final s in sessions)
        if (s.id == updated.id) updated else s,
    ];
    await selectSession(updated.id);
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
      error = _sanitize(e);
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
