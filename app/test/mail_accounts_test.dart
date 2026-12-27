import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/mail_accounts.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/mail_account_page.dart';

class _Controller extends AppController {
  _Controller(this.accounts) { mailConfig = accounts.last; }
  final List<Map<String, dynamic>> accounts;
  @override
  Iterable<Map<String, dynamic>> get mailConfigs => accounts;
}

void main() {
  test('migration, upsert, credential rotation and deletion are scoped to the email key', () {
    final store = <String, dynamic>{
      'mailConfig': jsonEncode({'address': 'Alice@outlook.com'}),
      'mailSecret': 'original',
    };
    final accounts = MailAccounts(store)..migrate();
    accounts.put({'address': 'bob@gmail.com'}, 'bob');
    accounts.put({'address': ' alice@OUTLOOK.com ', 'timeout': 23}, 'replacement');
    accounts.rotate('alice@outlook.com', 'original', 'stale');
    final reopened = MailAccounts(jsonDecode(jsonEncode(store)) as Map<String, dynamic>);
    expect(reopened.active, 'alice@outlook.com');
    expect(reopened.configs, hasLength(2));
    expect(reopened.configs.first['timeout'], 23);
    expect(reopened.secret('alice@outlook.com'), 'replacement');
    reopened.remove('bob@gmail.com');
    expect(reopened.secret('bob@gmail.com'), isNull);
    expect(reopened.active, 'alice@outlook.com');
    expect(store.containsKey('mailSecret'), isFalse);
  });

  testWidgets('opens the active Outlook form; selecting and adding do not switch sync', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = _Controller([
      {'address': 'a@gmail.com', 'imap': {'host': 'imap.gmail.com', 'port': 993},
       'smtp': {'host': 'smtp.gmail.com', 'port': 465}},
      {'address': 'b@outlook.com', 'imap': {'host': 'outlook.office365.com', 'port': 993}},
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: MailAccountPage(controller: c)));
    String address() => tester.widget<TextField>(find.widgetWithText(TextField, S.emailAddress)).controller!.text;
    expect(address(), 'b@outlook.com');
    await tester.tap(find.text('a@gmail.com'));
    await tester.pumpAndSettle();
    expect(address(), 'a@gmail.com');
    await tester.tap(find.text(S.newAccount));
    await tester.pumpAndSettle();
    expect(address(), isEmpty);
    expect(c.mailConfig!['address'], 'b@outlook.com');
  });
}
