import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/main.dart' as app;

import '../test/isolated_app.dart';
import 'app_test.dart' show waitForHome;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('en locale renders the English UI', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1680, 1050);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    app.main(controller: isolatedController(), locale: const Locale('en'));
    await waitForHome(tester);
    expect(S.zh, isFalse);
    // ignore: avoid_print
    print('TEXTS=${tester.widgetList(find.byType(Text)).map((w) => (w as Text).data).where((s) => s != null && s.isNotEmpty).toSet().toList()}');
    expect(find.text('All Notes'), findsWidgets);
    expect(find.text('New Note'), findsOneWidget);
  });
}
