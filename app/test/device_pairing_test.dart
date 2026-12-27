import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/devices_page.dart';

import 'memory_secret_store.dart';

class _Devices extends AppController {
  _Devices() : super(secrets: MemorySecretStore());
  String? checked;

  @override
  void approveDevice(String id) {
    checked = id;
    devices.single['trust'] = 'awaiting_identity';
    notifyListeners();
  }
}

void main() {
  testWidgets('confirmation uses the discovery fingerprint before a serial or device name exists', (tester) async {
    S.zh = false;
    final c = _Devices();
    c.status = {'pairing_fp': 'local-fingerprint'};
    c.devices = [
      {'pairing_fp': 'remote-fingerprint', 'pairing_id': 'pair:remote-fingerprint', 'trust': 'pending'},
    ];
    await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: DevicesPage(controller: c)));
    expect(find.text('local-fingerprint'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('remote-fingerprint'), findsOneWidget);
    await tester.tap(find.text(S.approveAfterCheck));
    await tester.pump();
    expect(c.checked, 'pair:remote-fingerprint');
    expect(find.text(S.awaitingIdentity), findsOneWidget);
    expect(find.text(S.approveAfterCheck), findsNothing);
    expect(find.text(S.trustTrusted), findsNothing);
  });
}
