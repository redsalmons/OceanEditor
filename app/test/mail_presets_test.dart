import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/mail_presets.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/mail_account_page.dart';

void main() {
  testWidgets('account form renders the selected receive, send and auth capabilities', (tester) async {
    final controller = AppController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: MailAccountPage(controller: controller)));
    await tester.tap(find.text(S.advancedSettings));
    await tester.pumpAndSettle();
    // QQ (default) appends over IMAP: no SMTP server field, auth-code password stays.
    expect(find.text(S.serverField('SMTP')), findsNothing);
    expect(find.text(S.passwordLabel), findsOneWidget);
    await tester.tap(find.text('Outlook'));
    await tester.pumpAndSettle();
    expect(find.text(S.passwordLabel), findsNothing);
    expect(find.text(S.serverField('IMAP')), findsOneWidget);
    expect(find.text(S.authorizeAccount), findsOneWidget);
  });

  test('Gmail and Outlook both store protocol mail by IMAP APPEND into TideNode', () {
    const incoming = {'host': 'edited-imap', 'port': 993, 'security': 'ssl'};
    const outgoing = {'host': 'edited-smtp', 'port': 587, 'security': 'starttls'};
    Map<String, Object?> configFor(String domain) => kMailPresets
        .singleWhere((preset) => preset.serves(domain))
        .toConfig(address: 'user@$domain', username: 'user@$domain', incoming: incoming, outgoing: outgoing);
    final gmail = configFor('gmail.com');
    final outlook = configFor('hotmail.com');
    for (final config in [gmail, outlook, configFor('googlemail.com')]) {
      expect(config['receive'], 'imap');
      expect(config['imap'], incoming);
      expect(config['auth'], 'xoauth2');
      expect(config.containsKey('smtp'), isFalse);
      expect(config['send'], 'imap-append');
      expect(config['folder'], 'TideNode');
    }
    expect(gmail['oauthProvider'], 'gmail');
    expect(outlook['oauthProvider'], 'microsoft');
  });

  test('a Gmail account saved with SMTP is rebuilt as IMAP APPEND', () {
    final cfg = presetConfigFor({
      'address': 'a@gmail.com',
      'username': 'a@gmail.com',
      'imap': {'host': 'imap.gmail.com', 'port': 993, 'security': 'ssl'},
      'smtp': {'host': 'smtp.gmail.com', 'port': 465, 'security': 'ssl'},
    });
    expect(cfg.containsKey('smtp'), isFalse);
    expect(cfg['send'], 'imap-append');
    expect(cfg['folder'], 'TideNode');
    expect(cfg['oauthProvider'], 'gmail');
  });

  test('custom profile preserves the explicit login and password auth default', () {
    const custom = kCustomPreset;
    final cfg = custom.toConfig(address: 'a@example.com', username: 'account', incoming: {}, outgoing: {});
    expect(custom.needsPasswordField, isTrue);
    expect(custom.showsSmtpServer, isTrue);
    expect(cfg['username'], 'account');
    expect(cfg.containsKey('oauthProvider'), isFalse);
    expect(cfg.containsKey('auth'), isFalse);
  });
}
