import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

enum ModelCatalogFailure {
  missingKey,
  invalidUrl,
  unauthorized,
  notSupported,
  network,
  notJson,
  http,
}

/// A model-list request failure with an English template for `tr()`.
class ModelCatalogException implements Exception {
  const ModelCatalogException(this.failure, {this.statusCode});
  final ModelCatalogFailure failure;
  final int? statusCode;

  String get template => switch (failure) {
    ModelCatalogFailure.missingKey => 'Enter the API key first.',
    ModelCatalogFailure.invalidUrl =>
      'Enter an http(s) URL without credentials, query or fragment',
    ModelCatalogFailure.unauthorized =>
      'The key is invalid or lacks permission.',
    ModelCatalogFailure.notSupported =>
      'This address does not support listing models. Enter the model name manually.',
    ModelCatalogFailure.network => 'Cannot connect to the API address.',
    ModelCatalogFailure.notJson =>
      'The address may be wrong (the response is not API data).',
    ModelCatalogFailure.http => 'The API returned HTTP {status}.',
  };
  Map<String, Object?> get parameters => {'status': statusCode};

  @override
  String toString() =>
      template.replaceAll('{status}', statusCode?.toString() ?? '');
}

/// Lists provider models directly from the phone, so models can be configured
/// (and the key tested) before the runtime is installed.
///
/// | protocol | request | auth |
/// |---|---|---|
/// | anthropic | `GET {base}/v1/models?limit=1000`, paged by `after_id` | x-api-key or Bearer, plus `anthropic-version` |
/// | openai-chat / openai-responses | `GET {base}/v1/models` | Bearer |
class ModelCatalog {
  ModelCatalog({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _http = client ?? http.Client();
  final http.Client _http;
  final Duration timeout;

  /// Upper bound on followed pages, against relays that never stop paging.
  static const maxPages = 20;

  Future<List<String>> fetch({
    required String baseUrl,
    required String protocol,
    required String authType,
    required String credential,
  }) async {
    final key = credential.trim();
    if (key.isEmpty) {
      throw const ModelCatalogException(ModelCatalogFailure.missingKey);
    }
    final base = Uri.tryParse(effectiveBaseUrl(baseUrl, protocol));
    if (base == null ||
        !['http', 'https'].contains(base.scheme) ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment) {
      throw const ModelCatalogException(ModelCatalogFailure.invalidUrl);
    }
    final anthropic = !isOpenAiProtocol(protocol);
    final headers = <String, String>{
      'Accept': 'application/json',
      if (anthropic) 'anthropic-version': '2023-06-01',
      if (anthropic && authType != 'bearer')
        'x-api-key': key
      else
        'Authorization': 'Bearer $key',
    };
    final path = '${base.path.replaceFirst(RegExp(r'/+$'), '')}/v1/models';
    final ids = <String>[];
    String? after;
    for (var page = 0; page < maxPages; page++) {
      final uri = base.replace(
        path: path,
        queryParameters: anthropic
            ? {'limit': '1000', 'after_id': ?after}
            : null,
      );
      final data = await _get(uri, headers);
      final list = data['data'];
      if (list is! List) {
        throw const ModelCatalogException(ModelCatalogFailure.notJson);
      }
      for (final item in list) {
        final id = item is Map ? item['id'] : null;
        if (id is String && id.trim().isNotEmpty && !ids.contains(id.trim())) {
          ids.add(id.trim());
        }
      }
      final next = data['last_id'];
      if (!anthropic ||
          data['has_more'] != true ||
          next is! String ||
          next.isEmpty ||
          next == after) {
        break;
      }
      after = next;
    }
    return ids;
  }

  Future<Map<String, dynamic>> _get(
    Uri uri,
    Map<String, String> headers,
  ) async {
    http.Response response;
    try {
      response = await _http.get(uri, headers: headers).timeout(timeout);
    } on TimeoutException {
      throw const ModelCatalogException(ModelCatalogFailure.network);
    } on http.ClientException {
      throw const ModelCatalogException(ModelCatalogFailure.network);
    } catch (e) {
      // SocketException / HandshakeException and friends (dart:io is not
      // imported so the class stays usable from tests on any platform).
      if (e is ModelCatalogException) rethrow;
      throw const ModelCatalogException(ModelCatalogFailure.network);
    }
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      throw ModelCatalogException(
        ModelCatalogFailure.unauthorized,
        statusCode: status,
      );
    }
    if (status == 404 || status == 405) {
      throw ModelCatalogException(
        ModelCatalogFailure.notSupported,
        statusCode: status,
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw ModelCatalogException(
        status >= 200 && status < 300
            ? ModelCatalogFailure.notJson
            : ModelCatalogFailure.http,
        statusCode: status,
      );
    }
    if (status < 200 || status >= 300) {
      throw ModelCatalogException(ModelCatalogFailure.http, statusCode: status);
    }
    if (decoded is! Map) {
      throw ModelCatalogException(
        ModelCatalogFailure.notJson,
        statusCode: status,
      );
    }
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  void close() => _http.close();
}
