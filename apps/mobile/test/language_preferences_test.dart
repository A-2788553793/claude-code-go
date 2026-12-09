import 'dart:async';
import 'dart:convert';

import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bridge_client_test.dart' show TestSocket;
import 'workspace_controller_test.dart' show TestNative, sessionJson;

class _TrackedProfiles extends MemoryProfileStore {
  _TrackedProfiles(super.profiles);
  int saves = 0;

  @override
  Future<void> save(List<ConnectionProfile> profiles, String selectedId) async {
    saves++;
    await super.save(profiles, selectedId);
  }
}

class _UnreadableLanguage extends MemoryLanguageStore {
  @override
  Future<String?> load() async => throw StateError('unreadable fixture');
}

class _FailedLanguageWrite extends MemoryLanguageStore {
  _FailedLanguageWrite(super.languageCode);

  @override
  Future<void> save(String languageCode) async {
    throw StateError('fixture-private-storage-detail');
  }
}

class _QueuedLanguage extends MemoryLanguageStore {
  final started = <String>[];
  final finished = <String>[];
  final gates = <Completer<void>>[];
  int active = 0;
  int maxActive = 0;

  @override
  Future<void> save(String languageCode) async {
    started.add(languageCode);
    active++;
    if (active > maxActive) maxActive = active;
    final gate = Completer<void>();
    gates.add(gate);
    try {
      await gate.future;
      await super.save(languageCode);
      finished.add(languageCode);
    } finally {
      active--;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<WorkspaceController> initialize(
    LanguageStore language, {
    ProfileStore? profiles,
    TestNative? native,
    BridgeFactory? bridgeFactory,
  }) async {
    final controller = WorkspaceController(
      store: profiles ?? MemoryProfileStore(),
      native: native ?? TestNative(),
      languageStore: language,
      bridgeFactory: bridgeFactory,
    );
    addTearDown(controller.dispose);
    expect(controller.languageCode, 'zh');
    await controller.initialize();
    return controller;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a missing preference defaults to Simplified Chinese', () async {
    final language = MemoryLanguageStore();
    final c = await initialize(language);
    expect(c.initialized, isTrue);
    expect(c.languageCode, 'zh');
    expect(await language.load(), isNull);
  });

  for (final target in ['en', 'zh']) {
    test('saved $target survives a new controller instance', () async {
      final initial = target == 'en' ? 'zh' : 'en';
      final language = MemoryLanguageStore(initial);
      final first = await initialize(language);
      expect(first.languageCode, initial);
      await first.setLanguage(target);
      expect(await language.load(), target);
      final rebuilt = await initialize(language);
      expect(rebuilt.languageCode, target);
    });
  }

  test('invalid stored language values fall back to zh', () async {
    for (final stored in ['', 'fr', 'en-US', 'zh-CN', 'EN']) {
      final c = await initialize(MemoryLanguageStore(stored));
      expect(c.languageCode, 'zh', reason: 'stored value: $stored');
      expect(c.initialized, isTrue);
    }
  });

  test(
    'language read failure still loads profiles and native status',
    () async {
      const profile = ConnectionProfile(
        id: 'retained',
        credential: 'fixture-key',
      );
      final profiles = _TrackedProfiles([profile]);
      final native = TestNative();
      final c = await initialize(
        _UnreadableLanguage(),
        profiles: profiles,
        native: native,
      );
      expect(c.languageCode, 'zh');
      expect(c.profile, same(profile));
      expect(c.profile.credential, 'fixture-key');
      expect(profiles.saves, 0);
      expect(native.calls, containsAll(['capabilities', 'runtimeStatus']));
      expect(c.error, isNull);
    },
  );

  test(
    'unsupported selections leave language and preference unchanged',
    () async {
      final language = MemoryLanguageStore('en');
      final c = await initialize(language);
      await expectLater(c.setLanguage('fr'), throwsArgumentError);
      expect(c.languageCode, 'en');
      expect(await language.load(), 'en');
    },
  );

  test(
    'failed saves roll back without replacing the active workspace',
    () async {
      const profile = ConnectionProfile(
        id: 'retained',
        name: 'My unchanged profile',
        bridgeToken: 'fixture-bridge-token',
        credential: 'fixture-relay-key',
        phoneToken: 'fixture-phone-token',
      );
      final profiles = _TrackedProfiles([profile]);
      final native = TestNative();
      final socket = TestSocket();
      var connections = 0;
      final requestPaths = <String>[];
      final c = await initialize(
        _FailedLanguageWrite('en'),
        profiles: profiles,
        native: native,
        bridgeFactory: (p) {
          connections++;
          return BridgeClient(
            p,
            socketFactory: (_, _) => socket,
            client: MockClient((request) async {
              requestPaths.add(request.url.path);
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
                        'type': 'user_message',
                        'payload': {'text': 'Settings'},
                      },
                      {
                        'seq': 2,
                        'sessionId': 's',
                        'type': 'assistant_message',
                        'payload': {'text': 'Not connected'},
                      },
                    ],
                    'latestSeq': 2,
                  }),
                  200,
                );
              }
              return http.Response('{"ok":true}', 200);
            }),
          );
        },
      );
      await c.connect();
      expect(c.connected, isTrue);
      final client = c.client;
      final timeline = c.timeline;
      final session = c.session;
      final savedProfiles = c.profiles;
      final requestCount = requestPaths.length;
      final nativeCalls = List<String>.of(native.calls);
      final change = c.setLanguage('zh');
      expect(
        c.languageCode,
        'zh',
        reason: 'UI changes before storage finishes',
      );
      await change;
      expect(c.languageCode, 'en');
      expect(
        c.error,
        'Language preference could not be saved. Please try again.',
      );
      expect(c.error, isNot(contains('fixture-private-storage-detail')));
      expect(c.profile, same(profile));
      expect(c.profiles, same(savedProfiles));
      expect(c.profile.bridgeToken, 'fixture-bridge-token');
      expect(c.profile.credential, 'fixture-relay-key');
      expect(c.profile.phoneToken, 'fixture-phone-token');
      expect(c.session, same(session));
      expect(c.timeline, same(timeline));
      expect(c.timeline!.entries.map((entry) => entry.text), [
        'Settings',
        'Not connected',
      ]);
      expect(c.client, same(client));
      expect(c.connected, isTrue);
      expect(requestPaths, hasLength(requestCount));
      expect(connections, 1);
      expect(native.calls, nativeCalls);
      expect(profiles.saves, 0);
      await c.disconnect();
    },
  );

  test('rapid en then zh writes are serialized in selection order', () async {
    final language = _QueuedLanguage();
    final c = await initialize(language);
    final first = c.setLanguage('en');
    expect(c.languageCode, 'en');
    final second = c.setLanguage('zh');
    expect(c.languageCode, 'zh');
    await Future<void>.delayed(Duration.zero);
    expect(language.started, ['en']);
    expect(language.active, 1);
    language.gates.single.complete();
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(language.started, ['en', 'zh']);
    language.gates.last.complete();
    await second;
    expect(language.finished, ['en', 'zh']);
    expect(language.maxActive, 1);
    expect(await language.load(), 'zh');
    expect(c.languageCode, 'zh');
  });

  test(
    'latest failed write rolls back to the last successful language',
    () async {
      final language = _QueuedLanguage();
      final c = await initialize(language);
      final first = c.setLanguage('en');
      final second = c.setLanguage('zh');
      await Future<void>.delayed(Duration.zero);
      language.gates.single.complete();
      await first;
      await Future<void>.delayed(Duration.zero);
      language.gates.last.completeError(StateError('last write failed'));
      await second;
      expect(language.finished, ['en']);
      expect(await language.load(), 'en');
      expect(c.languageCode, 'en');
      expect(c.error, contains('Language preference'));
    },
  );

  test(
    'a stale failed write does not override a newer language selection',
    () async {
      final language = _QueuedLanguage();
      final c = await initialize(language);
      final first = c.setLanguage('en');
      final second = c.setLanguage('zh');
      await Future<void>.delayed(Duration.zero);
      language.gates.single.completeError(StateError('stale write failed'));
      await first;
      await Future<void>.delayed(Duration.zero);
      expect(c.languageCode, 'zh');
      language.gates.last.complete();
      await second;
      expect(await language.load(), 'zh');
      expect(c.error, isNull);
    },
  );

  test(
    'device store persists only the language key and reads it back',
    () async {
      const originalProfiles = '[{"id":"fixture"}]';
      SharedPreferences.setMockInitialValues({
        'profiles.v1': originalProfiles,
        'profile.selected.v1': 'fixture',
        'other.preference': 'untouched',
      });
      expect(await DeviceLanguageStore().load(), isNull);
      await DeviceLanguageStore().save('en');
      expect(await DeviceLanguageStore().load(), 'en');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceLanguageStore.preferenceKey), 'en');
      expect(prefs.getString('profiles.v1'), originalProfiles);
      expect(prefs.getString('profile.selected.v1'), 'fixture');
      expect(prefs.getString('other.preference'), 'untouched');
      final first = await initialize(DeviceLanguageStore());
      expect(first.languageCode, 'en');
      await first.setLanguage('zh');
      final rebuilt = await initialize(DeviceLanguageStore());
      expect(rebuilt.languageCode, 'zh');
      expect(prefs.getString(DeviceLanguageStore.preferenceKey), 'zh');
    },
  );

  test(
    'device store rejects unsupported language without overwriting',
    () async {
      SharedPreferences.setMockInitialValues({
        DeviceLanguageStore.preferenceKey: 'en',
      });
      await expectLater(DeviceLanguageStore().save('ja'), throwsArgumentError);
      expect(await DeviceLanguageStore().load(), 'en');
    },
  );

  test('a malformed platform preference falls back to Chinese', () async {
    SharedPreferences.setMockInitialValues({
      DeviceLanguageStore.preferenceKey: 42,
    });
    final c = await initialize(DeviceLanguageStore());
    expect(c.languageCode, 'zh');
    expect(c.initialized, isTrue);
  });
}
