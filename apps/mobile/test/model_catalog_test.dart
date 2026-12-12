import 'dart:convert';

import 'package:claude_code_go/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Matcher _fails(ModelCatalogFailure failure) => throwsA(
  isA<ModelCatalogException>().having((e) => e.failure, 'failure', failure),
);

void main() {
  test(
    'anthropic follows has_more/last_id pages with x-api-key headers',
    () async {
      final requests = <http.Request>[];
      final catalog = ModelCatalog(
        client: MockClient((request) async {
          requests.add(request);
          final after = request.url.queryParameters['after_id'];
          return http.Response(
            jsonEncode(
              after == null
                  ? {
                      'data': [
                        {'id': 'claude-a'},
                        {'id': 'claude-b'},
                      ],
                      'has_more': true,
                      'last_id': 'claude-b',
                    }
                  : {
                      'data': [
                        {'id': 'claude-c'},
                        {'id': 'claude-a'},
                      ],
                      'has_more': false,
                      'last_id': 'claude-c',
                    },
            ),
            200,
          );
        }),
      );
      final ids = await catalog.fetch(
        baseUrl: 'https://relay.example/v1/',
        protocol: 'anthropic',
        authType: 'api-key',
        credential: '  sk-test \n',
      );
      expect(ids, ['claude-a', 'claude-b', 'claude-c']);
      expect(requests, hasLength(2));
      expect(
        requests.first.url.toString(),
        'https://relay.example/v1/models?limit=1000',
      );
      expect(requests.last.url.queryParameters, {
        'limit': '1000',
        'after_id': 'claude-b',
      });
      expect(requests.first.headers['x-api-key'], 'sk-test');
      expect(requests.first.headers['anthropic-version'], '2023-06-01');
      expect(requests.first.headers.containsKey('Authorization'), isFalse);
    },
  );

  test('anthropic bearer and the official default address', () async {
    late http.Request seen;
    final catalog = ModelCatalog(
      client: MockClient((request) async {
        seen = request;
        return http.Response('{"data":[{"id":"claude-x"}]}', 200);
      }),
    );
    await catalog.fetch(
      baseUrl: '',
      protocol: 'anthropic',
      authType: 'bearer',
      credential: 'token',
    );
    expect(
      seen.url.toString(),
      'https://api.anthropic.com/v1/models?limit=1000',
    );
    expect(seen.headers['Authorization'], 'Bearer token');
    expect(seen.headers.containsKey('x-api-key'), isFalse);
  });

  test('openai protocols use Bearer and a single /v1/models page', () async {
    for (final protocol in ['openai-chat', 'openai-responses']) {
      final requests = <http.Request>[];
      final catalog = ModelCatalog(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{"object":"list","data":[{"id":"gpt-x"},{"id":"o-y"}],'
            '"has_more":true,"last_id":"o-y"}',
            200,
          );
        }),
      );
      final ids = await catalog.fetch(
        baseUrl: 'https://relay.example/base/v1',
        protocol: protocol,
        authType: 'bearer',
        credential: 'sk',
      );
      expect(ids, ['gpt-x', 'o-y']);
      expect(requests, hasLength(1));
      expect(
        requests.single.url.toString(),
        'https://relay.example/base/v1/models',
      );
      expect(requests.single.headers['Authorization'], 'Bearer sk');
      expect(requests.single.headers.containsKey('x-api-key'), isFalse);
      requests.clear();
      await catalog.fetch(
        baseUrl: 'https://relay.example',
        protocol: protocol,
        authType: 'api-key',
        credential: 'sk',
      );
      expect(requests.single.headers['x-api-key'], 'sk');
      expect(requests.single.headers.containsKey('Authorization'), isFalse);
      expect(requests.single.headers.containsKey('anthropic-version'), isFalse);
    }
  });

  test('a relay that repeats the same cursor stops paging', () async {
    var calls = 0;
    final catalog = ModelCatalog(
      client: MockClient((request) async {
        calls++;
        return http.Response(
          '{"data":[{"id":"m"}],"has_more":true,"last_id":"m"}',
          200,
        );
      }),
    );
    expect(
      await catalog.fetch(
        baseUrl: 'https://r.example',
        protocol: 'anthropic',
        authType: 'api-key',
        credential: 'k',
      ),
      ['m'],
    );
    expect(calls, 2);
  });

  Future<void> expectFailure(
    ModelCatalogFailure failure,
    Future<http.Response> Function(http.Request) handler, {
    String credential = 'k',
    String baseUrl = 'https://r.example',
  }) async {
    final catalog = ModelCatalog(client: MockClient(handler));
    await expectLater(
      catalog.fetch(
        baseUrl: baseUrl,
        protocol: 'anthropic',
        authType: 'api-key',
        credential: credential,
      ),
      _fails(failure),
    );
  }

  test('errors are specific', () async {
    for (final status in [401, 403]) {
      await expectFailure(
        ModelCatalogFailure.unauthorized,
        (_) async => http.Response('{"error":{}}', status),
      );
    }
    await expectFailure(
      ModelCatalogFailure.notSupported,
      (_) async => http.Response('<html>Not Found</html>', 404),
    );
    await expectFailure(
      ModelCatalogFailure.notJson,
      (_) async => http.Response('<!doctype html><title>Relay</title>', 200),
    );
    await expectFailure(
      ModelCatalogFailure.notJson,
      (_) async => http.Response('{"models":[]}', 200),
    );
    await expectFailure(
      ModelCatalogFailure.http,
      (_) async => http.Response('{"error":"boom"}', 500),
    );
    await expectFailure(
      ModelCatalogFailure.network,
      (_) async => throw http.ClientException('connection refused'),
    );
    await expectFailure(
      ModelCatalogFailure.missingKey,
      (_) async => fail('must not send without a key'),
      credential: '  ',
    );
    await expectFailure(
      ModelCatalogFailure.invalidUrl,
      (_) async => fail('must not send to an invalid address'),
      baseUrl: 'https://user:pass@r.example',
    );
  });

  test('timeouts are reported as network failures', () async {
    final catalog = ModelCatalog(
      timeout: const Duration(milliseconds: 10),
      client: MockClient((_) async {
        await Future<void>.delayed(const Duration(seconds: 1));
        return http.Response('{"data":[]}', 200);
      }),
    );
    await expectLater(
      catalog.fetch(
        baseUrl: 'https://r.example',
        protocol: 'openai-chat',
        authType: 'bearer',
        credential: 'k',
      ),
      _fails(ModelCatalogFailure.network),
    );
  });

  test('failure templates carry the HTTP status', () {
    const e = ModelCatalogException(ModelCatalogFailure.http, statusCode: 502);
    expect(e.template, 'The API returned HTTP {status}.');
    expect(e.parameters, {'status': 502});
    expect(e.toString(), 'The API returned HTTP 502.');
  });
}
