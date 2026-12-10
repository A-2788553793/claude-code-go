import 'dart:io';

import 'package:claude_code_go/version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('About version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(appVersion, version);
  });
}
