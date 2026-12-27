import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/editor_pane.dart';
import 'package:oceandiary/ui/home_page.dart';
import 'package:oceandiary/ui/note_list_pane.dart';
import 'package:oceandiary_core/oceandiary_core.dart';

import '../test/rich_input.dart';
import 'package:oceandiary/l10n.dart';

class _IsolatedController extends AppController {
  _IsolatedController(this.core);
  @override
  final OceanCore core;
}

void main() {
  S.zh = true; // tests are written against the zh UI
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('fresh note edits in place and reopens from encrypted storage', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('od_editor_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final identity = OceanCore.generateIdentity(
      accountId: 'editor_test',
      deviceName: 'test',
    );
    final core = OceanCore.open(
      dbPath: '${dir.path}/test.db',
      secretBlob: identity.secretBlob,
    );
    addTearDown(core.close);
    final c = _IsolatedController(core);
    addTearDown(c.dispose);
    if (Platform.isMacOS) {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: HomePage(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    final desktop = tester.getSize(find.byType(HomePage)).width >= kTablet;
    Future<void> newNote() async {
      final mod = Platform.isMacOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(mod);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(mod);
    }

    if (desktop) {
      await newNote();
    } else {
      await tester.tap(find.byIcon(Icons.add));
    }
    await tester.pumpAndSettle();
    expect(find.byType(NoteListPane), desktop ? findsOneWidget : findsNothing);
    expect(find.byType(af.AppFlowyEditor), findsOneWidget);
    final strip = find.byKey(const ValueKey('format-tool-strip'));
    final railLeft = tester.getTopLeft(strip).dx;
    expect(railLeft, closeTo(tester.getTopLeft(find.byType(EditorPane)).dx, 1));
    expect(
      tester.getTopLeft(find.widgetWithText(TextField, '标题')).dx,
      closeTo(tester.getTopLeft(find.byType(af.AppFlowyEditor)).dx, 1),
    );
    final id = c.selectedId!;
    await tester.enterText(find.widgetWithText(TextField, '标题'), '实时排版');
    await startBody(tester);
    await typeBody(tester, '# 今天\n**重点**\n- [ ] 父\n子');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(core.noteGet(id)['body'], '# 今天\n**重点**\n- [ ] 父\n  - [ ] 子');
    expect(find.text('重点', findRichText: true), findsWidgets);
    expect(find.text('**重点**', findRichText: true), findsNothing);
    if (desktop) {
      await newNote();
    } else {
      await tester.tap(find.text('返回'));
    }
    await tester.pumpAndSettle();
    expect(find.byType(NoteListPane), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(NoteListPane),
        matching: find.text('实时排版'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NoteListPane), desktop ? findsOneWidget : findsNothing);
    final doc = richState(tester).document;
    expect(doc.first!.type, af.HeadingBlockKeys.type);
    expect(doc.nodeAtPath([2, 0])?.delta?.toPlainText(), '子');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('status bar slider widens the text column from 720', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('od_width_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final identity = OceanCore.generateIdentity(
      accountId: 'width_test',
      deviceName: 'test',
    );
    final core = OceanCore.open(
      dbPath: '${dir.path}/test.db',
      secretBlob: identity.secretBlob,
    );
    addTearDown(core.close);
    final c = _IsolatedController(core);
    addTearDown(c.dispose);
    await tester.binding.setSurfaceSize(const Size(1600, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: const [af.AppFlowyEditorLocalizations.delegate],
        home: HomePage(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    double titleWidth() =>
        tester.getSize(find.widgetWithText(TextField, '标题')).width;
    // 720 column minus 20 px padding on each side.
    expect(titleWidth(), closeTo(680, 1));
    final slider = find.byKey(const ValueKey('text-width-slider'));
    await tester.drag(slider, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(c.textWidth.value, greaterThan(kDefaultTextWidth));
    expect(titleWidth(), greaterThan(700));
    await tester.pumpWidget(const SizedBox());
  });
}
