import 'dart:convert';

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:claude_code_go/app.dart';
import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/model_catalog.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/ui/settings_screen.dart';
import 'package:claude_code_go/ui/model_connection.dart';
import 'package:claude_code_go/workspace_controller.dart';

import 'bridge_client_test.dart' show TestSocket;
import 'workspace_controller_test.dart' show TestNative;

ModelCatalog _catalog() => ModelCatalog(
  client: MockClient(
    (_) async => http.Response(
      '{"data":[{"id":"claude-a"},{"id":"gpt-b"},{"id":"claude-c"}]}',
      200,
    ),
  ),
);

/// In-memory Bridge recording requests.
class _Bridge {
  bool legacy = false;
  final requests = <http.Request>[];
  final sessions = <JsonMap>[];
  BridgeClient client(ConnectionProfile p) => BridgeClient(
    p,
    socketFactory: (_, _) => TestSocket(),
    client: MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path == '/v1/health') return http.Response('{"ok":true}', 200);
      if (path == '/v1/config') return http.Response('{"ok":true}', 200);
      if (path == '/v1/sessions' && request.method == 'GET') {
        return http.Response(jsonEncode({'sessions': sessions}), 200);
      }
      if (path == '/v1/sessions' && request.method == 'POST') {
        final body = jsonDecode(request.body) as Map;
        final created = {
          'id': 'new',
          'title': body['title'] ?? '',
          'autoTitle': !body.containsKey('title'),
          'cwd': body['cwd'],
          'mode': body['mode'],
          'status': 'idle',
          'createdAt': '2026-05-06T07:08:00Z',
        };
        sessions.insert(0, created);
        return http.Response(jsonEncode(created), 201);
      }
      if (request.method == 'PATCH') {
        final id = path.split('/').last;
        final session = sessions.firstWhere((s) => s['id'] == id);
        session['title'] = (jsonDecode(request.body) as Map)['title'];
        return http.Response(jsonEncode(session), 200);
      }
      if (request.method == 'DELETE') {
        sessions.removeWhere((s) => s['id'] == path.split('/').last);
        return http.Response('{"ok":true}', 200);
      }
      if (path.endsWith('/commands')) {
        if (legacy) return http.Response('{}', 404);
        return http.Response(
          '{"commands":[{"name":"color","terminal":true}]}',
          200,
        );
      }
      if (path.endsWith('/events')) {
        return http.Response('{"events":[],"latestSeq":0}', 200);
      }
      return http.Response('{}', 200);
    }),
  );
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    maxScrolls: 30,
    scrollable: find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

class _MtNative extends TestNative {
  @override
  Future<JsonMap> invoke(String method, [JsonMap? args]) async {
    if (method == 'mtInfo') return {'installed': true};
    return super.invoke(method, args);
  }
}

