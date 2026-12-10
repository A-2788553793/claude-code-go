import 'dart:async';
import 'dart:convert';

import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/native_gateway.dart';
import 'package:claude_code_go/runtime_bootstrap.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class ManagedNative implements NativeGateway {
  final stream = StreamController<JsonMap>.broadcast(sync: true);
  final calls = <String>[];
  final arguments = <JsonMap?>[];
  JsonMap bootstrap = {'state': 'not_installed', 'progress': 0.0};
  JsonMap runtime = {'state': 'stopped', 'running': false, 'healthy': false};
  bool readyOnStart = false, failInstall = false;
  @override
  Stream<JsonMap> get events => stream.stream;
  void installation(String state, {double progress = 0}) {
    bootstrap = {
      'state': state,
      'phase': state,
      'progress': progress,
      'bytes': 1024,
      'totalBytes': 4096,
      'requiredBytes': 8192,
      'availableBytes': 16384,
      if (state == 'ready') 'installedVersion': '0.2.0',
      if (state == 'error') 'errorCode': 'ARCHIVE_CHECKSUM',
    };
    stream.add({'type': 'bootstrap', 'payload': bootstrap});
  }

  void healthy() {
    runtime = {'state': 'running', 'running': true, 'healthy': true};
    stream.add({'type': 'runtime', 'payload': runtime});
  }

  @override
  Future<JsonMap> invoke(String method, [JsonMap? args]) async {
    calls.add(method);
    arguments.add(args);
    switch (method) {
      case 'capabilities':
        return {'platform': 'test'};
      case 'runtimeStatus':
        return {...runtime, 'bootstrap': bootstrap};
      case 'runtimeInstallStatus':
        return {'bootstrap': bootstrap};
      case 'installManagedRuntime':
        installation(failInstall ? 'error' : 'checking');
        return {'bootstrap': bootstrap};
      case 'cancelRuntimeInstall':
        installation('cancelled');
        return {'bootstrap': bootstrap};
      case 'startManagedRuntime':
        runtime = {'state': 'starting', 'running': true, 'healthy': false};
        if (readyOnStart) healthy();
        return {...runtime, 'bootstrap': bootstrap};
      default:
        return {};
    }
  }
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  expect(
    condition(),
    isTrue,
    reason: 'Expected asynchronous runtime transition',
  );
}

