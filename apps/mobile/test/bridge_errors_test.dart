import 'dart:convert';

import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/bridge_errors.dart';
import 'package:claude_code_go/l10n/translations.dart';
import 'package:claude_code_go/model_catalog.dart';
import 'package:claude_code_go/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _profile = ConnectionProfile(
  id: 'p',
  bridgeUrl: 'http://127.0.0.1:8765',
  bridgeToken: 'token',
);

void main() {
  test('every mapped code and catalog failure has a Chinese translation', () {
    for (final template in [
      ...bridgeErrorTemplates.values,
      invalidFieldTemplate,
      ...bridgeFieldLabels.values,
      for (final failure in ModelCatalogFailure.values)
        ModelCatalogException(failure).template,
    ]) {
      expect(zhTranslations[template], isNotNull, reason: template);
    }
  });

  test('known codes are localized instead of the raw English message', () {
    expect(
      localizeBridgeError(
        'zh',
        message: 'Submit profile credentials before starting an executor',
        code: 'CONFIG_REQUIRED',
      ),
      '尚未配置模型连接。请在设置中填写 API Key 后重新连接。',
    );
    expect(
      localizeBridgeError(
        'en',
        message: 'Session does not exist',
        code: 'SESSION_NOT_FOUND',
      ),
      'This session no longer exists. Refresh the session list.',
    );
  });

  test('VALIDATION_ERROR names the field in the current language', () {
    expect(
      localizeBridgeError(
        'zh',
        message: 'Request failed schema validation (baseUrl)',
        code: 'VALIDATION_ERROR',
        field: 'baseUrl',
      ),
      'API 地址无效，请检查后重试。',
    );
    expect(
      localizeBridgeError(
        'en',
        message: 'Request failed schema validation (credential)',
        code: 'VALIDATION_ERROR',
        field: 'credential',
      ),
      'API key is invalid. Check it and try again.',
    );
    // Unknown fields are shown verbatim; nested paths use their root.
    expect(
      localizeBridgeError(
        'en',
        message: '',
        code: 'VALIDATION_ERROR',
        field: 'mystery',
      ),
      'mystery is invalid. Check it and try again.',
    );
    expect(
      localizeBridgeError(
        'zh',
        message: '',
        code: 'VALIDATION_ERROR',
        field: 'model.0',
      ),
      '模型无效，请检查后重试。',
    );
    expect(
      localizeBridgeError('zh', message: '', code: 'VALIDATION_ERROR'),
      '请求内容无效，已被拒绝。',
    );
  });

  test('unknown codes fall back to the original message', () {
    expect(
      localizeBridgeError('zh', message: 'Something odd', code: 'NEW_CODE'),
      'Something odd',
    );
    expect(
      describeError('zh', const BridgeException('Bridge is not ready.')),
      'Bridge 尚未就绪。',
    );
  });

  test('BridgeClient keeps code, field and status of error bodies', () async {
    final client = BridgeClient(
      _profile,
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {
              'code': 'VALIDATION_ERROR',
              'message': 'Request failed schema validation (model)',
              'field': 'model',
            },
          }),
          400,
        ),
      ),
    );
    await expectLater(
      client.configure(),
      throwsA(
        isA<BridgeException>()
            .having((e) => e.code, 'code', 'VALIDATION_ERROR')
            .having((e) => e.field, 'field', 'model')
            .having((e) => e.statusCode, 'statusCode', 400),
      ),
    );
    client.dispose();
  });

  test('session requests match the Bridge contract', () async {
    final requests = <http.Request>[];
    final client = BridgeClient(
      _profile,
      client: MockClient((request) async {
        requests.add(request);
        if (request.method == 'DELETE') {
          return http.Response('{"ok":true}', 200);
        }
        return http.Response(
          jsonEncode({
            'id': 's',
            'title': request.method == 'PATCH' ? 'Renamed' : '',
            'autoTitle': request.method == 'POST',
            'cwd': '/workspace',
            'mode': 'desktop',
            'status': 'idle',
          }),
          request.method == 'POST' ? 201 : 200,
        );
      }),
    );
    final created = await client.createSession(
      '  ',
      '/workspace',
      SessionMode.desktop,
    );
    expect(jsonDecode(requests.last.body), {
      'cwd': '/workspace',
      'mode': 'desktop',
    });
    expect(created.autoTitle, isTrue);
    expect(created.hasTitle, isFalse);

    await client.createSession(' Named ', '/workspace', SessionMode.cli);
    expect(jsonDecode(requests.last.body)['title'], 'Named');

    final renamed = await client.renameSession('s', ' Renamed ');
    expect(requests.last.method, 'PATCH');
    expect(requests.last.url.path, '/v1/sessions/s');
    expect(jsonDecode(requests.last.body), {'title': 'Renamed'});
    expect(renamed.title, 'Renamed');

    await client.deleteSession('s');
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '/v1/sessions/s');
    // Fastify rejects an empty body declared as JSON.
    expect(requests.last.headers.containsKey('Content-Type'), isFalse);
    expect(requests.last.body, isEmpty);
    client.dispose();
  });
}
