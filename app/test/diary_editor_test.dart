import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/diary_document.dart';
import 'package:oceandiary/ui/diary_editor.dart';

import 'rich_input.dart';
import 'package:oceandiary/l10n.dart';

void main() {
  S.zh = true; // tests are written against the zh UI
  testWidgets('mode switch edits the same Markdown without writing on toggle', (
    tester,
  ) async {
    const initial = '# 今天\n\n[[日记|别名]]';
    const edited = '## 明天\n\n**计划**\n\n[[日记|别名]]\n';
    final writes = <String>[];
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: Scaffold(
          body: DiaryEditor(
            body: initial,
            focusNode: focus,
            readOnly: false,
            onChanged: writes.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切换到 Markdown 源码'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('markdown-source'));
    expect(tester.widget<TextField>(field).controller!.text, initial);
    expect(writes, isEmpty);
    await tester.enterText(field, edited);
    await tester.tap(find.byTooltip('切换到所见即所得'));
    await tester.pumpAndSettle();
    expect(
      richState(tester).document.first!.attributes[af.HeadingBlockKeys.level],
      2,
    );
    expect(find.text('计划', findRichText: true), findsWidgets);
    await tester.tap(find.byTooltip('切换到 Markdown 源码'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, edited);
    expect(writes, [edited]);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('layout menu formats only the block at the cursor', (
    tester,
  ) async {
    var saved = '';
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: Scaffold(
          body: DiaryEditor(
            body: '第一\n第二',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    richState(tester).selection = af.Selection.collapsed(
      af.Position(path: [1], offset: 1),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('排版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('二级标题'));
    await tester.pumpAndSettle();
    expect(saved, '第一\n## 第二');
    expect(
      richState(tester).document.nodeAtPath([1])!.type,
      af.HeadingBlockKeys.type,
    );
    await tester.tap(find.byTooltip('排版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('正文'));
    await tester.pumpAndSettle();
    expect(saved, '第一\n第二');
    expect(
      richState(tester).document.nodeAtPath([1])!.type,
      af.ParagraphBlockKeys.type,
    );
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  test(
    'editing a heading preserves unsupported syntax and nested tasks',
    () async {
      const source =
          '# 日记\r\n\r\n- [ ] parent\r\n  - [x] child\r\n'
          '```mermaid\r\n# literal\n```\r\n[[笔记|别名]] %%注释%%\n';
      final bridge = DiaryDocument(source);
      final state = af.EditorState(document: bridge.document);
      expect(
        state.document.nodeAtPath([2, 0])?.type,
        af.TodoListBlockKeys.type,
      );
      final first = state.document.first!;
      await state.apply(state.transaction..insertText(first, 2, '本'));
      expect(bridge.markdown(), source.replaceFirst('日记', '日记本'));
      state.dispose();
    },
  );

  testWidgets(
    'new note is directly editable: heading, bold, tasks and Tab survive reopen',
    (tester) async {
      var saved = '';
      final focus = FocusNode();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          localizationsDelegates: const [
            af.AppFlowyEditorLocalizations.delegate,
          ],
          home: Scaffold(
            body: DiaryEditor(
              body: '',
              focusNode: focus,
              readOnly: false,
              onChanged: (v) => saved = v,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('粗体').hitTestable(), findsOneWidget);
      await startBody(tester);
      await typeBody(tester, '# 日记\n**重点**\n- [ ] 父\n子');
      expect(saved, '# 日记\n**重点**\n- [ ] 父\n- [ ] 子');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(saved, endsWith('- [ ] 父\n  - [ ] 子'));
      final reopened = DiaryDocument(saved);
      expect(reopened.document.first!.type, af.HeadingBlockKeys.type);
      expect(
        reopened.document
            .nodeAtPath([1])!
            .delta!
            .toJson()
            .first['attributes']['bold'],
        true,
      );
      expect(
        reopened.document.nodeAtPath([2, 0])!.type,
        af.TodoListBlockKeys.type,
      );
      reopened.document.dispose();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(saved, endsWith('- [ ] 父\n- [ ] 子'));
      await tester.tap(find.byTooltip('增加缩进'));
      await tester.pumpAndSettle();
      expect(saved, endsWith('- [ ] 父\n  - [ ] 子'));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      focus.dispose();
    },
  );

  testWidgets('code fence opens inline and its contents stay literal', (
    tester,
  ) async {
    var saved = '';
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: Scaffold(
          body: DiaryEditor(
            body: '',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await startBody(tester);
    await typeBody(tester, '```dart\n**literal**\n```\n> 引用');
    expect(saved, '```dart\n**literal**\n```\n> 引用\n');
    expect(richState(tester).document.first!.type, 'code');
    expect(
      richState(tester).document.nodeAtPath([1])!.type,
      af.QuoteBlockKeys.type,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    focus.dispose();
  });

  testWidgets('wikilink button inserts [[双链]] selected so typing replaces it', (
    tester,
  ) async {
    var saved = '';
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: Scaffold(
          body: DiaryEditor(
            body: '',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await startBody(tester);
    await tester.tap(find.byTooltip('插入双链'));
    await tester.pumpAndSettle();
    expect(saved, '[[双链]]');
    final editor = richState(tester);
    final sel = editor.selection!;
    expect(sel.isCollapsed, isFalse);
    expect((sel.start.offset, sel.end.offset), (2, 4));
    final keyboard = tester.state<af.KeyboardServiceWidgetState>(
      find.byType(af.KeyboardServiceWidget),
    );
    final old = editor.getNodeAtPath(sel.end.path)!.delta!.toPlainText();
    await keyboard.textInputService.apply([
      TextEditingDeltaReplacement(
        oldText: ' $old',
        replacementText: '旅行',
        replacedRange: const TextRange(start: 3, end: 5),
        selection: const TextSelection.collapsed(offset: 5),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
    expect(saved, '[[旅行]]');
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('enter in the note title puts the caret into the body', (
    tester,
  ) async {
    final writes = <String>[];
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          af.AppFlowyEditorLocalizations.delegate,
        ],
        home: Scaffold(
          body: Column(
            children: [
              TextField(
                key: const ValueKey('title'),
                textInputAction: TextInputAction.next,
                onSubmitted: (_) => focus.requestFocus(),
              ),
              Expanded(
                child: DiaryEditor(
                  body: '正文',
                  focusNode: focus,
                  readOnly: false,
                  onChanged: writes.add,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title')));
    await tester.enterText(find.byKey(const ValueKey('title')), '标题');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    final sel = richState(tester).selection;
    expect(sel, af.Selection.collapsed(af.Position(path: [0])));
    expect(writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });
}
