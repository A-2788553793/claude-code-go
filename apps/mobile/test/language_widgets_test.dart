// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/app.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/ui/settings_screen.dart';
import 'package:claude_code_go/workspace_controller.dart';

import 'workspace_controller_test.dart' show TestNative;

class _WidgetProfiles extends MemoryProfileStore {
  _WidgetProfiles(super.profiles);
  int saves = 0;

  @override
  Future<void> save(List<ConnectionProfile> profiles, String selectedId) async {
    saves++;
    await super.save(profiles, selectedId);
  }
}

Future<void> _showSetting(
  WidgetTester tester,
  String key, {
  double delta = 250,
}) async {
  await tester.scrollUntilVisible(
    find.byKey(ValueKey(key)),
    delta,
    maxScrolls: 20,
    scrollable: find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

Future<void> _showHeading(WidgetTester tester, String text) async {
  final heading = find.text(text);
  final scrollable = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  // ListView recycles headings above the language selector; reveal before asserting.
  await tester.scrollUntilVisible(
    heading,
    -250,
    maxScrolls: 20,
    scrollable: scrollable,
  );
  await tester.pumpAndSettle();
}

Future<void> _selectLanguage(WidgetTester tester, String label) async {
  await _showSetting(tester, 'language-selector', delta: -250);
  await tester.tap(find.byKey(const ValueKey('language-selector')));
  await tester.pumpAndSettle();
  expect(find.text('简体中文'), findsWidgets);
  expect(find.text('English'), findsWidgets);
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

String _fieldText(WidgetTester tester, String name) => tester
    .widget<TextFormField>(find.byKey(ValueKey('setting-field-$name')))
    .controller!
    .text;

void _expectLocale(WidgetTester tester, Finder finder, String languageCode) {
  final context = tester.element(finder);
  expect(
    Localizations.localeOf(context),
    languageCode == 'zh' ? const Locale('zh', 'CN') : const Locale('en'),
  );
  expect(
    MaterialLocalizations.of(context).cancelButtonLabel,
    languageCode == 'zh' ? '取消' : 'Cancel',
  );
}

void main() {
  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    testWidgets(
      '${size.width.toInt()}x${size.height.toInt()} defaults to Chinese and switches without losing settings',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.binding.platformDispatcher.localeTestValue = const Locale(
          'en',
          'US',
        );
        addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
        const profile = ConnectionProfile(
          id: 'saved',
          name: 'Original profile',
          bridgeToken: 'fixture-bridge',
          credential: 'fixture-relay',
          phoneToken: 'fixture-phone',
        );
        final profiles = _WidgetProfiles([profile]);
        final language = MemoryLanguageStore();
        final native = TestNative();
        var bridgeCreations = 0;
        final c = WorkspaceController(
          store: profiles,
          native: native,
          languageStore: language,
          bridgeFactory: (_) {
            bridgeCreations++;
            throw StateError('Language changes must not connect');
          },
        );
        await c.initialize();
        try {
          await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
          await tester.pumpAndSettle();
          expect(c.languageCode, 'zh');
          expect(find.text('Claude Code Go'), findsOneWidget);
          expect(find.text('未连接'), findsOneWidget);
          expect(find.text('设置连接'), findsOneWidget);
          _expectLocale(tester, find.byType(Scaffold).first, 'zh');
          expect(tester.takeException(), isNull);

          await tester.tap(find.byTooltip('设置'));
          await tester.pumpAndSettle();
          final settings = find.byType(SettingsScreen);
          expect(settings, findsOneWidget);
          expect(find.text('设置'), findsOneWidget);
          expect(find.text('打造你的工作区。'), findsOneWidget);
          expect(find.text('语言'), findsOneWidget);
          final settingsState = tester.state(settings);
          final selector = tester.widget<DropdownButton<String>>(
            find.byKey(const ValueKey('language-selector')),
          );
          expect(selector.value, 'zh');
          expect(selector.items!.map((item) => (item.child as Text).data), [
            '简体中文',
            'English',
          ]);

          await _showSetting(tester, 'setting-field-name');
          await tester.enterText(
            find.byKey(const ValueKey('setting-field-name')),
            'Unsaved profile 草稿',
          );
          await _showSetting(tester, 'setting-field-bridgeUrl');
          await tester.enterText(
            find.byKey(const ValueKey('setting-field-bridgeUrl')),
            'not a valid URL',
          );
          final nativeCalls = List<String>.of(native.calls);

          await _selectLanguage(tester, 'English');
          expect(c.languageCode, 'en');
          expect(await language.load(), 'en');
          expect(tester.state(settings), same(settingsState));
          expect(find.text('Settings'), findsOneWidget);
          await _showHeading(tester, 'Make it your workspace.');
          expect(find.text('Make it your workspace.'), findsOneWidget);
          _expectLocale(tester, settings, 'en');
          await _showSetting(tester, 'setting-field-name');
          expect(_fieldText(tester, 'name'), 'Unsaved profile 草稿');
          await _showSetting(tester, 'setting-field-bridgeUrl');
          expect(_fieldText(tester, 'bridgeUrl'), 'not a valid URL');
          expect(tester.takeException(), isNull);

          await _selectLanguage(tester, '简体中文');
          expect(c.languageCode, 'zh');
          expect(await language.load(), 'zh');
          expect(tester.state(settings), same(settingsState));
          expect(find.text('设置'), findsOneWidget);
          await _showHeading(tester, '打造你的工作区。');
          expect(find.text('打造你的工作区。'), findsOneWidget);
          _expectLocale(tester, settings, 'zh');
          await _showSetting(tester, 'setting-field-name');
          expect(_fieldText(tester, 'name'), 'Unsaved profile 草稿');
          await _showSetting(tester, 'setting-field-bridgeUrl');
          expect(_fieldText(tester, 'bridgeUrl'), 'not a valid URL');
          expect(c.profile, same(profile));
          expect(c.profile.credential, 'fixture-relay');
          expect(c.profile.bridgeToken, 'fixture-bridge');
          expect(c.profile.phoneToken, 'fixture-phone');
          expect(profiles.saves, 0);
          expect(native.calls, nativeCalls);
          expect(bridgeCreations, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          c.dispose();
        }
      },
    );
  }

  testWidgets('language switching preserves original user and model text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = WorkspaceController(
      store: MemoryProfileStore(),
      native: TestNative(),
      languageStore: MemoryLanguageStore(),
    );
    await c.initialize();
    c.sessions = [
      const GoSession(
        id: 'raw-text',
        title: 'Raw conversation',
        cwd: '/workspace/{name}',
        mode: SessionMode.desktop,
        status: 'idle',
      ),
    ];
    c.selectedSessionId = 'raw-text';
    // These are also translation keys: any accidental tr(rawText) is observable.
    const userText = 'Settings';
    const modelText = 'Not connected';
    final timeline = c.timeline!;
    timeline.apply(
      const BridgeEvent(
        seq: 1,
        sessionId: 'raw-text',
        type: 'user_message',
        payload: {'text': userText},
      ),
    );
    timeline.apply(
      const BridgeEvent(
        seq: 2,
        sessionId: 'raw-text',
        type: 'assistant_message',
        payload: {'text': modelText},
      ),
    );
    try {
      await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
      await tester.pumpAndSettle();
      for (final code in ['zh', 'en', 'zh']) {
        await c.setLanguage(code);
        await tester.pumpAndSettle();
        expect(c.timeline, same(timeline));
        expect(timeline.entries.map((entry) => entry.text), [
          userText,
          modelText,
        ]);
        for (final original in [userText, modelText]) {
          expect(
            find.byWidgetPredicate(
              (widget) => widget is MarkdownBody && widget.data == original,
            ),
            findsOneWidget,
          );
        }
        expect(c.session!.cwd, '/workspace/{name}');
        expect(tester.takeException(), isNull);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    }
  });
}
