import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/native_gateway.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';

import 'bridge_client_test.dart' show TestSocket;

class TestNative implements NativeGateway {
  final calls = <String>[];
  final arguments = <JsonMap?>[];
  @override
  Stream<JsonMap> get events => const Stream.empty();
  @override
  Future<JsonMap> invoke(String method, [JsonMap? args]) async {
    calls.add(method);
    arguments.add(args);
    return method == 'capabilities'
        ? {'accessibility': false, 'root': false, 'platform': 'test'}
        : {'running': false};
  }
}

const sessionJson = {
  'id': 's',
  'title': 'Project',
  'cwd': '/workspace',
  'mode': 'desktop',
  'status': 'idle',
};

void main() {
  test('initialization does not send hidden network requests', () async {
    var called = false;
    final c = WorkspaceController(
      store: MemoryProfileStore(),
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
      bridgeFactory: (_) {
        called = true;
        throw StateError('Should not connect');
      },
    );
    await c.initialize();
    expect(c.initialized, isTrue);
    expect(c.connected, isFalse);
    expect(called, isFalse);
    c.dispose();
  });
  test(
    'HTTP replay and socket replay de-duplicate, unknown sends are not retried',
    () async {
      final socket = TestSocket();
      var sends = 0;
      final c = WorkspaceController(
        store: MemoryProfileStore([
          const ConnectionProfile(id: 'p', bridgeToken: 'secret'),
        ]),
        native: TestNative(),
        languageStore: MemoryLanguageStore('en'),
        bridgeFactory: (p) => BridgeClient(
          p,
          socketFactory: (_, _) => socket,
          client: MockClient((request) async {
            if (request.url.path == '/v1/health') {
              return http.Response('{"ok":true}', 200);
            }
            if (request.url.path == '/v1/sessions') {
              return http.Response(
                jsonEncode({
                  'sessions': [sessionJson],
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/events')) {
              return http.Response(
                jsonEncode({
                  'events': [
                    {
                      'seq': 1,
                      'sessionId': 's',
                      'type': 'assistant_message',
                      'payload': {'text': 'history'},
                    },
                    {
                      'seq': 2,
                      'sessionId': 's',
                      'type': 'result',
                      'payload': {'text': 'history'},
                    },
                  ],
                  'latestSeq': 2,
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/messages')) {
              sends++;
              throw http.ClientException('lost secret response');
            }
            return http.Response('{}', 200);
          }),
        ),
      );
      await c.initialize();
      await c.connect();
      socket.frames.add(
        jsonEncode({
          'seq': 1,
          'sessionId': 's',
          'type': 'assistant_message',
          'payload': {'text': 'history'},
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.timeline!.entries, hasLength(1));
      expect(await c.sendMessage('hello'), isFalse);
      expect(sends, 1);
      expect(c.error, isNot(contains('secret')));
      expect(c.timeline!.entries.last.state, startsWith('Delivery unknown'));
      await c.disconnect();
      c.dispose();
    },
  );
  for (final loseResponse in [false, true]) {
    test(
      'a completed streamed turn beats HTTP acknowledgement (lost: $loseResponse)',
      () async {
        final socket = TestSocket();
        final c = WorkspaceController(
          store: MemoryProfileStore([
            const ConnectionProfile(id: 'p', bridgeToken: 'secret'),
          ]),
          native: TestNative(),
          languageStore: MemoryLanguageStore('en'),
          bridgeFactory: (p) => BridgeClient(
            p,
            socketFactory: (_, _) => socket,
            client: MockClient((request) async {
              if (request.url.path == '/v1/health') {
                return http.Response('{"ok":true}', 200);
              }
              if (request.url.path == '/v1/sessions') {
                return http.Response(
                  jsonEncode({
                    'sessions': [sessionJson],
                  }),
                  200,
                );
              }
              if (request.url.path.endsWith('/events')) {
                return http.Response('{"events":[],"latestSeq":0}', 200);
              }
              if (request.url.path.endsWith('/messages')) {
                final frames = [
                  {
                    'seq': 1,
                    'type': 'user_message',
                    'payload': {'text': 'hello'},
                  },
                  {
                    'seq': 2,
                    'type': 'status',
                    'payload': {'status': 'running'},
                  },
                  {
                    'seq': 3,
                    'type': 'assistant_message',
                    'payload': {'text': 'Done'},
                  },
                  {
                    'seq': 4,
                    'type': 'result',
                    'payload': {'text': 'Done'},
                  },
                ];
                for (final frame in frames) {
                  socket.frames.add(jsonEncode({...frame, 'sessionId': 's'}));
                }
                await Future<void>.delayed(Duration.zero);
                if (loseResponse) {
                  throw http.ClientException('lost confirmed response');
                }
                return http.Response('{"accepted":true}', 200);
              }
              return http.Response('{}', 200);
            }),
          ),
        );
        await c.initialize();
        await c.connect();
        expect(await c.sendMessage('hello'), isTrue);
        expect(c.executionStatus, 'idle');
        expect(c.timeline!.entries, hasLength(2));
        await c.disconnect();
        c.dispose();
      },
    );
  }
  test(
    'local runtime binds the saved phone token before runtime launch',
    () async {
      final native = TestNative();
      final c = WorkspaceController(
        store: MemoryProfileStore([
          const ConnectionProfile(
            id: 'p',
            bridgeToken: 'bridge',
            phoneToken: 'phone',
          ),
        ]),
        native: native,
        languageStore: MemoryLanguageStore('en'),
      );
      await c.initialize();
      await c.startLocalRuntime();
      final rpcIndex = native.calls.indexOf('startPhoneRpc');
      final runtimeIndex = native.calls.indexOf('startRuntime');
      expect(rpcIndex, lessThan(runtimeIndex));
      expect(native.arguments[rpcIndex]!['token'], 'phone');
      expect(native.arguments[runtimeIndex]!['phoneRpcToken'], 'phone');
      expect(native.arguments[runtimeIndex]!['bridgeToken'], 'bridge');
      c.dispose();
    },
  );
}
