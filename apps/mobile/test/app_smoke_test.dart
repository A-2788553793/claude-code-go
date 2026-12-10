// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/app.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';

import 'workspace_controller_test.dart' show TestNative;

void main() {
  Future<WorkspaceController> buildController() async {
    final c = WorkspaceController(
      store: MemoryProfileStore(),
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
    );
    await c.initialize();
    return c;
  }

  testWidgets(
    'phone starts genuinely disconnected and settings work without plugins',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = await buildController();
      await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('Claude Code Go'), findsOneWidget);
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Set up connection'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.byKey(const ValueKey('language-selector')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
    },
  );
  testWidgets('tablet sidebar and streaming card render without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = await buildController();
    c.sessions = [
      const GoSession(
        id: 's',
        title: 'App work',
        cwd: '/workspace',
        mode: SessionMode.desktop,
        status: 'idle',
      ),
    ];
    c.selectedSessionId = 's';
    c.timeline!.apply(
      const BridgeEvent(
        seq: 1,
        sessionId: 's',
        type: 'assistant_message',
        payload: {'text': 'A real event **renders** here.'},
      ),
    );
    await tester.pumpWidget(ClaudeCodeGoApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.text('SESSIONS'), findsOneWidget);
    expect(find.text('App work'), findsNWidgets(2));
    expect(find.text('CLAUDE'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
}
