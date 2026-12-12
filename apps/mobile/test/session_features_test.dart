import 'dart:async';
import 'dart:convert';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:claude_code_go/models.dart';
import 'package:claude_code_go/bridge_client.dart';
import 'package:claude_code_go/ui/session_controls.dart';
import 'package:claude_code_go/ui/message_cards.dart';
import 'package:claude_code_go/ui/terminal_pane.dart';

class Socket implements BridgeSocket {
  final frames = StreamController<Object?>();
  final sent = <JsonMap>[];
  @override
  Stream<Object?> get stream => frames.stream;
  @override
  Future<void> get ready => Future.value();
  @override
  void send(JsonMap message) => sent.add(message);
  @override
  Future<void> close() => frames.close();
}

void main() {
  Widget page(Widget child) => MaterialApp(home: Scaffold(body: child));
  testWidgets(
    'permission menu marks the current mode and disables unsupported auto',
    (tester) async {
      await tester.pumpWidget(
        page(const PermissionMenu(current: 'plan', auto: false)),
      );
      expect(find.byIcon(Icons.check), findsOneWidget);
      expect(find.text('Bypass permissions'), findsOneWidget);
      expect(
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'Auto')).enabled,
        isFalse,
      );
    },
  );
  testWidgets(
    'approving or refining a plan forwards the chosen mode or feedback',
    (tester) async {
      JsonMap? answer;
      await tester.pumpWidget(
        page(
          PlanCard(
            entry: const ChatEntry(
              id: 'a',
              kind: EntryKind.approval,
              state: 'pending',
              input: {'plan': '**plan**'},
            ),
            enabled: true,
            onApproval: (allow, input) async {
              answer = input;
            },
          ),
        ),
      );
      await tester.tap(find.text('Approve and accept edits'));
      expect(answer?['mode'], 'acceptEdits');
      await tester.tap(find.text('Approve and ask each time'));
      expect(answer?['mode'], 'default');
      await tester.enterText(find.byType(TextField), 'add tests');
      await tester.tap(find.text('Keep refining the plan'));
      expect(answer?['feedback'], 'add tests');
    },
  );
  testWidgets('thinking is expandable and collapses on completion', (
    tester,
  ) async {
    Widget card(String state) => page(
      MessageCard(
        entry: ChatEntry(
          id: 't',
          kind: EntryKind.thinking,
          state: state,
          text: 'live',
          result: '4',
        ),
        onApproval: (_, _) async {},
        enabled: true,
      ),
    );
    await tester.pumpWidget(card('running'));
    expect(find.text('live'), findsNothing);
    await tester.tap(find.text('Thinking…'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('live'), findsOneWidget);
    await tester.pumpWidget(card('complete'));
    expect(find.text('Thought for 4s'), findsOneWidget);
    expect(find.text('live'), findsNothing);
  });
  testWidgets('terminal startup mask clears on ready or five second fallback', (
    tester,
  ) async {
    final socket = Socket();
    final client = BridgeClient(
      const ConnectionProfile(id: 'p'),
      socketFactory: (_, _) => socket,
    );
    await tester.pumpWidget(page(TerminalPane(client: client, sessionId: 's')));
    expect(find.text('Starting CLI…'), findsOneWidget);
    socket.frames.add(jsonEncode({'type': 'ready'}));
    await tester.pump();
    expect(find.text('Starting CLI…'), findsNothing);
    socket.frames.add(jsonEncode({'type': 'starting'}));
    await tester.pump();
    expect(find.text('Starting CLI…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Starting CLI…'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    client.dispose();
  });
}