void main() {
  test(
    'automatic startup preference persists without changing credentials',
    () async {
      final native = ManagedNative();
      final store = MemoryProfileStore([
        const ConnectionProfile(
          id: 'p',
          managedRuntime: true,
          bridgeToken: 'b',
          phoneToken: 'p',
          credential: 'keep',
        ),
      ]);
      final c = WorkspaceController(
        store: store,
        native: native,
        languageStore: MemoryLanguageStore(),
      );
      await c.initialize();
      await c.setAutoStartRuntime(true);
      expect((await store.load()).single.autoStartRuntime, isTrue);
      await c.setAutoStartRuntime(false);
      final saved = (await store.load()).single;
      expect(saved.autoStartRuntime, isFalse);
      expect(saved.bridgeToken, 'b');
      expect(saved.phoneToken, 'p');
      expect(saved.credential, 'keep');
      expect(native.calls, isNot(contains('startManagedRuntime')));
      c.dispose();
      await native.stream.close();
    },
  );

  test(
    'legacy data defaults to opt-in and secrets stay out of public JSON',
    () {
      final old = ConnectionProfile.fromJson(
        {'id': 'legacy', 'bridgeUrl': 'https://remote.example'},
        bridgeToken: 'b',
        credential: 'c',
        phoneToken: 'p',
      );
      expect(old.managedRuntime, isFalse);
      expect(old.autoStartRuntime, isFalse);
      final managed = old.copyWith(
        managedRuntime: true,
        autoStartRuntime: true,
      );
      final restored = ConnectionProfile.fromJson(managed.toPublicJson());
      expect(restored.managedRuntime, isTrue);
      expect(restored.autoStartRuntime, isTrue);
      expect(
        jsonEncode(managed.toPublicJson()),
        isNot(contains('bridgeToken')),
      );
      expect(managed.credential, 'c');
      expect(managed.phoneToken, 'p');
      expect(
        const ConnectionProfile(id: 'default').bridgeConfig()['baseUrl'],
        'https://api.anthropic.com',
      );
    },
  );
  test('notification permission is requested before installing', () async {
    final native = ManagedNative()..readyOnStart = true;
    final c = WorkspaceController(
      store: MemoryProfileStore(),
      native: native,
      languageStore: MemoryLanguageStore('en'),
      managedPollInterval: const Duration(milliseconds: 1),
      bridgeFactory: (_) => throw StateError('no bridge in this test'),
    );
    await c.initialize();
    final install = c.installAndStartManagedRuntime();
    await until(() => native.calls.contains('installManagedRuntime'));
    final permission = native.calls.indexOf('requestNotificationPermission');
    expect(permission, isNonNegative);
    expect(permission, lessThan(native.calls.indexOf('installManagedRuntime')));
    native.installation('ready', progress: 1);
    await install;
    c.dispose();
    await native.stream.close();
  });
  test('bootstrap progress rejects non-finite values and clamps bounds', () {
    expect(RuntimeBootstrap({'progress': double.nan}).progress, isNull);
    expect(RuntimeBootstrap({'progress': 2}).progress, 1);
    expect(RuntimeBootstrap({'progress': -1}).progress, 0);
  });
  test(
    'install waits for native health, preserves model and generates independent secrets once',
    () async {
      final native = ManagedNative();
      const before = ConnectionProfile(
        id: 'p',
        baseUrl: 'https://relay.example',
        credential: 'model-secret',
        model: 'custom-model',
      );
      final store = MemoryProfileStore([before]);
      var healthRequests = 0, configurations = 0;
      final c = WorkspaceController(
        store: store,
        native: native,
        languageStore: MemoryLanguageStore(),
        managedPollInterval: const Duration(milliseconds: 2),
        bridgeFactory: (p) => BridgeClient(
          p,
          client: MockClient((request) async {
            final bearer = p.bridgeToken;
            expect(request.headers['Authorization'], 'Bearer $bearer');
            if (request.url.path == '/v1/health') {
              healthRequests++;
              return http.Response('{"ok":true}', 200);
            }
            if (request.url.path == '/v1/config') configurations++;
            return http.Response('{"sessions":[]}', 200);
          }),
        ),
      );
      await c.initialize();
      final first = c.installAndStartManagedRuntime();
      await until(() => native.calls.contains('installManagedRuntime'));
      await c.installAndStartManagedRuntime();
      expect(
        native.calls.where((s) => s == 'installManagedRuntime'),
        hasLength(1),
      );
      expect(c.profile.bridgeToken, isEmpty);
      native.installation('extracting', progress: .25);
      expect(c.bootstrap.progress, .25);
      expect(c.runtime.containsKey('payload'), isFalse);
      native.installation('verifying', progress: .8);
      native.installation('ready', progress: 1);
      await until(() => native.calls.contains('startManagedRuntime'));
      expect(healthRequests, 0);
      expect(c.connected, isFalse);
      expect(c.runtime['state'], 'starting');
      expect(c.runtime['healthy'], isFalse);
      final token = c.profile.bridgeToken, phone = c.profile.phoneToken;
      expect(token, hasLength(64));
      expect(phone, hasLength(64));
      expect(token, isNot(phone));
      expect(c.profile.credential, before.credential);
      expect(c.profile.model, before.model);
      expect(c.profile.baseUrl, before.baseUrl);
      expect(c.profile.bridgeConfig()['baseUrl'], before.baseUrl);
      expect(c.profile.managedRuntime && c.profile.autoStartRuntime, isTrue);
      expect(native.calls, isNot(contains('startPhoneRpc')));
      final args =
          native.arguments[native.calls.indexOf('startManagedRuntime')]!;
      expect(args.keys.toSet(), {
        'bridgeToken',
        'phoneRpcToken',
        'port',
        'phoneRpcPort',
      });
      native.healthy();
      await first;
      expect(c.connected, isTrue);
      expect(healthRequests, 1);
      expect(configurations, 1);
      await c.startManagedRuntime();
      expect(c.profile.bridgeToken, token);
      expect(c.profile.phoneToken, phone);
      expect(
        native.calls.where((s) => s == 'startManagedRuntime'),
        hasLength(1),
      );
      native.stream.add({
        'type': 'runtime',
        'payload': {'state': 'exited', 'running': false},
      });
      await until(() => !c.connected);
      expect(c.runtime['healthy'], isFalse);
      c.dispose();
      await native.stream.close();
    },
  );
  for (final fail in [false, true]) {
    test(
      fail
          ? 'install failure retains profile and supports retry'
          : 'cancel retains profile and does not auto-start',
      () async {
        final native = ManagedNative()..failInstall = fail;
        final c = WorkspaceController(
          store: MemoryProfileStore([
            const ConnectionProfile(id: 'p', credential: 'keep'),
          ]),
          native: native,
          languageStore: MemoryLanguageStore(),
          managedPollInterval: const Duration(milliseconds: 2),
        );
        await c.initialize();
        final task = c.installAndStartManagedRuntime();
        await until(() => native.calls.contains('installManagedRuntime'));
        if (!fail) await c.cancelRuntimeInstall();
        await task;
        expect(c.bootstrap.state, fail ? 'error' : 'cancelled');
        expect(c.error, fail ? isNotNull : isNull);
        expect(c.profile.managedRuntime, isFalse);
        expect(c.profile.bridgeToken, isEmpty);
        expect(c.profile.phoneToken, isEmpty);
        expect(c.profile.credential, 'keep');
        expect(native.calls, isNot(contains('startManagedRuntime')));
        native.failInstall = false;
        final retry = c.installAndStartManagedRuntime();
        await until(
          () =>
              native.calls.where((s) => s == 'installManagedRuntime').length ==
              2,
        );
        await c.cancelRuntimeInstall();
        await retry;
        c.dispose();
        await native.stream.close();
      },
    );
  }
  test(
    'only opted-in managed profiles restore automatically and keep tokens',
    () async {
      for (final profile in [
        const ConnectionProfile(
          id: 'remote',
          bridgeUrl: 'https://bridge.example',
          bridgeToken: 'b',
          autoStartRuntime: true,
        ),
        const ConnectionProfile(
          id: 'manual',
          bridgeToken: 'b',
          phoneToken: 'p',
        ),
        const ConnectionProfile(
          id: 'off',
          managedRuntime: true,
          bridgeToken: 'b',
          phoneToken: 'p',
        ),
        const ConnectionProfile(
          id: 'on',
          managedRuntime: true,
          autoStartRuntime: true,
          bridgeToken: 'b',
          phoneToken: 'p',
        ),
      ]) {
        final native = ManagedNative()..readyOnStart = true;
        native.bootstrap = {'state': 'ready'};
        var clients = 0;
        final c = WorkspaceController(
          store: MemoryProfileStore([profile]),
          native: native,
          languageStore: MemoryLanguageStore(),
          bridgeFactory: (p) {
            clients++;
            return BridgeClient(
              p,
              client: MockClient(
                (request) async => http.Response(
                  request.url.path == '/v1/health'
                      ? '{"ok":true}'
                      : '{"sessions":[]}',
                  200,
                ),
              ),
            );
          },
        );
        await c.initialize();
        expect(clients, profile.id == 'on' ? 1 : 0);
        expect(
          native.calls.where((s) => s == 'startManagedRuntime').length,
          profile.id == 'on' ? 1 : 0,
        );
        expect(c.profile.bridgeToken, 'b');
        if (profile.id == 'on') expect(c.profile.phoneToken, 'p');
        c.dispose();
        await native.stream.close();
      }
    },
  );
  test(
    'timeout never marks connected and retry does not spawn twice',
    () async {
      final native = ManagedNative();
      native.bootstrap = {'state': 'ready'};
      var clients = 0;
      final c = WorkspaceController(
        store: MemoryProfileStore([const ConnectionProfile(id: 'p')]),
        native: native,
        languageStore: MemoryLanguageStore(),
        managedStartupTimeout: const Duration(milliseconds: 12),
        managedPollInterval: const Duration(milliseconds: 2),
        bridgeFactory: (_) {
          clients++;
          throw StateError('Must wait for health');
        },
      );
      await c.initialize();
      await c.installAndStartManagedRuntime();
      expect(c.error, contains('timed out'));
      expect(c.connected, isFalse);
      expect(clients, 0);
      await c.startManagedRuntime();
      expect(
        native.calls.where((s) => s == 'startManagedRuntime'),
        hasLength(1),
      );
      c.dispose();
      await native.stream.close();
    },
  );
  test(
    'native healthy is insufficient when authenticated HTTP health fails',
    () async {
      final native = ManagedNative()..readyOnStart = true;
      native.bootstrap = {'state': 'ready'};
      var sessions = 0;
      final c = WorkspaceController(
        store: MemoryProfileStore(),
        native: native,
        languageStore: MemoryLanguageStore(),
        bridgeFactory: (p) => BridgeClient(
          p,
          client: MockClient((request) async {
            if (request.url.path == '/v1/sessions') sessions++;
            return http.Response('{"ok":false}', 200);
          }),
        ),
      );
      await c.initialize();
      await c.installAndStartManagedRuntime();
      expect(c.connected, isFalse);
      expect(sessions, 0);
      expect(c.error, isNotNull);
      c.dispose();
      await native.stream.close();
    },
  );
}
