import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/io/pdf_image_exporter.dart';
import 'package:oceandiary/io/pdf_text_exporter.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/editor_pane.dart';

import 'memory_secret_store.dart';

/// A controller with a note already selected; the core-backed lookups the
/// editor pane happens to call are stubbed so no native library is needed.
class _FakeController extends AppController {
  _FakeController(Map<String, dynamic> n)
    : super(secrets: MemorySecretStore()) {
    current = n;
    selectedId = n['dairy_id'] as String;
  }

  @override
  List<Map<String, dynamic>> linksFor(String id) =>
      const <Map<String, dynamic>>[];

  @override
  List<Map<String, dynamic>> backlinksFor(String id) =>
      const <Map<String, dynamic>>[];
}

/// Builds a note map like the controller hands the UI.
Map<String, dynamic> note(String body, {String title = '样例笔记'}) =>
    <String, dynamic>{
      'dairy_id': '00000000-0000-0000-0000-0000000000ab',
      'title': title,
      'body': body,
      'folder': '',
      'tags': <String>['日记', '导出'],
      'pinned': false,
      'deleted': false,
      'placeholder': false,
      'created_at': 1760000000,
      'updated_at': 1765000000,
    };

const body = '''# 第一天
这是**加粗**和*斜体*、`code` 还有==高亮==和[[别的笔记|链接别名]]、%%隐藏备注%%。
- [x] 已完成任务
- [ ] 待办任务
- 普通无序项
1. 编号一
2. 编号二
> 普通引用。
> [!warning] 注意标题
> 标注块正文。
```python
def hello(name):
    # 注释
    return "hi " + name
```
```mermaid
mindmap
  root((计划))
    上午
      写稿
    下午
```
| 列一 | 列二 |
| --- | --- |
| a | b |
```''';

void main() {
  S.zh = true;

  setUpAll(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('image and text PDFs are produced for a real note', (
    tester,
  ) async {
    final Map<String, dynamic> n = note('$body\n${'长文' * 3000}');
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // The exporter awaits endOfFrame between captures and toImage/toByteData
    // are engine futures: they only complete on the real event loop, so the
    // whole flow must run inside runAsync with real frames pumped manually.
    late final Uint8List img;
    await tester.runAsync(() async {
      final Completer<Uint8List> capture = Completer<Uint8List>();
      const PdfImageExporter()
          .build(context, n)
          .then(capture.complete, onError: capture.completeError);
      for (int i = 0; i < 500 && !capture.isCompleted; i++) {
        await tester.pump();
        await Future<void>.delayed(Duration.zero);
      }
      if (!capture.isCompleted) fail('image PDF capture never finished');
      img = await capture.future;
    });
    final txt = await const PdfTextExporter().build(context, n);
    expect(img.sublist(0, 5), utf8.encode('%PDF-'));
    expect(txt.sublist(0, 5), utf8.encode('%PDF-'));

    final dir = Directory('${Directory.systemTemp.path}/od-export-check')
      ..createSync(recursive: true);
    File('${dir.path}/image.pdf').writeAsBytesSync(img);
    File('${dir.path}/text.pdf').writeAsBytesSync(txt);
    // Long notes must split into several pages in both formats.
    expect(
      RegExp(
        r'/Type */Page\b',
      ).allMatches(utf8.decode(img, allowMalformed: true)).length,
      greaterThan(1),
    );
    expect(
      RegExp(
        r'/Type */Page\b',
      ).allMatches(utf8.decode(txt, allowMalformed: true)).length,
      greaterThan(1),
    );
  });

  testWidgets('export menu offers the three formats', (tester) async {
    final Map<String, dynamic> n = note('hi');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: EditorPane(
            controller: _FakeController(n),
            showBack: false,
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出'));
    await tester.pumpAndSettle();
    expect(find.text(S.exportPdfImage), findsOneWidget);
    expect(find.text(S.exportPdfFile), findsOneWidget);
    expect(find.text('Markdown'), findsOneWidget);
  });
}
