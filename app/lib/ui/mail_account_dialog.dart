import 'package:flutter/material.dart';

import '../controller.dart';
import '../l10n.dart';
import '../mail_oauth.dart';
import '../mail_presets.dart';
import '../mail_accounts.dart';
import 'mail_account_page.dart';

/// Explains a sync problem; retryable ones offer an immediate retry.
Future<void> showSyncAlertDialog(BuildContext context, AppController c, SyncAlert alert) => showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(alert.title),
        content: SizedBox(width: 460, child: SelectableText(alert.message)),
        actions: <Widget>[
          if (alert.key.startsWith('send:AUTH_FAILED') || alert.key.startsWith('send:TLS_FAILED'))
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailAccountPage(controller: c)));
              },
              child: Text(S.mailConfig),
            ),
          if (alert.retry)
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                c.retrySendNow();
              },
              child: Text(S.retryNow),
            ),
          if (alert.key.endsWith(':AUTH_FAILED'))
            FilledButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                _reauthorize(context, c);
              },
              child: Text(S.reauthorize),
            ),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(S.gotIt)),
        ],
      ),
    );

/// One-tap re-authorization for an OAuth account whose grant expired or was revoked: runs the
/// provider's authorize flow for the stored address and persists the fresh grant through the
/// current preset, which also migrates the account to the latest send mode and sync folder.
/// Password accounts (and a missing active account) fall back to the account page.
Future<void> _reauthorize(BuildContext context, AppController c) async {
  final Map<String, dynamic>? cfg = c.mailConfig;
  final String? provider = cfg?['oauthProvider'] as String?;
  if (cfg == null || provider == null) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailAccountPage(controller: c)));
    return;
  }
  try {
    final OAuthResult? t = await authorizeMailAccount(context, provider,
        caBundle: AppController.caBundlePath, loginHint: cfg['address'] as String);
    if (t == null || !context.mounted) return;
    final String address = cfg['address'] as String;
    if (t.email.isNotEmpty && mailKey(t.email) != mailKey(address)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(S.errAddressMismatch(t.email))));
      return;
    }
    await c.saveOAuthMailAccount(presetConfigFor(cfg), t);
  } on OAuthException catch (e) {
    if (!context.mounted) return;
    final String msg = switch (e.code) {
      'state_mismatch' => S.errOAuthState,
      'no_refresh_token' => S.errOAuthNoRefresh,
      _ => S.errOAuthDenied,
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}