void main() {
  test(
    'protocol migration, explicit headers and cross-service credentials',
    () {
      final old = ConnectionProfile.fromJson({
        'id': 'old',
        'protocol': 'openai-chat',
        'authType': 'api-key',
      });
      expect(old.authType, 'bearer');
      final saved = old.copyWith(authType: 'api-key');
      expect(
        ConnectionProfile.fromJson(
          saved.toPublicJson(),
        ).bridgeConfig()['authType'],
        'api-key',
      );
      final draft = ModelConnectionDraft(
        const ConnectionProfile(id: 'p', credential: 'old'),
      );
      addTearDown(draft.dispose);
      draft.setProtocol('openai-chat');
      expect(draft.credential.text, isEmpty);
      expect(draft.model.text, isEmpty);
      expect(draft.authType, 'bearer');
      expect(
        upstreamRequestUrl(draft.baseUrl.text, draft.protocol),
        'https://api.openai.com/v1/chat/completions',
      );
      draft.setProtocol('openai-responses');
      expect(
        upstreamRequestUrl(draft.baseUrl.text, draft.protocol),
        'https://api.openai.com/v1/responses',
      );
      draft.credential.text = 'openai-key';
      draft.baseUrl.text = 'https://relay.example/v1/';
      expect(draft.credential.text, isEmpty);
      draft.credential.text = 'relay-key';
      draft.baseUrl.text = 'https://relay.example';
      expect(draft.credential.text, 'relay-key');
      draft.setProtocol('anthropic');
      expect(draft.baseUrl.text, 'https://relay.example');
      expect(draft.authType, 'api-key');
    },
  );

  for (final zh in [true, false]) {
    testWidgets('profile default and folder choices zh=$zh', (tester) async {
      tester.view.physicalSize = const Size(440, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = zh ? _MtNative() : TestNative();
      final c = WorkspaceController(
        store: MemoryProfileStore(),
        native: native,
        languageStore: MemoryLanguageStore(zh ? 'zh' : 'en'),
      );
      await c.initialize();
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(zh ? 'zh' : 'en'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          // ignore: deprecated_member_use
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: SettingsScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(zh ? '新建配置' : 'New profile'));
      await tester.pumpAndSettle();
      expect(find.text(zh ? '新配置' : 'New profile'), findsOneWidget);
      final folder = find.text(zh ? '打开文件夹' : 'Open folder');
      await _reveal(tester, folder);
      final card = find.ancestor(of: folder, matching: find.byType(Card));
      final workspace = find.byKey(const ValueKey('setting-field-cwd'));
      expect(
        tester.getTopLeft(workspace).dy - tester.getBottomLeft(card).dy,
        greaterThanOrEqualTo(16),
      );
      await tester.tap(folder);
      await tester.pumpAndSettle();
      expect(
        find.text(zh ? 'MT 管理器' : 'MT Manager'),
        zh ? findsOneWidget : findsNothing,
      );
      expect(find.text(zh ? '系统文件管理器' : 'System file manager'), findsOneWidget);
      if (zh) {
        await tester.tap(find.text('MT 管理器'));
        await tester.pumpAndSettle();
        expect(
          native.arguments[native.calls.lastIndexOf('openOutput')]?['path'],
          'mt',
        );
        expect(find.text('打开方式'), findsNothing);
        await tester.tap(folder);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(zh ? '其他应用' : 'Other apps'));
      await tester.pumpAndSettle();
      expect(
        native.arguments[native.calls.lastIndexOf('openOutput')]?['path'],
        'chooser',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    });
  }

  testWidgets(
    'slash menu completes without submitting, preserves drafts and guards clear',
    (tester) async {
      final bridge = _Bridge()
        ..sessions.add({
          'id': 'a',
          'title': 'Alpha',
          'cwd': '/workspace',
          'mode': 'desktop',
          'status': 'idle',
        });
      final c = WorkspaceController(
        store: MemoryProfileStore([
          const ConnectionProfile(
            id: 'r',
            bridgeUrl: 'https://bridge.example',
            bridgeToken: 'token',
            credential: 'key',
          ),
        ]),
        native: TestNative(),
        languageStore: MemoryLanguageStore('en'),
        bridgeFactory: bridge.client,
      );
      await c.initialize();
      await c.connect();
      expect(c.selectedSessionId, 'a');
      await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('message-composer'));
      final send = find.byTooltip('Send message');
      await tester.enterText(input, '/mo');
      await tester.pumpAndSettle();
      await tester.tap(find.text('/model [model]'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '/model ');
      for (final (text, prompt) in [
        ('/unknown', 'Command not found'),
        ('/color', 'Switch to CLI to use this command'),
      ]) {
        await tester.enterText(input, text);
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(prompt),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(input).controller!.text, text);
      }
      bridge.legacy = true;
      await tester.enterText(input, '/compact');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Update the Bridge to use commands.'), findsOneWidget);
      bridge.legacy = false;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.enterText(input, '/help');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Available commands'), findsOneWidget);
      Navigator.of(tester.element(find.text('Available commands'))).pop();
      await tester.pumpAndSettle();
      await tester.enterText(input, '/clear');
      await tester.tap(send);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '/clear');
      expect(bridge.requests.where((r) => r.method == 'POST'), isEmpty);
      await tester.tap(send);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear context'));
      await tester.pumpAndSettle();
      expect(
        bridge.requests.where((r) => r.method == 'POST').single.url.path,
        '/v1/sessions/a/commands',
      );
      await tester.enterText(input, '/workspace/src');
      await tester.tap(send);
      await tester.pump();
      expect(bridge.requests.last.url.path, '/v1/sessions/a/messages');
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    },
  );

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            return {'text': '  sk-pasted \n'};
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  for (final language in ['en', 'zh']) {
    testWidgets(
      'phone capability explanations on a narrow screen ($language)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final native = TestNative();
        final c = WorkspaceController(
          store: MemoryProfileStore(),
          native: native,
          languageStore: MemoryLanguageStore(language),
        );
        await c.initialize();
        c.busy = true;
        final chinese = language == 'zh';
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('zh')],
            // ignore: deprecated_member_use
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: SettingsScreen(controller: c),
          ),
        );
        await tester.pump();

        for (final (title, detail)
            in chinese
                ? [
                    ('无障碍', '在系统「无障碍」设置里找到 Claude Code Go 并打开。'),
                    ('截屏', '只要开启无障碍，不用单独申请截屏权限。'),
                    ('Shizuku', '安装 Shizuku（v13 或更高）'),
                    ('Root 服务', '手机需要已经 root'),
                  ]
                : [
                    (
                      'Accessibility',
                      'Find Claude Code Go in Android’s Accessibility settings',
                    ),
                    (
                      'Screen capture',
                      'You do not need to request a separate permission.',
                    ),
                    ('Shizuku', 'Install Shizuku v13 or later'),
                    ('Root service', 'Your phone must already be rooted'),
                  ]) {
          final info = find.byTooltip(chinese ? '了解$title' : 'About $title');
          await _reveal(tester, info);
          final action = find.ancestor(of: info, matching: find.byType(Card));
          final button = find.descendant(
            of: action,
            matching: find.byType(TextButton),
          );
          expect(tester.widget<TextButton>(button).onPressed, isNull);
          await tester.tap(info);
          await tester.pumpAndSettle();
          final sheet = find.byType(BottomSheet);
          expect(
            find.descendant(of: sheet, matching: find.text(title)),
            findsOneWidget,
          );
          expect(find.textContaining(detail), findsOneWidget);
          expect(
            find.text(chinese ? '开启后 AI 能做什么' : 'What the AI can do'),
            findsOneWidget,
          );
          expect(
            find.text(chinese ? '注意事项' : 'Things to keep in mind'),
            findsOneWidget,
          );
          final bounds = tester.getRect(sheet);
          await tester.flingFrom(
            bounds.topCenter + const Offset(0, 12),
            const Offset(0, 250),
            1000,
          );
          await tester.pumpAndSettle();
          expect(sheet, findsNothing);
        }
        expect(native.calls, isNot(contains('requestScreenCapture')));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
      },
    );
  }

  testWidgets('model connection: paste, protocol, preview, fetch and save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryProfileStore([
      const ConnectionProfile(id: 'p', name: 'Phone'),
    ]);
    final c = WorkspaceController(
      store: store,
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
      modelCatalogFactory: _catalog,
      bridgeFactory: (_) => throw StateError('no bridge needed'),
    );
    await c.initialize();
    await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    await _reveal(tester, find.byKey(const ValueKey('paste-credential')));
    await tester.tap(find.byKey(const ValueKey('paste-credential')));
    await tester.pumpAndSettle();
    expect(find.text('Pasted'), findsOneWidget);
    final key = tester.widget<TextFormField>(
      find.byKey(const ValueKey('setting-field-credential')),
    );
    expect(key.controller!.text, 'sk-pasted');

    await _reveal(
      tester,
      find.byKey(const ValueKey('setting-field-protocol:anthropic')),
    );
    expect(find.text('Authentication'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('setting-field-protocol:anthropic')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI Chat Completions').last);
    await tester.pumpAndSettle();
    expect(find.text('Authentication'), findsOneWidget);
    expect(key.controller!.text, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('setting-field-credential')),
      'sk-pasted',
    );
    expect(
      find.textContaining('Tool use by non-Claude models'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('setting-field-baseUrl')),
      'https://relay.example/v1/',
    );
    expect(key.controller!.text, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('setting-field-credential')),
      'sk-relay',
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Will request: https://relay.example/v1/chat/completions'),
      findsOneWidget,
    );

    await _reveal(tester, find.byKey(const ValueKey('fetch-models')));
    await tester.tap(find.byKey(const ValueKey('fetch-models')));
    await tester.pumpAndSettle();
    expect(find.text('gpt-b'), findsOneWidget);
    await tester.tap(find.text('claude-* only'));
    await tester.pumpAndSettle();
    expect(find.text('gpt-b'), findsNothing);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-models')));
    await tester.pumpAndSettle();
    expect(find.text('2 models in list'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('save-settings')));
    await tester.pumpAndSettle();
    final saved = store.profiles.single;
    expect(saved.protocol, 'openai-chat');
    expect(saved.baseUrl, 'https://relay.example');
    expect(saved.credential, 'sk-relay');
    expect(saved.models, ['claude-a', 'claude-c']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets('the API key is required and new profiles are listed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryProfileStore([
      const ConnectionProfile(id: 'p', name: 'Phone', credential: 'k'),
    ]);
    final c = WorkspaceController(
      store: store,
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
      modelCatalogFactory: _catalog,
    );
    await c.initialize();
    await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('New profile'));
    await tester.pumpAndSettle();
    expect(find.text('New profile'), findsOneWidget);
    expect(find.text('Unsaved profile'), findsOneWidget);
    // Switching away from an unsaved profile asks first.
    await tester.tap(find.text('Unsaved profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Phone').last);
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Unsaved profile'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('save-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Enter API Key'), findsOneWidget);
    expect(store.profiles, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets('onboarding saves the model, picks an interface and opens it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _Bridge();
    final store = MemoryProfileStore([
      const ConnectionProfile(
        id: 'remote',
        bridgeUrl: 'https://bridge.example',
        bridgeToken: 'bridge-token',
      ),
    ]);
    final c = WorkspaceController(
      store: store,
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
      modelCatalogFactory: _catalog,
      bridgeFactory: bridge.client,
    );
    await c.initialize();
    await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('onboarding')), findsOneWidget);
    expect(find.text('Connect a model'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('setting-field-credential')),
      'sk-live',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('onboarding-save-model')),
    );
    await tester.tap(find.byKey(const ValueKey('onboarding-save-model')));
    await tester.pumpAndSettle();
    expect(c.connected, isTrue);
    expect(store.profiles.single.credential, 'sk-live');
    expect(
      bridge.requests.where((r) => r.url.path == '/v1/config'),
      hasLength(1),
    );

    await tester.ensureVisible(find.byKey(const ValueKey('start-desktop')));
    await tester.tap(find.byKey(const ValueKey('start-desktop')));
    await tester.pumpAndSettle();
    final create = bridge.requests.lastWhere(
      (r) => r.method == 'POST' && r.url.path == '/v1/sessions',
    );
    expect((jsonDecode(create.body) as Map).containsKey('title'), isFalse);
    expect(c.session?.id, 'new');
    expect(find.byKey(const ValueKey('onboarding')), findsNothing);
    expect(find.textContaining('Session · '), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });

  testWidgets('long-press renames and deletes a session', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bridge = _Bridge()
      ..sessions.addAll([
        {
          'id': 'a',
          'title': 'Alpha',
          'cwd': '/workspace',
          'mode': 'desktop',
          'status': 'idle',
        },
        {
          'id': 'b',
          'title': 'Beta',
          'cwd': '/workspace',
          'mode': 'desktop',
          'status': 'idle',
        },
      ]);
    final c = WorkspaceController(
      store: MemoryProfileStore([
        const ConnectionProfile(
          id: 'remote',
          bridgeUrl: 'https://bridge.example',
          bridgeToken: 'bridge-token',
          credential: 'k',
        ),
      ]),
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
      bridgeFactory: bridge.client,
    );
    await c.initialize();
    await c.connect();
    await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Beta'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('session-rename')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('rename-session-field')),
      'Gamma',
    );
    await tester.tap(find.byKey(const ValueKey('confirm-rename-session')));
    await tester.pumpAndSettle();
    expect(find.text('Gamma'), findsOneWidget);

    await tester.longPress(find.text('Gamma'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('session-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-session')));
    await tester.pumpAndSettle();
    expect(find.text('Gamma'), findsNothing);
    expect(c.sessions.map((s) => s.id), ['a']);
    expect(
      bridge.requests.where((r) => r.method == 'DELETE').single.url.path,
      '/v1/sessions/b',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
}
