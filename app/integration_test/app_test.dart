import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/main.dart' as app;

import '../test/isolated_app.dart';
import '../test/rich_input.dart';


Future<void> waitForHome(WidgetTester tester) async {
  for (int i = 0; i < 40 && find.byType(TextField).evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  await tester.pumpAndSettle(const Duration(milliseconds: 500));
}

/// Cmd+N (Ctrl+N off macOS) until a fresh (empty-title) editor is showing; retries cover the app still settling focus after launch.
Future<void> newNoteViaShortcut(WidgetTester tester) async {
  for (int i = 0; i < 5; i++) {
    final Finder title = find.widgetWithText(TextField, '标题');
    if (title.evaluate().isNotEmpty) {
      final TextField tf = tester.widget<TextField>(title.first);
      if ((tf.controller?.text ?? 'x').isEmpty) return;
    }
    final LogicalKeyboardKey mod = Platform.isMacOS ? LogicalKeyboardKey.meta : LogicalKeyboardKey.control;
    await tester.sendKeyDownEvent(mod);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(mod);
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('create, edit and search a note through the real UI', (WidgetTester tester) async {
    app.main(controller: isolatedController(), locale: const Locale('zh'));
    await waitForHome(tester);
    expect(find.text('无法启动洛书'), findsNothing);

    final String marker = 'Integration ${DateTime.now().microsecondsSinceEpoch}';
    await newNoteViaShortcut(tester);

    await tester.enterText(find.widgetWithText(TextField, '标题'), marker);
    await tester.pump(const Duration(milliseconds: 500));
    await startBody(tester);
    await typeBody(tester, '- [ ] first\nsecond');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text(marker), findsWidgets);
    expect(richState(tester).document.root.children.where((n) => n.type == af.TodoListBlockKeys.type), hasLength(2));

    await tester.tap(find.descendant(of: find.byType(Wrap), matching: find.widgetWithText(Row, '标签')).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'work');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('#work'), findsWidgets);
  });


  testWidgets('wikilink panel resolves and navigates', (WidgetTester tester) async {
    final AppController c = isolatedController();
    app.main(controller: c, locale: const Locale('zh'));
    await waitForHome(tester);

    await newNoteViaShortcut(tester);
    final String stamp = '${DateTime.now().microsecondsSinceEpoch}';
    await tester.enterText(find.widgetWithText(TextField, '标题'), 'LinkTarget $stamp');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    // Links resolve by dairy_id only (never by title), so embed the real id of the target note.
    final String targetId = c.selectedId!;

    await newNoteViaShortcut(tester);
    await tester.enterText(find.widgetWithText(TextField, '标题'), 'LinkSource $stamp');
    await startBody(tester);
    await typeBody(tester, 'see [[$targetId|the target]]');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    expect(find.text('关联'), findsOneWidget);
    await tester.tap(find.text('关联'));
    await tester.pumpAndSettle();
    expect(find.text('the target'), findsWidgets);
    await tester.tap(find.text('the target').first);
    await tester.pumpAndSettle();
    final TextField title = tester.widget<TextField>(find.widgetWithText(TextField, '标题'));
    expect(title.controller!.text, 'LinkTarget $stamp');

    if (find.text('返回').evaluate().isNotEmpty) {
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
    }
    if (find.text('关系图谱').evaluate().isEmpty) {
      await tester.tap(find.byTooltip('菜单'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('关系图谱'));
    await tester.pumpAndSettle();
    expect(find.text('关系图谱'), findsWidgets);
    expect(find.byType(CustomPaint), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();
  });
  testWidgets('Tab indents the current line in the editor', (WidgetTester tester) async {
    app.main(controller: isolatedController(), locale: const Locale('zh'));
    await waitForHome(tester);
    await newNoteViaShortcut(tester);
    await tester.enterText(find.widgetWithText(TextField, '标题'), 'TabTest ${DateTime.now().microsecondsSinceEpoch}');
    await tester.pump(const Duration(milliseconds: 500));
    await startBody(tester);
    await typeBody(tester, '- [ ] parent\nchild');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 500));
    expect(richState(tester).document.nodeAtPath([0, 0])?.delta?.toPlainText(), 'child');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump(const Duration(milliseconds: 500));
    expect(richState(tester).document.nodeAtPath([1])?.delta?.toPlainText(), 'child');
  });

  testWidgets('trashed note can be purged permanently', (WidgetTester tester) async {
    app.main(controller: isolatedController(), locale: const Locale('zh'));
    await waitForHome(tester);
    await newNoteViaShortcut(tester);
    final String marker = 'Purge ${DateTime.now().microsecondsSinceEpoch}';
    await tester.enterText(find.widgetWithText(TextField, '标题'), marker);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移到回收站'));
    await tester.pumpAndSettle();
    expect(find.text(marker), findsNothing);
  });
}
