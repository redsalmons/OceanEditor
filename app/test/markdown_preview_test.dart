import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/ui/markdown_preview.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/l10n.dart';

Widget _host(String md, {void Function(String)? onWikiLink}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Scaffold(body: MarkdownPreview(markdown: md, onWikiLink: onWikiLink)),
    );

/// All plain text rendered inside Text/Text.rich widgets.
String _allText(WidgetTester tester) {
  final StringBuffer buf = StringBuffer();
  for (final Text t in tester.widgetList<Text>(find.byType(Text))) {
    buf.write(t.data ?? t.textSpan?.toPlainText() ?? '');
    buf.write('\n');
  }
  for (final SelectableText t in tester.widgetList<SelectableText>(find.byType(SelectableText))) {
    buf.write(t.data);
    buf.write('\n');
  }
  return buf.toString();
}

void main() {
  S.zh = true; // tests are written against the zh UI
  testWidgets('renders heading, bold, italic, strike, highlight, code', (WidgetTester tester) async {
    await tester.pumpWidget(_host('# 一级标题\n\n这是一段 **粗体** 和 *斜体* 和 ~~删除~~ 和 ==高亮== 和 `code`。'));
    final String text = _allText(tester);
    expect(text, contains('一级标题'));
    expect(text, contains('粗体'));
    expect(text, contains('斜体'));
    expect(text, contains('删除'));
    expect(text, contains('高亮'));
    expect(text, contains('code'));
    // markers must not leak into rendered output
    expect(text, isNot(contains('**')));
    expect(text, isNot(contains('~~')));
    expect(text, isNot(contains('==')));
  });

  testWidgets('renders lists including tasks and nesting', (WidgetTester tester) async {
    await tester.pumpWidget(_host('- [ ] 待办一\n- [x] 已完成\n  - 子项\n1. 第一\n2. 第二'));
    final String text = _allText(tester);
    expect(text, contains('待办一'));
    expect(text, contains('已完成'));
    expect(text, contains('子项'));
    expect(find.byIcon(Icons.check_box_outline_blank), findsOneWidget);
    expect(find.byIcon(Icons.check_box), findsOneWidget);
  });

  testWidgets('renders blockquote and callout', (WidgetTester tester) async {
    await tester.pumpWidget(_host('> 普通引用\n\n> [!warning]\n> 小心风险'));
    final String text = _allText(tester);
    expect(text, contains('普通引用'));
    expect(text, contains('Warning'));
    expect(text, contains('小心风险'));
  });

  testWidgets('callout aliases, custom title and folding', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host('> [!danger] 自定义标题\n> 危险内容\n\n> [!tip]-\n> 折叠内容'),
    );
    String text = _allText(tester);
    expect(text, contains('自定义标题'));
    expect(text, contains('危险内容'));
    expect(text, contains('Tip'));
    // `-` marker starts collapsed: body hidden until the header is tapped.
    expect(text, isNot(contains('折叠内容')));
    await tester.tap(find.text('Tip'));
    await tester.pumpAndSettle();
    text = _allText(tester);
    expect(text, contains('折叠内容'));
  });

  testWidgets('renders table', (WidgetTester tester) async {
    await tester.pumpWidget(_host('| 名称 | 值 |\n| --- | --- |\n| 甲 | 1 |\n| 乙 | 2 |'));
    final String text = _allText(tester);
    for (final String s in <String>['名称', '值', '甲', '乙']) {
      expect(text, contains(s));
    }
  });

  testWidgets('renders fenced code block with language label', (WidgetTester tester) async {
    await tester.pumpWidget(_host('```dart\nvoid main() {}\n```'));
    expect(find.text('dart'), findsOneWidget);
    expect(_allText(tester), contains('void main() {}'));
  });

  testWidgets('wikilink renders alias and reports raw target on tap', (WidgetTester tester) async {
    String? tapped;
    await tester.pumpWidget(_host('[[笔记A|别名]]\n\n[[笔记B#章节]]', onWikiLink: (String t) => tapped = t));
    final String text = _allText(tester);
    expect(text, contains('别名'));
    expect(text, contains('笔记B'));
    await tester.tap(find.text('别名', findRichText: true));
    expect(tapped, '笔记A');
    await tester.tap(find.text('笔记B', findRichText: true));
    expect(tapped, '笔记B');
  });

  testWidgets('comments and frontmatter are hidden', (WidgetTester tester) async {
    await tester.pumpWidget(_host('---\ntitle: x\n---\n\n可见 %%隐藏注释%% 文本'));
    final String text = _allText(tester);
    expect(text, contains('可见'));
    expect(text, contains('文本'));
    expect(text, isNot(contains('隐藏注释')));
    expect(text, isNot(contains('title: x')));
  });

  testWidgets('unsupported syntax stays as plain text', (WidgetTester tester) async {
    await tester.pumpWidget(_host('某个 <div>html</div> 和 ![图片](http://x/y.png)'));
    final String text = _allText(tester);
    expect(text, contains('html'));
    expect(text, contains('图片'));
  });
}
