import 'package:claude_code_go/l10n/translations.dart';
import 'package:claude_code_go/localization.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> _placeholders(String template) => RegExp(
  r'\{([A-Za-z][A-Za-z0-9_]*)\}',
).allMatches(template).map((match) => match.group(1)!).toList()..sort();

void main() {
  test('supported locales use zh_CN by default and en explicitly', () {
    expect(appLocale('zh'), const Locale('zh', 'CN'));
    expect(appLocale('en'), const Locale('en'));
    expect(appLocale('unsupported'), const Locale('zh', 'CN'));
    expect(supportedAppLocales, [const Locale('zh', 'CN'), const Locale('en')]);
  });

  test('core labels have real Chinese translations and preserve English', () {
    const labels = {
      'Settings': '设置',
      'Language': '语言',
      'Not connected': '未连接',
      'Set up connection': '设置连接',
      'Save': '保存',
      'Cancel': '取消',
      'Profile name': '配置名称',
    };
    for (final entry in labels.entries) {
      expect(translate('zh', entry.key), entry.value);
      expect(translate('en', entry.key), entry.key);
    }
  });

  test('all translated templates retain the exact placeholder multiset', () {
    expect(zhTranslations, isNotEmpty);
    for (final entry in zhTranslations.entries) {
      expect(entry.key.trim(), isNotEmpty);
      expect(entry.value.trim(), isNotEmpty, reason: entry.key);
      expect(
        _placeholders(entry.value),
        _placeholders(entry.key),
        reason: 'Placeholder mismatch for template: ${entry.key}',
      );
    }
  });

  test(
    'substitution preserves path contents instead of recursively expanding',
    () {
      const parameters = {
        'path': r'/workspace/{name}/$1\source',
        'name': 'changed',
      };
      expect(
        translate('en', 'Claude will work in {path}', parameters),
        r'Claude will work in /workspace/{name}/$1\source',
      );
      expect(
        translate('zh', 'Claude will work in {path}', parameters),
        r'Claude 将在 /workspace/{name}/$1\source 中工作',
      );
    },
  );

  test('multiple parameters are expanded once regardless of map order', () {
    for (final code in ['en', 'zh']) {
      expect(
        translate(code, '{first} / {second}', {
          'first': '{second}',
          'second': 'actual',
        }),
        '{second} / actual',
      );
      expect(
        translate(code, '{first} / {second}', {
          'second': 'actual',
          'first': '{second}',
        }),
        '{second} / actual',
      );
    }
  });

  test('unknown templates and missing placeholders are retained verbatim', () {
    expect(translate('zh', 'Unknown fixture label'), 'Unknown fixture label');
    expect(
      translate('en', '{count} calls: {missing}', {'count': 3}),
      '3 calls: {missing}',
    );
  });
}
