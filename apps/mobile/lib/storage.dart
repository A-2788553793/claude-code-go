import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

abstract interface class ProfileStore {
  Future<List<ConnectionProfile>> load();
  Future<String?> selectedId();
  Future<void> save(List<ConnectionProfile> profiles, String selectedId);
}

typedef RuntimeTokens = ({String bridge, String phone});

/// The token pair of the built-in runtime: taken from the selected managed
/// profile, else the first managed profile that has one.
RuntimeTokens installTokens(
  List<ConnectionProfile> profiles, [
  String? selectedId,
]) {
  final managed = [
    for (final p in profiles)
      if (p.managedRuntime && p.bridgeToken.isNotEmpty) p,
  ];
  if (managed.isEmpty) return (bridge: '', phone: '');
  final source = managed.firstWhere(
    (p) => p.id == selectedId,
    orElse: () => managed.first,
  );
  return (bridge: source.bridgeToken, phone: source.phoneToken);
}

/// Gives every managed profile the install-wide [tokens]; others keep theirs.
List<ConnectionProfile> withInstallTokens(
  List<ConnectionProfile> profiles,
  RuntimeTokens tokens,
) => [
  for (final p in profiles)
    if (p.managedRuntime && tokens.bridge.isNotEmpty)
      p.copyWith(bridgeToken: tokens.bridge, phoneToken: tokens.phone)
    else
      p,
];

class DeviceProfileStore implements ProfileStore {
  DeviceProfileStore({FlutterSecureStorage? secure})
    : _secure =
          secure ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
          );
  final FlutterSecureStorage _secure;

  /// Secure keys of the single built-in runtime's tokens. There is one
  /// runtime per installation, so every managed profile shares them (2.7).
  static const installBridgeKey = 'runtime.bridge',
      installPhoneKey = 'runtime.phone';

  @override
  Future<List<ConnectionProfile>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('profiles.v1');
    if (raw == null) return [];
    final profiles = <ConnectionProfile>[];
    for (final value in jsonDecode(raw) as List) {
      final data = objectMap(value);
      final id = data['id'] as String;
      profiles.add(
        ConnectionProfile.fromJson(
          data,
          bridgeToken: await _secure.read(key: '$id.bridge') ?? '',
          credential: await _secure.read(key: '$id.relay') ?? '',
          phoneToken: await _secure.read(key: '$id.phone') ?? '',
        ),
      );
    }
    var tokens = (
      bridge: await _secure.read(key: installBridgeKey) ?? '',
      phone: await _secure.read(key: installPhoneKey) ?? '',
    );
    if (tokens.bridge.isEmpty) {
      // Migration from per-profile tokens: keep the pair the runtime most
      // likely runs with (the selected managed profile first).
      tokens = installTokens(profiles, prefs.getString('profile.selected.v1'));
      if (tokens.bridge.isNotEmpty) {
        await _secure.write(key: installBridgeKey, value: tokens.bridge);
        await _secure.write(key: installPhoneKey, value: tokens.phone);
      }
    }
    return withInstallTokens(profiles, tokens);
  }

  @override
  Future<String?> selectedId() async =>
      (await SharedPreferences.getInstance()).getString('profile.selected.v1');
  @override
  Future<void> save(List<ConnectionProfile> profiles, String selectedId) async {
    final prefs = await SharedPreferences.getInstance();
    final old = prefs.getString('profiles.v1');
    final previous = old == null
        ? <String>[]
        : (jsonDecode(old) as List)
              .map((value) => objectMap(value)['id'] as String)
              .toList();
    final tokens = installTokens(profiles, selectedId);
    if (tokens.bridge.isNotEmpty) {
      await _secure.write(key: installBridgeKey, value: tokens.bridge);
      await _secure.write(key: installPhoneKey, value: tokens.phone);
    }
    for (final profile in profiles) {
      await _secure.write(
        key: '${profile.id}.relay',
        value: profile.credential,
      );
      if (profile.managedRuntime) {
        // Managed profiles read the install-wide pair instead.
        await _secure.delete(key: '${profile.id}.bridge');
        await _secure.delete(key: '${profile.id}.phone');
        continue;
      }
      await _secure.write(
        key: '${profile.id}.bridge',
        value: profile.bridgeToken,
      );
      await _secure.write(
        key: '${profile.id}.phone',
        value: profile.phoneToken,
      );
    }
    for (final id in previous.where((id) => !profiles.any((p) => p.id == id))) {
      for (final key in ['bridge', 'relay', 'phone']) {
        await _secure.delete(key: '$id.$key');
      }
    }
    await prefs.setString(
      'profiles.v1',
      jsonEncode(profiles.map((p) => p.toPublicJson()).toList()),
    );
    await prefs.setString('profile.selected.v1', selectedId);
  }
}

/// Global interface language is independent of connection profiles and secrets.
abstract interface class LanguageStore {
  Future<String?> load();
  Future<void> save(String languageCode);
}

class DeviceLanguageStore implements LanguageStore {
  static const preferenceKey = 'app.language.v1';

  @override
  Future<String?> load() async =>
      (await SharedPreferences.getInstance()).getString(preferenceKey);

  @override
  Future<void> save(String languageCode) async {
    if (languageCode != 'zh' && languageCode != 'en') {
      throw ArgumentError.value(languageCode, 'languageCode');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(preferenceKey, languageCode)) {
      throw StateError('Language preference write failed.');
    }
  }
}

class MemoryLanguageStore implements LanguageStore {
  MemoryLanguageStore([this.languageCode]);
  String? languageCode;

  @override
  Future<String?> load() async => languageCode;

  @override
  Future<void> save(String languageCode) async {
    this.languageCode = languageCode;
  }
}

/// In-memory adapter for widget tests and embedders, never used by production.
class MemoryProfileStore implements ProfileStore {
  MemoryProfileStore([this.profiles = const []]);
  List<ConnectionProfile> profiles;
  String? selected;
  @override
  Future<List<ConnectionProfile>> load() async => profiles;
  @override
  Future<String?> selectedId() async => selected;
  @override
  Future<void> save(List<ConnectionProfile> profiles, String selectedId) async {
    this.profiles = List.of(profiles);
    selected = selectedId;
  }
}

String _recentKey(ConnectionProfile p) =>
    'recent.${p.id}.${p.protocol}.${normalizeBaseUrl(p.baseUrl)}';
Future<List<String>> recentModels(ConnectionProfile p) async =>
    (await SharedPreferences.getInstance()).getStringList(_recentKey(p)) ?? [];
Future<void> rememberModel(ConnectionProfile p, String model) async {
  final list = {model, ...await recentModels(p)}.take(3).toList();
  await (await SharedPreferences.getInstance()).setStringList(
    _recentKey(p),
    list,
  );
}
