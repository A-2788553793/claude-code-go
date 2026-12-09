import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/models.dart';

class TestSocket implements BridgeSocket {
  final frames = StreamController<Object?>.broadcast();
  final sent = <JsonMap>[];
  @override
  Stream<Object?> get stream => frames.stream;
  @override
  Future<void> get ready => Future.value();
  @override
  void send(JsonMap message) => sent.add(message);
  @override
  Future<void> close() async {
    if (!frames.isClosed) await frames.close();
  }
}

void main() {
  const profile = ConnectionProfile(
    id: 'p',
    bridgeUrl: 'https://bridge.example',
    bridgeToken: 'token',
  );
  test(
    'HTTP bearer is a header, never a URL query; files are scoped',
    () async {
      final client = BridgeClient(
        profile,
        client: MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer token');
          expect(request.url.query, isNot(contains('token')));
          expect(request.url.queryParameters, {
            'sessionId': 's',
            'path': 'a b/main.dart',
          });
          return http.Response(
            jsonEncode({'content': 'hello', 'path': 'a b/main.dart'}),
            200,
          );
        }),
      );
      expect((await client.files('s', 'a b/main.dart'))['content'], 'hello');
      client.dispose();
    },
  );
  test(
    'websocket token and replay cursor use native header transport',
    () async {
      final socket = TestSocket();
      final client = BridgeClient(
        profile,
        socketFactory: (uri, token) {
          expect(uri.scheme, 'wss');
          expect(uri.path, '/v1/events');
          expect(uri.queryParameters, {'sessionId': 's', 'after': '12'});
          expect(token, 'token');
          return socket;
        },
      );
      final ws = client.eventSocket('s', 12);
      final received = ws.stream.map(decodeEvent).first;
      socket.frames.add(
        jsonEncode({
          'seq': 13,
          'sessionId': 's',
          'type': 'text_delta',
          'payload': {'text': 'ok'},
        }),
      );
      expect((await received).payload['text'], 'ok');
      await ws.close();
      client.dispose();
    },
  );
  test(
    'structured HTTP errors preserve code and no request retry happens',
    () async {
      var requests = 0;
      final client = BridgeClient(
        profile,
        client: MockClient((_) async {
          requests++;
          return http.Response(
            '{"error":{"code":"busy","message":"Session owns a lease"}}',
            409,
          );
        }),
      );
      await expectLater(
        client.sendMessage('s', 'hi'),
        throwsA(
          isA<BridgeException>().having((error) => error.code, 'code', 'busy'),
        ),
      );
      expect(requests, 1);
      client.dispose();
    },
  );
  test('rejects credentials embedded in bridge URL', () {
    final client = BridgeClient(
      const ConnectionProfile(id: 'p', bridgeUrl: 'https://user:password@host'),
    );
    expect(
      () => client.endpoint('/v1/health'),
      throwsA(isA<BridgeException>()),
    );
    client.dispose();
  });
  test(
    'terminal protocol keeps input and resize separate from event replay',
    () async {
      final socket = TestSocket();
      final client = BridgeClient(
        profile,
        socketFactory: (uri, token) {
          expect(uri.path, '/v1/sessions/s/terminal');
          expect(uri.hasQuery, isFalse);
          return socket;
        },
      );
      final ws = client.terminalSocket('s');
      ws.send({'type': 'input', 'data': '\x03'});
      ws.send({'type': 'resize', 'cols': 80, 'rows': 24});
      expect(socket.sent.map((frame) => frame['type']), ['input', 'resize']);
      await ws.close();
      client.dispose();
    },
  );
}
