import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/main.dart';

import '../test/memory_secret_store.dart';

/// Desktop behaviour (macOS / Windows / Linux): Ctrl shortcuts, which are the only route on Windows/Linux because
/// Win+K/N/S belong to the OS, and saving on a window close request. Storage is in-memory so this runs everywhere.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final bool mobile = Platform.isIOS || Platform.isAndroid;

  late Directory dir;
  late AppController c;

  Future<void> launch(WidgetTester tester) async {
    dir = Directory.systemTemp.createTempSync('od_desktop_');
    c = AppController(secrets: MemorySecretStore(), dataDir: () async => dir);
    if (Platform.isMacOS) {
      // Same as diary_editor_test: the macOS test window starts small (single-stack layout).
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    await tester.pumpWidget(OceanDiaryApp(controller: c, locale: const Locale('zh')));
    for (int i = 0; i < 40 && !c.ready && c.fatalError == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.fatalError, isNull);
    await tester.pumpAndSettle();
  }

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    dir.deleteSync(recursive: true);
  }

  testWidgets('Ctrl+N, Ctrl+K and Ctrl+S', skip: mobile, (WidgetTester tester) async {
    await launch(tester);
    final int before = c.allNotes.length;
    await ctrl(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(c.selectedId, isNotNull);

    final String id = c.selectedId!;
    await tester.enterText(find.widgetWithText(TextField, '标题'), 'Ctrl 保存');
    await ctrl(tester, LogicalKeyboardKey.keyS);
    expect(c.core.noteGet(id)['title'], 'Ctrl 保存', reason: 'Ctrl+S must save before the 350ms debounce');
    expect(c.allNotes.length, before + 1);

    await ctrl(tester, LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    final TextField search = tester.widget<TextField>(find.widgetWithText(TextField, '搜索'));
    expect(search.focusNode!.hasFocus, isTrue);
    await close(tester);
  });

  testWidgets('window close request saves the pending edit', skip: mobile, (WidgetTester tester) async {
    await launch(tester);
    await ctrl(tester, LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    final String id = c.selectedId!;
    await tester.enterText(find.widgetWithText(TextField, '标题'), '关窗前的修改');
    expect(c.saveState, SaveState.dirty);

    // Same path as a desktop window close (Windows WM_CLOSE, macOS/Linux quit): System.requestAppExit.
    final AppExitResponse response = await tester.binding.handleRequestAppExit();
    expect(response, AppExitResponse.exit);
    expect(c.core.noteGet(id)['title'], '关窗前的修改');
    await close(tester);
  });
}
