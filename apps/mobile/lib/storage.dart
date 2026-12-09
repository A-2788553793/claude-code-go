import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

abstract interface class ProfileStore {
  Future<List<ConnectionProfile>> load();
  Future<String?> selectedId();
  Future<void> save(List<ConnectionProfile> profiles, String selectedId);
}

class DeviceProfileStore implements ProfileStore {
  DeviceProfileStore({FlutterSecureStorage? secure})
    : _secure =
          secure ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
          );
  final FlutterSecureStorage _secure;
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
    return profiles;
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
    for (final profile in profiles) {
      await _secure.write(
        key: '${profile.id}.bridge',
        value: profile.bridgeToken,
      );
      await _secure.write(
        key: '${profile.id}.relay',
        value: profile.credential,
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
