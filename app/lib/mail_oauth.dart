/// OAuth2 authorization for mail presets (OceanDiary_邮箱OAuth2认证设计文档).
///
/// UI glue only: this file owns the WebView carrier (a separate window on desktop, a pushed page on
/// mobile) and the redirect interception. PKCE, token exchange and id_token parsing live in the
/// native core (od_oauth.cpp) and are reached through the OceanCore FFI.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/material.dart';
import 'package:oceandiary_core/oceandiary_core.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'l10n.dart';

/// Tokens plus the authorized address, back from the native token exchange.
class OAuthResult {
  const OAuthResult({required this.accessToken, required this.refreshToken, required this.email, required this.expiresIn});
  final String accessToken;

  /// Long-lived; goes to the platform secure store (mailSecret slot), never to disk.
  final String refreshToken;
  final String email;
  final int expiresIn;
}

/// Authorization finished abnormally (never thrown for a user-initiated cancel — that returns null).
class OAuthException implements Exception {
  const OAuthException(this.code);
  final String code; // 'state_mismatch' | 'denied:<error>' | 'no_refresh_token'
  @override
  String toString() => 'OAuthException($code)';
}

/// Runs the full authorize flow for [provider] ("gmail" / "microsoft") and returns its tokens, or
/// null when the user closes the window / leaves the page without finishing. [loginHint] pre-fills
/// the account field on the provider's sign-in page.
Future<OAuthResult?> authorizeMailAccount(BuildContext context, String provider, {required String caBundle, String? loginHint}) async {
  final Map<String, dynamic> cfg = OceanCore.oauthConfig(provider);
  final Map<String, dynamic> pkce = OceanCore.oauthPkce();
  final String state = _randomState();
  final String challenge = pkce['challenge'] as String;
  final bool mobile = Platform.isAndroid || Platform.isIOS;
  String redirect = cfg['redirect_uri'] as String;
  final String? callback;
  if (mobile && provider == 'gmail') {
    // Google refuses sign-in inside embedded WebViews (403 disallowed_useragent): mobile goes
    // through the system browser and a loopback listener receives the redirect.
    final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    redirect = 'http://127.0.0.1:${server.port}';
    if (!context.mounted) {
      await server.close(force: true);
      return null;
    }
    callback = await _authorizeInBrowser(context, server, _authorizeUrl(cfg, redirect, state, challenge, loginHint));
  } else {
    // OAuth sessions are cookie-bound: a remembered login would silently reuse the previous
    // mailbox and block adding a second account at the same provider. Wipe web storage first.
    final String url = _authorizeUrl(cfg, redirect, state, challenge, loginHint);
    callback = mobile ? await _authorizeInPage(context, url, redirect) : await _authorizeInWindow(url, redirect);
  }
  if (callback == null) return null;

  final Uri uri = Uri.parse(callback);
  if (uri.queryParameters['state'] != state) throw const OAuthException('state_mismatch');
  if (uri.queryParameters.containsKey('error')) throw OAuthException('denied:${uri.queryParameters['error']}');
  final String? code = uri.queryParameters['code'];
  if (code == null || code.isEmpty) throw const OAuthException('denied:no_code');

  final Map<String, dynamic> t = await Isolate.run(() => OceanCore.oauthExchange(<String, Object?>{
        'provider': provider,
        'code': code,
        'verifier': pkce['verifier'],
        'redirect_uri': redirect,
        'caBundle': caBundle,
      }));
  final String refresh = t['refresh_token'] as String? ?? '';
  if (refresh.isEmpty) throw const OAuthException('no_refresh_token');
  return OAuthResult(
    accessToken: t['access_token'] as String,
    refreshToken: refresh,
    email: t['email'] as String? ?? '',
    expiresIn: (t['expires_in'] as num?)?.toInt() ?? 3600,
  );
}

