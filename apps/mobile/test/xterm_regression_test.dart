// Flutter 3.35 compatibility: retain the pre-extraction Material entrypoint.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  test('private keyboard mode sequences do not change text styling', () {
    final terminal = Terminal();
    terminal
      ..write('\x1b[>4mA')
      ..write('\x1b[>4;')
      ..write('2mB')
      ..write('\x1b[4mC')
      ..write('\x1b[>4;2mD')
      ..write('\x1b[24mE');

    final line = terminal.buffer.lines[0];
    const styleMask = CellAttr.underline | CellAttr.faint;
    expect(List.generate(5, (i) => line.getAttributes(i) & styleMask), [
      0,
      0,
      CellAttr.underline,
      CellAttr.underline,
      0,
    ]);
    expect(List.generate(5, line.getCodePoint), 'ABCDE'.codeUnits);
  });

  testWidgets(
    'terminal enables IME suggestions and commits composed text once',
    (tester) async {
      final output = <String>[];
      final terminal = Terminal(onOutput: output.add);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminal,
              autofocus: true,
              keyboardType: TextInputType.text,
              deleteDetection: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ime = tester.testTextInput;
      expect(ime.setClientArgs, containsPair('enableSuggestions', true));
      expect(
        ime.setClientArgs,
        containsPair('enableIMEPersonalizedLearning', true),
      );
      expect(ime.setClientArgs, containsPair('autocorrect', false));
      expect(ime.setClientArgs, containsPair('obscureText', false));

      ime.updateEditingValue(
        const TextEditingValue(
          text: '  ni',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 2, end: 4),
        ),
      );
      await tester.pump();
      expect(output, isEmpty);

      ime.enterText('  你');
      await tester.pump();
      expect(output, ['你']);
      expect(ime.editingState, containsPair('text', '  '));

      ime.enterText('  hi42');
      await tester.pump();
      expect(output, ['你', 'hi42']);

      ime.enterText(' ');
      await tester.pump();
      await ime.receiveAction(TextInputAction.done);
      expect(output, ['你', 'hi42', '\x7f', '\r']);
    },
  );
}
