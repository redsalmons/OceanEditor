import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

af.EditorState richState(WidgetTester tester) => tester
    .widget<af.AppFlowyEditor>(find.byType(af.AppFlowyEditor))
    .editorState;

Future<void> startBody(WidgetTester tester) async {
  final editor = richState(tester);
  editor.selection = af.Selection.collapsed(af.Position(path: [0]));
  editor.service.keyboardService!.enable();
  await tester.pump();
}

Future<void> typeBody(WidgetTester tester, String text) async {
  final editor = richState(tester);
  final keyboard = tester.state<af.KeyboardServiceWidgetState>(
    find.byType(af.KeyboardServiceWidget),
  );
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    final point = editor.selection!.end;
    final old = editor.getNodeAtPath(point.path)!.delta!.toPlainText();
    await keyboard.textInputService.apply([
      TextEditingDeltaInsertion(
        oldText: ' $old',
        insertionOffset: point.offset + 1,
        textInserted: char,
        selection: TextSelection.collapsed(
          offset: point.offset + 1 + char.length,
        ),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
  }
}
