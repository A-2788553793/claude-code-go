import 'dart:convert';

import 'package:claude_code_go/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('base URLs drop trailing slashes and a trailing /v1', () {
    expect(
      normalizeBaseUrl(' https://relay.example/v1/ '),
      'https://relay.example',
    );
    expect(
      normalizeBaseUrl('https://relay.example/V1//'),
      'https://relay.example',
    );
    expect(
      normalizeBaseUrl('https://relay.example/v1/v1'),
      'https://relay.example',
    );
    expect(
      normalizeBaseUrl('https://relay.example/api/v1'),
      'https://relay.example/api',
    );
    expect(
      normalizeBaseUrl('https://relay.example/v10'),
      'https://relay.example/v10',
    );
    expect(normalizeBaseUrl(''), '');
  });

  test('request preview follows the protocol and official defaults', () {
    expect(
      upstreamRequestUrl('https://relay.example/v1', 'anthropic'),
      'https://relay.example/v1/messages',
    );
    expect(
      upstreamRequestUrl('https://relay.example/', 'openai-chat'),
      'https://relay.example/v1/chat/completions',
    );
    expect(
      upstreamRequestUrl('https://relay.example', 'openai-responses'),
      'https://relay.example/v1/responses',
    );
    expect(upstreamRequestUrl('', 'anthropic'), '$officialBaseUrl/v1/messages');
    expect(
      upstreamRequestUrl(' ', 'openai-chat'),
      '$officialOpenAiBaseUrl/v1/chat/completions',
    );
  });

  test('profile JSON round-trips protocol, models and helper model', () {
    const profile = ConnectionProfile(
      id: 'p',
      name: 'Relay',
      baseUrl: 'https://relay.example',
      protocol: 'openai-responses',
      authType: 'bearer',
      credential: 'secret-key',
      model: 'gpt-x',
      smallModel: 'gpt-mini',
      models: ['gpt-x', 'gpt-mini'],
      defaultMode: SessionMode.cli,
      managedRuntime: true,
    );
    final json = jsonDecode(jsonEncode(profile.toPublicJson())) as Map;
    expect(json.containsKey('credential'), isFalse);
    expect(jsonEncode(json), isNot(contains('secret-key')));
    final restored = ConnectionProfile.fromJson(
      json.cast<String, dynamic>(),
      credential: 'secret-key',
    );
    expect(restored.toPublicJson(), profile.toPublicJson());
    expect(restored.protocol, 'openai-responses');
    expect(restored.models, ['gpt-x', 'gpt-mini']);
    expect(restored.smallModel, 'gpt-mini');
    expect(restored.defaultMode, SessionMode.cli);
    expect(restored.credential, 'secret-key');
  });

  test('older stored profiles get safe defaults', () {
    final legacy = ConnectionProfile.fromJson({
      'id': 'old',
      'baseUrl': 'https://api.anthropic.com',
      'authType': 'api-key',
      'model': 'claude-sonnet-4-5',
      'protocol': 'unknown',
      'models': ['ok', 3, ''],
    });
    expect(legacy.protocol, 'anthropic');
    expect(legacy.smallModel, '');
    expect(legacy.models, ['ok']);
    expect(legacy.defaultMode, SessionMode.desktop);
    expect(const ConnectionProfile(id: 'new').model, defaultModel);
  });

  test('bridge config matches PUT /v1/config', () {
    const anthropic = ConnectionProfile(
      id: 'a',
      baseUrl: 'https://relay.example/v1/',
      credential: ' key ',
      model: 'claude-x',
    );
    expect(anthropic.bridgeConfig(), {
      'baseUrl': 'https://relay.example',
      'protocol': 'anthropic',
      'authType': 'api-key',
      'credential': 'key',
      'model': 'claude-x',
      'permissionMode': 'default',
      'localForward': true,
      'confirmPhone': true,
    });
    final openAi = anthropic.copyWith(
      baseUrl: '',
      protocol: 'openai-chat',
      smallModel: 'mini',
    );
    expect(openAi.bridgeConfig()['baseUrl'], officialOpenAiBaseUrl);
    expect(openAi.bridgeConfig()['authType'], 'bearer');
    expect(openAi.bridgeConfig()['smallModel'], 'mini');
  });

  test('sessions without a real title are labelled by creation time', () {
    for (final title in ['', 'New session', 'Untitled session']) {
      expect(
        GoSession(
          id: 's',
          title: title,
          cwd: '/',
          mode: SessionMode.desktop,
          status: 'idle',
        ).hasTitle,
        isFalse,
      );
    }
    final created = DateTime(2026, 3, 7, 9, 5);
    final session = GoSession.fromJson({
      'id': 's',
      'title': '',
      'autoTitle': true,
      'cwd': '/w',
      'mode': 'cli',
      'status': 'idle',
      'createdAt': created.toUtc().toIso8601String(),
    });
    expect(session.autoTitle, isTrue);
    expect(session.createdLabel, '03-07 09:05');
    expect(session.withStatus('running').createdLabel, '03-07 09:05');
  });
}
