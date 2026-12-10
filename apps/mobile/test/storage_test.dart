import 'dart:convert';

import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'workspace_controller_test.dart' show TestNative;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('per-install runtime tokens (2.7)', () {
    const a = ConnectionProfile(
      id: 'a',
      managedRuntime: true,
      bridgeToken: 'bridge-a',
      phoneToken: 'phone-a',
    );
    const b = ConnectionProfile(
      id: 'b',
      managedRuntime: true,
      bridgeToken: 'bridge-b',
      phoneToken: 'phone-b',
    );
    const remote = ConnectionProfile(
      id: 'r',
      bridgeUrl: 'https://remote.example',
      bridgeToken: 'remote-token',
    );

    test('the selected managed profile wins, remote tokens stay', () {
      expect(installTokens([a, b, remote], 'b'), (
        bridge: 'bridge-b',
        phone: 'phone-b',
      ));
      expect(installTokens([remote, a, b], 'r'), (
        bridge: 'bridge-a',
        phone: 'phone-a',
      ));
      expect(installTokens([remote]), (bridge: '', phone: ''));
      final shared = withInstallTokens([
        a,
        b,
        remote,
      ], installTokens([a, b, remote], 'a'));
      expect(shared.map((p) => p.bridgeToken), [
        'bridge-a',
        'bridge-a',
        'remote-token',
      ]);
      expect(shared[1].phoneToken, 'phone-a');
    });

    test('the device store migrates per-profile tokens once', () async {
      SharedPreferences.setMockInitialValues({
        'profiles.v1': jsonEncode([
          a.toPublicJson(),
          b.toPublicJson(),
          remote.toPublicJson(),
        ]),
        'profile.selected.v1': 'b',
      });
      final secure = <String, String>{
        'a.bridge': 'bridge-a',
        'a.phone': 'phone-a',
        'a.relay': 'key-a',
        'b.bridge': 'bridge-b',
        'b.phone': 'phone-b',
        'r.bridge': 'remote-token',
      };
      FlutterSecureStorage.setMockInitialValues(secure);
      final store = DeviceProfileStore();
      final loaded = await store.load();
      expect(loaded.map((p) => p.bridgeToken), [
        'bridge-b',
        'bridge-b',
        'remote-token',
      ]);
      expect(loaded.first.phoneToken, 'phone-b');
      expect(loaded.first.credential, 'key-a');
      const storage = FlutterSecureStorage();
      expect(
        await storage.read(key: DeviceProfileStore.installBridgeKey),
        'bridge-b',
      );
      expect(
        await storage.read(key: DeviceProfileStore.installPhoneKey),
        'phone-b',
      );

      await store.save(loaded, 'a');
      // Managed profiles no longer keep their own copies.
      expect(await storage.read(key: 'a.bridge'), isNull);
      expect(await storage.read(key: 'b.phone'), isNull);
      expect(await storage.read(key: 'r.bridge'), 'remote-token');
      final reloaded = await DeviceProfileStore().load();
      expect(reloaded.map((p) => p.bridgeToken), [
        'bridge-b',
        'bridge-b',
        'remote-token',
      ]);
    });

    test(
      'switching managed profiles keeps the running runtime token',
      () async {
        final store = MemoryProfileStore([a, b]);
        store.selected = 'a';
        final c = WorkspaceController(
          store: store,
          native: TestNative(),
          languageStore: MemoryLanguageStore('en'),
        );
        await c.initialize();
        expect(c.profiles.map((p) => p.bridgeToken), ['bridge-a', 'bridge-a']);
        await c.selectProfile(c.profiles.last);
        expect(c.profile.id, 'b');
        expect(c.profile.bridgeToken, 'bridge-a');
        expect(c.profile.phoneToken, 'phone-a');
        // A new managed profile saved without tokens joins the install pair.
        await c.saveProfile(
          const ConnectionProfile(id: 'c', managedRuntime: true),
        );
        expect(c.profile.bridgeToken, 'bridge-a');
        expect(
          store.profiles.firstWhere((p) => p.id == 'c').phoneToken,
          'phone-a',
        );
        c.dispose();
      },
    );
  });
}
