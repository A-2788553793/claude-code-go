import 'package:flutter/widgets.dart';

import 'l10n/translations.dart';

const supportedAppLocales = <Locale>[Locale('zh', 'CN'), Locale('en')];

Locale appLocale(String languageCode) =>
    languageCode == 'en' ? const Locale('en') : const Locale('zh', 'CN');

/// Only app-owned interface templates belong here; conversation and code stay verbatim.
String translate(
  String languageCode,
  String englishTemplate, [
  Map<String, Object?> parameters = const {},
]) {
  final text = languageCode == 'en'
      ? englishTemplate
      : zhTranslations[englishTemplate] ?? englishTemplate;
  // Substitute in one pass so parameter contents remain verbatim.
  return text.replaceAllMapped(RegExp('[{]([A-Za-z][A-Za-z0-9_]*)[}]'), (
    match,
  ) {
    final key = match.group(1)!;
    return parameters.containsKey(key)
        ? parameters[key]?.toString() ?? ''
        : match.group(0)!;
  });
}

String tr(
  BuildContext context,
  String englishTemplate, [
  Map<String, Object?> parameters = const {},
]) => translate(
  Localizations.maybeLocaleOf(context)?.languageCode ?? 'zh',
  englishTemplate,
  parameters,
);

String defaultProfileName(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'en'
    ? 'New profile'
    : zhTranslations['Default profile name']!;

const failureLabels = <String, (String, String)>{
  'HTTP_400': (
    'Model or parameters rejected',
    'Check the model name and parameters.',
  ),
  'HTTP_401': ('Invalid or expired key', 'Check your API key.'),
  'HTTP_402': (
    'Payment required',
    'Check your balance and account permissions.',
  ),
  'HTTP_403': (
    'Access denied or IP restricted',
    'Check your balance and account permissions.',
  ),
  'HTTP_404': (
    'Address or model not found',
    'Check the address, /v1 and model name.',
  ),
  'HTTP_413': ('Conversation too long', 'Start a new session.'),
  'HTTP_429': (
    'Rate or usage limit reached',
    'Wait before retrying or check your quota.',
  ),
  'HTTP_529': ('Upstream overloaded', 'Try again later.'),
  'HTTP_5xx': ('Provider service error', 'Try again later.'),
  'NET_DNS': ('Domain lookup failed', 'Check the domain and network.'),
  'NET_REFUSED': ('Connection refused', 'Check the address and port.'),
  'NET_TIMEOUT': ('Request timed out', 'Check the network and retry.'),
  'NET_TLS': ('Certificate error', 'Check the certificate and device time.'),
  'RELAY_HTML': ('Provider returned a web page', 'Check the API address.'),
  'RELAY_BAD_JSON': (
    'Invalid response format',
    'Check the API address and protocol.',
  ),
  'STREAM_CUT': ('Response interrupted', 'Check the network and retry.'),
  'quota': (
    'Insufficient balance or quota',
    'Check your balance and account permissions.',
  ),
  'UNKNOWN': ('Request failed', 'Check the details and connection settings.'),
};
