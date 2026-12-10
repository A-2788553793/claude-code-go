import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/model_catalog.dart';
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

  group('session management and error codes', () {
    late List<http.Request> requests;
    late List<JsonMap> sessionList;
    late Map<String, (int, Object)> overrides;

    WorkspaceController build({ConnectionProfile? profile}) {
      requests = [];
      overrides = {};
      sessionList = [
        {...sessionJson, 'id': 'a', 'title': 'First'},
        {
          ...sessionJson,
          'id': 'b',
          'title': '',
          'autoTitle': true,
          'createdAt': '2026-01-02T03:04:00Z',
        },
      ];
      return WorkspaceController(
        store: MemoryProfileStore([
          profile ??
              const ConnectionProfile(
                id: 'p',
                bridgeToken: 'secret',
                credential: 'key',
              ),
        ]),
        native: TestNative(),
        languageStore: MemoryLanguageStore('en'),
        bridgeFactory: (p) => BridgeClient(
          p,
          socketFactory: (_, _) => TestSocket(),
          client: MockClient((request) async {
            requests.add(request);
            final key = '${request.method} ${request.url.path}';
            final override = overrides[key];
            if (override != null) {
              return http.Response(jsonEncode(override.$2), override.$1);
            }
            final path = request.url.path;
            if (path == '/v1/health') return http.Response('{"ok":true}', 200);
            if (path == '/v1/config') return http.Response('{"ok":true}', 200);
            if (path == '/v1/sessions' && request.method == 'GET') {
              return http.Response(jsonEncode({'sessions': sessionList}), 200);
            }
            if (path == '/v1/sessions' && request.method == 'POST') {
              final body = jsonDecode(request.body) as Map;
              return http.Response(
                jsonEncode({
                  ...sessionJson,
                  'id': 'new',
                  'title': body['title'] ?? '',
                  if (!body.containsKey('title')) 'autoTitle': true,
                  'mode': body['mode'],
                }),
                201,
              );
            }
            if (request.method == 'PATCH') {
              final body = jsonDecode(request.body) as Map;
              return http.Response(
                jsonEncode({
                  ...sessionJson,
                  'id': path.split('/').last,
                  'title': body['title'],
                }),
                200,
              );
            }
            if (request.method == 'DELETE') {
              return http.Response('{"ok":true}', 200);
            }
            if (path.endsWith('/events')) {
              return http.Response('{"events":[],"latestSeq":0}', 200);
            }
            return http.Response('{}', 200);
          }),
        ),
      );
    }

    test('rename updates the list; delete clears the selection', () async {
      final c = build();
      await c.initialize();
      await c.connect();
      expect(c.selectedSessionId, 'a');
      await c.renameSession('b', '  Better name ');
      expect(requests.last.method, 'PATCH');
      expect(jsonDecode(requests.last.body), {'title': 'Better name'});
      expect(c.sessions.firstWhere((s) => s.id == 'b').title, 'Better name');
      await c.renameSession('b', '   ');
      expect(requests.last.method, 'PATCH', reason: 'blank names are ignored');
      expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));

      await c.deleteSession('a');
      expect(requests.last.method, 'DELETE');
      expect(requests.last.url.path, '/v1/sessions/a');
      expect(c.sessions.map((s) => s.id), ['b']);
      expect(c.selectedSessionId, isNull);
      expect(c.timeline, isNull);
      expect(c.connected, isTrue);
      expect(c.error, isNull);
      c.dispose();
    });

    test(
      'a blank name lets the Bridge auto-title; mode is remembered',
      () async {
        final c = build();
        await c.initialize();
        await c.connect();
        await c.createSession('', '/workspace', SessionMode.cli);
        final body =
            jsonDecode(
                  requests
                      .firstWhere(
                        (r) =>
                            r.method == 'POST' && r.url.path == '/v1/sessions',
                      )
                      .body,
                )
                as Map;
        expect(body.containsKey('title'), isFalse);
        expect(c.session!.id, 'new');
        expect(c.session!.hasTitle, isFalse);
        await c.setDefaultMode(SessionMode.cli);
        expect(c.profile.defaultMode, SessionMode.cli);
        expect((await c.store.load()).single.defaultMode, SessionMode.cli);
        c.dispose();
      },
    );

    test('Bridge error codes become localized messages', () async {
      final c = build();
      await c.initialize();
      overrides['PUT /v1/config'] = (
        400,
        {
          'error': {
            'code': 'VALIDATION_ERROR',
            'message': 'Request failed schema validation (baseUrl)',
            'field': 'baseUrl',
          },
        },
      );
      await c.connect();
      expect(c.connected, isFalse);
      expect(c.errorField, 'baseUrl');
      expect(c.localizedError('zh'), 'API 地址无效，请检查后重试。');
      expect(
        c.localizedError('en'),
        'API address is invalid. Check it and try again.',
      );

      overrides
        ..clear()
        ..['DELETE /v1/sessions/a'] = (
          409,
          {
            'error': {
              'code': 'EXECUTOR_BUSY',
              'message': 'A mode transfer is in progress',
            },
          },
        );
      await c.connect();
      expect(c.connected, isTrue);
      await c.deleteSession('a');
      expect(c.errorField, isNull);
      expect(c.localizedError('zh'), '会话正忙，请等待当前任务或界面切换完成。');
      expect(c.sessions, hasLength(2), reason: 'failed delete keeps it');
      c.dismissError();
      expect(c.localizedError('en'), isNull);
      c.dispose();
    });

    test('model lists are fetched with the draft protocol and key', () async {
      final seen = <http.Request>[];
      final c = WorkspaceController(
        store: MemoryProfileStore(),
        native: TestNative(),
        languageStore: MemoryLanguageStore('en'),
        modelCatalogFactory: () => ModelCatalog(
          client: MockClient((request) async {
            seen.add(request);
            return http.Response('{"data":[{"id":"gpt-x"}]}', 200);
          }),
        ),
      );
      await c.initialize();
      final models = await c.fetchModels(
        c.profile.copyWith(
          protocol: 'openai-chat',
          baseUrl: 'https://relay.example/v1',
          credential: 'sk',
        ),
      );
      expect(models, ['gpt-x']);
      expect(seen.single.url.toString(), 'https://relay.example/v1/models');
      expect(seen.single.headers['Authorization'], 'Bearer sk');
      c.dispose();
    });

    test('saving the model connection keeps runtime tokens', () async {
      final c = build(
        profile: const ConnectionProfile(
          id: 'p',
          bridgeUrl: 'https://remote.example',
          bridgeToken: 'secret',
        ),
      );
      await c.initialize();
      await c.saveModelConnection(
        c.profile.copyWith(
          credential: 'new-key',
          protocol: 'openai-responses',
          model: 'gpt-x',
          smallModel: 'gpt-mini',
          models: ['gpt-x', 'gpt-mini'],
        ),
      );
      final saved = (await c.store.load()).single;
      expect(saved.bridgeToken, 'secret');
      expect(saved.credential, 'new-key');
      expect(saved.models, ['gpt-x', 'gpt-mini']);
      // A remote bridge is connected and configured right away.
      final config = requests.firstWhere((r) => r.url.path == '/v1/config');
      expect(
        jsonDecode(config.body),
        containsPair('protocol', 'openai-responses'),
      );
      expect(jsonDecode(config.body), containsPair('smallModel', 'gpt-mini'));
      expect(c.connected, isTrue);
      c.dispose();
    });
  });
}
