// Explicit offline design capture. Never imported by the production app.
import 'dart:io';
import 'dart:ui' as ui;

// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/app.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/storage.dart';
import 'package:claude_code_go/workspace_controller.dart';

import '../test/workspace_controller_test.dart' show TestNative;

void main() {
  testWidgets('capture clearly labelled synthetic offline design preview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      final root =
          Platform.environment['GO_FLUTTER_ROOT'] ??
          Platform.environment['FLUTTER_ROOT'];
      if (root != null) {
        final loader = FontLoader('Roboto');
        for (final name in [
          'Roboto-Regular.ttf',
          'Roboto-Medium.ttf',
          'Roboto-Bold.ttf',
        ]) {
          loader.addFont(
            File(
              '$root/bin/cache/artifacts/material_fonts/$name',
            ).readAsBytes().then(ByteData.sublistView),
          );
        }
        await loader.load();
        final regular = File(
          '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
        );
        for (final family in ['Ahem', 'sans-serif']) {
          await (FontLoader(
            family,
          )..addFont(regular.readAsBytes().then(ByteData.sublistView))).load();
        }
        final monoPath = Platform.environment['GO_MONO_FONT'];
        final mono = monoPath == null ? regular : File(monoPath);
        await (FontLoader(
          'monospace',
        )..addFont(mono.readAsBytes().then(ByteData.sublistView))).load();
      }
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
    final c = WorkspaceController(
      store: MemoryProfileStore(),
      native: TestNative(),
      languageStore: MemoryLanguageStore('en'),
    );
    await c.initialize();
    c.sessions = [
      const GoSession(
        id: 'preview',
        title: 'A better reading experience',
        cwd: '/workspace/reader',
        mode: SessionMode.desktop,
        status: 'idle',
      ),
    ];
    c.selectedSessionId = 'preview';
    final events = [
      const BridgeEvent(
        seq: 1,
        sessionId: 'preview',
        type: 'user_message',
        payload: {
          'text': 'Make the article cards feel calmer and easier to read.',
        },
      ),
      const BridgeEvent(
        seq: 2,
        sessionId: 'preview',
        type: 'assistant_message',
        payload: {
          'text':
              'I’ll simplify the hierarchy, give the typography more room, and keep the warm accents. First, I’m checking the article layout.',
        },
      ),
      const BridgeEvent(
        seq: 3,
        sessionId: 'preview',
        type: 'tool_start',
        payload: {
          'id': 'read',
          'name': 'Read',
          'input': {'file_path': 'lib/article_card.dart'},
        },
      ),
      const BridgeEvent(
        seq: 4,
        sessionId: 'preview',
        type: 'tool_result',
        payload: {
          'id': 'read',
          'content': 'ArticleCard · 126 lines inspected (synthetic fixture)',
        },
      ),
      const BridgeEvent(
        seq: 5,
        sessionId: 'preview',
        type: 'approval_request',
        payload: {
          'requestId': 'preview-edit',
          'toolName': 'Edit',
          'input': {
            'file_path': 'lib/article_card.dart',
            'old_string': 'fontSize: 13',
            'new_string': 'fontSize: 16',
          },
        },
      ),
    ];
    for (final event in events) {
      c.timeline!.apply(event);
    }
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: Stack(
          textDirection: TextDirection.ltr,
          children: [
            ClaudeCodeGoApp(controller: c),
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ColoredBox(
                color: Color(0xFFE3B36C),
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 5),
                  child: Text(
                    'OFFLINE PREVIEW · SYNTHETIC DATA',
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      color: Color(0xFF171816),
                      fontSize: 10,
                      fontFamily: 'Roboto',
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('test/artifacts/mobile-preview.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
}
