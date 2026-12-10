// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/app.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/ui/runtime_setup_card.dart';
import 'package:claude_code_go/ui/settings_screen.dart';
import 'package:claude_code_go/workspace_controller.dart';

import 'managed_runtime_test.dart' show ManagedNative;

void main() {
  testWidgets(
    'settings preserve runtime tokens installed after the form opened',
    (tester) async {
      final native = ManagedNative();
      final c = WorkspaceController(
        store: MemoryProfileStore([
          const ConnectionProfile(id: 'p', credential: 'fixture-key'),
        ]),
        native: native,
        languageStore: MemoryLanguageStore('en'),
      );
      await c.initialize();
      await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await c.saveProfile(
        c.profile.copyWith(
          managedRuntime: true,
          autoStartRuntime: true,
          bridgeToken: 'installed-bridge',
          phoneToken: 'installed-phone',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-settings')));
      await tester.pumpAndSettle();
      expect(c.profile.bridgeToken, 'installed-bridge');
      expect(c.profile.phoneToken, 'installed-phone');
      expect(c.profile.managedRuntime, isTrue);
      expect(c.profile.autoStartRuntime, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await native.stream.close();
    },
  );

  for (final size in [const Size(390, 844), const Size(1280, 900)]) {
    for (final language in ['zh', 'en']) {
      testWidgets('onboarding renders and cancels on $size in $language', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final native = ManagedNative();
        final c = WorkspaceController(
          store: MemoryProfileStore(),
          native: native,
          languageStore: MemoryLanguageStore(language),
          managedPollInterval: const Duration(milliseconds: 2),
        );
        await c.initialize();
        await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
        await tester.pumpAndSettle();
        expect(find.text('Claude Code Go'), findsOneWidget);
        expect(find.byType(RuntimeSetupCard), findsOneWidget);
        expect(
          find.text(language == 'zh' ? '安装并启动' : 'Install and start'),
          findsOneWidget,
        );
        expect(
          find.textContaining(language == 'zh' ? '无需终端' : 'No terminal'),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('install-and-start')),
        );
        await tester.tap(find.byKey(const ValueKey('install-and-start')));
        await tester.pump(const Duration(milliseconds: 10));
        expect(c.managedBusy, isTrue);
        expect(
          native.calls.where((s) => s == 'installManagedRuntime'),
          hasLength(1),
        );
        native.installation('extracting', progress: .5);
        await tester.pump();
        expect(
          find.text(
            language == 'zh' ? '解压内置运行环境' : 'Extracting built-in runtime',
          ),
          findsOneWidget,
        );
        expect(
          find.text(language == 'zh' ? '当前阶段：50%' : 'Current phase: 50%'),
          findsOneWidget,
        );
        expect(
          find.textContaining(language == 'zh' ? '所需存储空间' : 'Required storage'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('cancel-runtime-install')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey('cancel-runtime-install')),
        );
        await tester.tap(find.byKey(const ValueKey('cancel-runtime-install')));
        await tester.pump(const Duration(milliseconds: 10));
        expect(c.bootstrap.state, 'cancelled');
        expect(
          find.text(language == 'zh' ? '重新安装' : 'Retry installation'),
          findsOneWidget,
        );
        expect(c.connected, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
        await native.stream.close();
      });
    }
  }

  testWidgets(
    'fresh model settings hide manual paths and failed setup does not save tokens',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = ManagedNative()..failInstall = true;
      final store = MemoryProfileStore();
      final c = WorkspaceController(
        store: store,
        native: native,
        languageStore: MemoryLanguageStore('en'),
      );
      await c.initialize();
      await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('setting-field-nodePath')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('setting-field-bridgeToken')),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('install-and-start')),
        150,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.byKey(const ValueKey('install-and-start')));
      await tester.pumpAndSettle();
      expect(c.bootstrap.state, 'error');
      expect(c.profile.bridgeToken, isEmpty);
      expect(c.profile.phoneToken, isEmpty);
      expect(c.profile.managedRuntime, isFalse);
      expect(find.text('Retry installation'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await native.stream.close();
    },
  );
}
