import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/code_highlight.dart';
import 'package:oceandiary/ui/diary_document.dart';
import 'package:oceandiary/ui/diary_editor.dart';
import 'package:oceandiary/ui/mermaid_preview.dart';

import 'rich_input.dart';
import 'package:oceandiary/l10n.dart';

double? _fontSizeOf(WidgetTester tester, String needle) {
  double? found;
  void walk(InlineSpan span) {
    if (span is TextSpan) {
      if (span.text?.contains(needle) ?? false) {
        found ??= span.style?.fontSize;
      }
      for (final c in span.children ?? const <InlineSpan>[]) {
        walk(c);
      }
    }
  }

  for (final el in tester.elementList(find.byType(RichText))) {
    walk((el.widget as RichText).text);
    if (found != null) return found;
  }
  return null;
}

void main() {
  S.zh = true; // tests are written against the zh UI
  test('mermaid mindmap parses into a ranked tree', () {
    final d = MermaidDiagram.parse(
      'mindmap\n  root((主题))\n    分支一\n      子项\n    分支二',
    )!;
    expect(d.nodes.map((n) => n.label), ['主题', '分支一', '子项', '分支二']);
    expect(d.edges, [(0, 1), (1, 2), (0, 3)]);
    expect(d.rankOf, [0, 1, 2, 1]);
    expect(d.horizontal, isTrue);
  });

  test('mermaid flowchart parses edges, labels and ranks', () {
    final d = MermaidDiagram.parse(
      'flowchart TD\n  A[开始] --> B{判断}\n  B --> C[结束]',
    )!;
    expect(d.nodes.map((n) => n.label), ['开始', '判断', '结束']);
    expect(d.edges, [(0, 1), (1, 2)]);
    expect(d.rankOf, [0, 1, 2]);
    expect(d.horizontal, isFalse);
  });

  test('mermaid flowchart chains and LR orientation', () {
    final d = MermaidDiagram.parse('graph LR\n  A --> B --> C')!;
    expect(d.edges, [(0, 1), (1, 2)]);
    expect(d.horizontal, isTrue);
    expect(MermaidDiagram.parse('not mermaid at all'), isNull);
  });

  test('highlighter colors keywords, strings and comments', () {
    const h = CodeHighlighter(
      keyword: Colors.blue,
      string: Colors.green,
      comment: Colors.grey,
      number: Colors.red,
    );
    final span = h.highlight(
      'int x = "hi"; // note\nreturn x;',
      'java',
      const TextStyle(),
    );
    final plain = span.toPlainText();
    expect(plain, 'int x = "hi"; // note\nreturn x;');
    final colors = {
      for (final c in span.children!)
        if (c is TextSpan && c.style?.color != null)
          c.text!: c.style!.color!,
    };
    expect(colors['int'], Colors.blue);
    expect(colors['"hi"'], Colors.green);
    expect(colors['// note'], Colors.grey);
    expect(colors['return'], Colors.blue);
    expect(
      h.highlight('x = 1', 'unknown-lang', const TextStyle()).children!.length,
      greaterThan(0),
    );
  });

  testWidgets('code block card shows language header and edit button', (
    tester,
  ) async {
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          af.AppFlowyEditorLocalizations.delegate,
        ],
        home: Scaffold(
          body: DiaryEditor(
            body: '标题\n\n```java\nSystem.out.println(1);\n```\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('java'), findsWidgets);
    expect(find.byTooltip('单独编辑'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('modal editor writes back language and content', (tester) async {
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
            body: '```java\nold();\n```\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('单独编辑'));
    await tester.pumpAndSettle();
    expect(find.text('编辑嵌入块'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField).last,
      'int main() { return 0; }',
    );
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(saved, '```java\nint main() { return 0; }\n```\n');
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('cancel leaves the block unchanged', (tester) async {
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
            body: '```python\nprint(1)\n```\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('单独编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'print(2)');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saved, '');
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('block menu inserts an embed block after the current line', (
    tester,
  ) async {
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
            body: '第一行\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    richState(tester).selection = af.Selection.collapsed(
      af.Position(path: [0], offset: 3),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('块'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('代码块'));
    await tester.pumpAndSettle();
    expect(saved, '第一行\n```plain\n\n```\n\n');
    expect(
      richState(tester).document.nodeAtPath([1])!.type,
      'code',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('块'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('流程图'));
    await tester.pumpAndSettle();
    expect(
      richState(tester).document.nodeAtPath([2])!.attributes['language'],
      'mermaid',
    );
    expect(saved, contains('flowchart TD'));
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('callout menu inserts a typed callout with caret in body', (
    tester,
  ) async {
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
            body: '第一行\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (v) => saved = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    richState(tester).selection = af.Selection.collapsed(
      af.Position(path: [0], offset: 3),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('标注（Callout）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('警告'));
    await tester.pumpAndSettle();
    final quote = richState(tester).document.nodeAtPath([1])!;
    expect(quote.type, af.QuoteBlockKeys.type);
    expect(quote.delta!.toPlainText(), '[!warning]');
    expect(
      richState(tester).selection,
      af.Selection.collapsed(af.Position(path: [1, 0])),
    );
    expect(
      richState(tester).document.root.children.last.type,
      af.ParagraphBlockKeys.type,
    );
    expect(saved, '第一行\n> [!warning]\n> \n');
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('mermaid block renders read-only diagram, no editable source', (
    tester,
  ) async {
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          af.AppFlowyEditorLocalizations.delegate,
        ],
        home: Scaffold(
          body: DiaryEditor(
            body: '```mermaid\nmindmap\n  root((主题))\n    分支\n```\n\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MermaidPreview), findsOneWidget);
    expect(find.byTooltip('单独编辑'), findsOneWidget);
    // The diagram block contains no rich text field, so the source cannot be
    // edited inline.
    expect(find.textContaining('root', findRichText: true), findsNothing);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('a code block typed at the end gets a paragraph below it', (
    tester,
  ) async {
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
    await startBody(tester);
    await typeBody(tester, '```java\nint x;');
    expect(richState(tester).document.first!.type, 'code');
    expect(
      richState(tester).document.last!.type,
      af.ParagraphBlockKeys.type,
    );
    // Enter on an empty last line exits below the block.
    await typeBody(tester, '\n\n');
    expect(richState(tester).document.last!.delta!.isEmpty, isTrue);
    expect(saved, contains('```java\nint x;\n```'));
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('callout renders as card, marker hidden until caret enters', (
    tester,
  ) async {
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          af.AppFlowyEditorLocalizations.delegate,
        ],
        home: Scaffold(
          body: DiaryEditor(
            body: '前文\n\n> [!warning]\n> 小心风险\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Warning'), findsOneWidget);
    expect(
      find.textContaining('小心风险', findRichText: true),
      findsOneWidget,
    );
    // The marker line stays in the delta but renders at invisible size.
    expect(_fontSizeOf(tester, '[!warning]'), lessThan(1));
    // Caret inside the callout shows the marker line again for editing.
    final doc = richState(tester).document;
    final qIdx = doc.root.children
        .toList()
        .indexWhere((n) => n.type == af.QuoteBlockKeys.type);
    richState(tester).selection = af.Selection.collapsed(
      af.Position(path: [qIdx], offset: 0),
    );
    await tester.pumpAndSettle();
    expect(_fontSizeOf(tester, '[!warning]'), greaterThan(10));
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  test('consecutive quote lines merge into one quote node', () {
    const src = '> [!warning]\n> 小心风险\n> 更多\n';
    final bridge = DiaryDocument(src);
    final quotes = bridge.document.root.children
        .where((n) => n.type == af.QuoteBlockKeys.type)
        .toList();
    expect(quotes, hasLength(1));
    expect(quotes.first.delta!.toPlainText(), '[!warning]');
    expect(
      quotes.first.children
          .map((n) => n.delta!.toPlainText()),
      ['小心风险', '更多'],
    );
    expect(bridge.markdown(), src);
  });

  test('quote children serialize with the `>` prefix', () {
    const src = '> [!warning] nihao\n> - [ ] test\n> - [x] done\n';
    final bridge = DiaryDocument(src);
    final quotes = bridge.document.root.children
        .where((n) => n.type == af.QuoteBlockKeys.type)
        .toList();
    expect(quotes, hasLength(1));
    final quote = quotes.first;
    expect(quote.delta!.toPlainText(), '[!warning] nihao');
    final children = quote.children.toList();
    expect(children, hasLength(2));
    expect(children.first.type, af.TodoListBlockKeys.type);
    expect(bridge.markdown(), src);
  });

  test('list inside quote tolerates stray leading space', () {
    const src = '> [!warning] nihao\n>  - [ ] data\n';
    final bridge = DiaryDocument(src);
    final quote = bridge.document.root.children.firstWhere(
      (n) => n.type == af.QuoteBlockKeys.type,
    );
    expect(quote.children.first.type, af.TodoListBlockKeys.type);
  });

  testWidgets('enter on callout marker line jumps into the body', (
    tester,
  ) async {
    final focus = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [
          af.AppFlowyEditorLocalizations.delegate,
        ],
        home: Scaffold(
          body: DiaryEditor(
            body: '> [!warning]\n> body\n',
            focusNode: focus,
            readOnly: false,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final quote = richState(tester).document.root.children.firstWhere(
      (n) => n.type == af.QuoteBlockKeys.type,
    );
    richState(tester).selection = af.Selection.collapsed(
      af.Position(path: quote.path, offset: 4),
    );
    await tester.pumpAndSettle();
    await typeBody(tester, '\n');
    await tester.pumpAndSettle();
    // The marker line is untouched and the caret sits in the first
    // body child block.
    expect(quote.delta!.toPlainText(), '[!warning]');
    final sel = richState(tester).selection!;
    expect(sel.start.offset, 0);
    expect(sel.start.path.length, quote.path.length + 1);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  test('trailing quote gets a paragraph for caret escape', () {
    final bridge = DiaryDocument('text\n> [!note] end');
    final last = bridge.document.root.children.last;
    expect(last.type, af.ParagraphBlockKeys.type);
    expect(last.delta!.isEmpty, isTrue);
  });

  test('plain quote with a list nests the list as children', () {
    const src = '> intro\n> - a\n>   - b\n';
    final bridge = DiaryDocument(src);
    final quote = bridge.document.root.children.firstWhere(
      (n) => n.type == af.QuoteBlockKeys.type,
    );
    expect(quote.delta!.toPlainText(), 'intro');
    final bullet = quote.children.first;
    expect(bullet.type, af.BulletedListBlockKeys.type);
    expect(bullet.children.first.delta!.toPlainText(), 'b');
    expect(bridge.markdown(), src);
  });

  test('code fence serialization keeps language and literal body', () {
    const src = '```mermaid\nmindmap\n  root((主题))\n    分支\n```\n';
    final bridge = DiaryDocument(src);
    final node = bridge.document.nodeAtPath([0])!;
    expect(node.type, 'code');
    expect(node.attributes['language'], 'mermaid');
    expect(bridge.markdown(), src);
  });
}