String _randomState() {
  final Random r = Random.secure();
  return List<String>.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

String _authorizeUrl(Map<String, dynamic> cfg, String redirect, String state, String challenge, String? loginHint) {
  final String query = Uri(queryParameters: <String, String>{
    'client_id': cfg['client_id'] as String,
    'redirect_uri': redirect,
    'response_type': 'code',
    'scope': cfg['scope'] as String,
    'state': state,
    'code_challenge': challenge,
    'code_challenge_method': 'S256',
    if (loginHint != null && loginHint.isNotEmpty) 'login_hint': loginHint,
  }).query;
  final String extra = cfg['extra_auth'] as String;
  return '${cfg['authorize_url']}?$query${extra.isEmpty ? '' : '&$extra'}';
}

/// True when [u] is the provider's redirect target: exact match or the registered origin followed
/// by a path/query boundary — a bare `http://localhost` must not match `http://localhost.evil.com`.
bool _isCallback(String u, String redirect) {
  if (!u.startsWith(redirect)) return false;
  if (u.length == redirect.length) return true;
  return '/?#'.contains(u[redirect.length]);
}

/// Desktop carrier: a separate WebView window. The redirect target is never actually loaded —
/// the navigation request callback hands back the URL and vetoes the navigation.
Future<String?> _authorizeInWindow(String url, String redirect) async {
  await WebviewWindow.clearAll();
  // The window title shows this fallback only until the page reports its own title, which is
  // exactly the loading window — it doubles as the progress hint next to the Stop button.
  final Webview webview = await WebviewWindow.create(configuration: CreateConfiguration(title: '⏳ ${S.authorizing}'));
  final Completer<String?> done = Completer<String?>();
  await webview.setOnUrlRequestCallback((String u) {
    if (_isCallback(u, redirect)) {
      if (!done.isCompleted) done.complete(u);
      webview.close();
      return false;
    }
    return true;
  });
  unawaited(webview.onClose.then((_) {
    if (!done.isCompleted) done.complete(null); // user closed the window → cancel
  }));
  await webview.launch(url);
  return done.future;
}

Future<String?> _authorizeInPage(BuildContext context, String url, String redirect) async {
  await WebViewCookieManager().clearCookies();
  if (!context.mounted) return null;
  return Navigator.of(context).push<String?>(
    MaterialPageRoute<String?>(builder: (_) => _OAuthPage(url: url, redirect: redirect)),
  );
}

Future<String?> _authorizeInBrowser(BuildContext context, HttpServer server, String url) async {
  try {
    return await Navigator.of(context).push<String?>(
      MaterialPageRoute<String?>(builder: (_) => _BrowserAuthPage(server: server, url: url)),
    );
  } finally {
    await server.close(force: true);
  }
}

/// Mobile system-browser carrier (Custom Tabs / SFSafariViewController): waits for the browser to hit
/// the loopback redirect and pops with that URL; leaving the page cancels.
class _BrowserAuthPage extends StatefulWidget {
  const _BrowserAuthPage({required this.server, required this.url});
  final HttpServer server;
  final String url;

  @override
  State<_BrowserAuthPage> createState() => _BrowserAuthPageState();
}

class _BrowserAuthPageState extends State<_BrowserAuthPage> {
  late final StreamSubscription<HttpRequest> _requests;

  @override
  void initState() {
    super.initState();
    _requests = widget.server.listen(_onRequest);
    _open();
  }

  @override
  void dispose() {
    _requests.cancel();
    super.dispose();
  }

  Future<void> _open() => launchUrl(Uri.parse(widget.url), mode: LaunchMode.inAppBrowserView);

  Future<void> _onRequest(HttpRequest req) async {
    final Map<String, String> q = req.uri.queryParameters;
    if (!q.containsKey('state')) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    unawaited(_requests.cancel());
    req.response.headers.contentType = ContentType.html;
    req.response.write('<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
        '<p style="font:18px sans-serif;margin:40px;text-align:center">${S.authorizedReturn}</p>');
    await req.response.close();
    await closeInAppWebView();
    if (mounted) Navigator.of(context).pop('http://127.0.0.1:${widget.server.port}${req.uri}');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(leading: const CloseButton(), title: Text(S.authorizing)),
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(S.authorizeInBrowser),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: _open, child: Text(S.reopenBrowser)),
        ]),
      ),
    );
  }
}

/// Mobile carrier: a full-screen page with a system WebView; pops with the intercepted redirect URL.
class _OAuthPage extends StatefulWidget {
  const _OAuthPage({required this.url, required this.redirect});
  final String url;
  final String redirect;

  @override
  State<_OAuthPage> createState() => _OAuthPageState();
}

class _OAuthPageState extends State<_OAuthPage> {
  bool _loading = true;
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) => setState(() => _loading = false),
      onNavigationRequest: (NavigationRequest req) {
        if (_isCallback(req.url, widget.redirect)) {
          Navigator.of(context).pop(req.url);
          return NavigationDecision.prevent;
        }
        return NavigationDecision.navigate;
      },
    ))
    ..loadRequest(Uri.parse(widget.url));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Row(children: <Widget>[
          if (_loading)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text(S.authorizing),
        ]),
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}
