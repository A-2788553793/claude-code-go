import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';

import 'models.dart';

class BridgeException implements Exception {
  const BridgeException(this.message, {this.code = 'bridge_error'});
  final String message, code;
  @override
  String toString() => message;
}

abstract interface class BridgeSocket {
  Stream<Object?> get stream;
  Future<void> get ready;
  void send(JsonMap message);
  Future<void> close();
}

class IoBridgeSocket implements BridgeSocket {
  IoBridgeSocket(Uri uri, String token)
    : _channel = IOWebSocketChannel.connect(
        uri,
        headers: {'Authorization': 'Bearer $token'},
        connectTimeout: const Duration(seconds: 12),
        pingInterval: const Duration(seconds: 20),
      );
  final IOWebSocketChannel _channel;
  @override
  Stream<Object?> get stream => _channel.stream;
  @override
  Future<void> get ready => _channel.ready;
  @override
  void send(JsonMap message) => _channel.sink.add(jsonEncode(message));
  @override
  Future<void> close() async => _channel.sink.close();
}

typedef SocketFactory = BridgeSocket Function(Uri uri, String token);

class BridgeClient {
  BridgeClient(
    this.profile, {
    http.Client? client,
    SocketFactory? socketFactory,
  }) : _http = client ?? http.Client(),
       _socketFactory = socketFactory ?? IoBridgeSocket.new;
  final ConnectionProfile profile;
  final http.Client _http;
  final SocketFactory _socketFactory;

  Uri endpoint(
    String path, [
    Map<String, String>? query,
    bool websocket = false,
  ]) {
    final base = Uri.parse(profile.bridgeUrl);
    if (!['http', 'https'].contains(base.scheme) ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty) {
      throw const BridgeException(
        'Use an http:// or https:// bridge URL without embedded credentials.',
      );
    }
    return base.replace(
      scheme: websocket ? (base.scheme == 'https' ? 'wss' : 'ws') : base.scheme,
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}$path',
      queryParameters: query,
      fragment: '',
    );
  }

  Future<JsonMap> request(
    String method,
    String path, {
    JsonMap? body,
    Map<String, String>? query,
  }) async {
    final req = http.Request(method, endpoint(path, query));
    req.headers.addAll({
      'Authorization': 'Bearer ${profile.bridgeToken}',
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    });
    if (body != null) req.body = jsonEncode(body);
    final response = await http.Response.fromStream(
      await _http.send(req).timeout(const Duration(seconds: 20)),
    ).timeout(const Duration(seconds: 20));
    JsonMap data;
    try {
      data = objectMap(jsonDecode(response.body));
    } on FormatException {
      throw BridgeException(
        'Bridge returned HTTP ${response.statusCode} with an invalid JSON body.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = objectMap(data['error']);
      throw BridgeException(
        error['message'] as String? ?? 'HTTP ${response.statusCode}',
        code: error['code'] as String? ?? 'http_error',
      );
    }
    return data;
  }

  Future<JsonMap> health() => request('GET', '/v1/health');
  Future<void> configure() async {
    await request('PUT', '/v1/config', body: profile.bridgeConfig());
  }

  Future<List<GoSession>> sessions() async =>
      ((await request('GET', '/v1/sessions'))['sessions'] as List)
          .map((value) => GoSession.fromJson(objectMap(value)))
          .toList();
  Future<GoSession> createSession(
    String title,
    String cwd,
    SessionMode mode,
  ) async => GoSession.fromJson(
    await request(
      'POST',
      '/v1/sessions',
      body: {'title': title, 'cwd': cwd, 'mode': mode.name},
    ),
  );
  Future<JsonMap> events(String id, int after) =>
      request('GET', '/v1/sessions/$id/events', query: {'after': '$after'});
  Future<void> sendMessage(String id, String text) async {
    await request('POST', '/v1/sessions/$id/messages', body: {'text': text});
  }

  Future<void> interrupt(String id) async {
    await request('POST', '/v1/sessions/$id/interrupt');
  }

  Future<GoSession> switchMode(String id, SessionMode mode) async =>
      GoSession.fromJson(
        await request(
          'POST',
          '/v1/sessions/$id/mode',
          body: {'mode': mode.name},
        ),
      );
  Future<void> approve(
    String id,
    String requestId,
    bool allow,
    JsonMap? updatedInput,
  ) async {
    await request(
      'POST',
      '/v1/sessions/$id/approvals',
      body: {
        'requestId': requestId,
        'allow': allow,
        'updatedInput': ?updatedInput,
      },
    );
  }

  Future<JsonMap> files(String id, String path) =>
      request('GET', '/v1/files', query: {'sessionId': id, 'path': path});
  BridgeSocket eventSocket(String id, int after) => _socketFactory(
    endpoint('/v1/events', {'sessionId': id, 'after': '$after'}, true),
    profile.bridgeToken,
  );
  BridgeSocket terminalSocket(String id) => _socketFactory(
    endpoint('/v1/sessions/$id/terminal', null, true),
    profile.bridgeToken,
  );
  void dispose() => _http.close();
}

BridgeEvent decodeEvent(Object? raw) {
  if (raw is! String) {
    throw const FormatException('Expected text WebSocket event');
  }
  return BridgeEvent.fromJson(objectMap(jsonDecode(raw)));
}
