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
