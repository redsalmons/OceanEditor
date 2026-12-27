import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:oceandiary_core/oceandiary_core.dart';

import '../controller.dart';
import '../l10n.dart';
import '../mail_accounts.dart';
import '../mail_oauth.dart';
import '../mail_presets.dart';
import '../theme.dart';

/// 邮箱配置页：上半部分是已添加的账号，下半部分是添加/编辑表单。
/// 预设常量在 mail_presets.dart（kMailPresets），文案在 S.mailPresets（同序，末位为自定义）。
class MailAccountPage extends StatefulWidget {
  const MailAccountPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<MailAccountPage> createState() => _MailAccountPageState();
}

class _MailAccountPageState extends State<MailAccountPage> {
  final TextEditingController _address = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _secret = TextEditingController();
  final TextEditingController _smtpHost = TextEditingController();
  final TextEditingController _smtpPort = TextEditingController();
  final TextEditingController _imapHost = TextEditingController();
  final TextEditingController _imapPort = TextEditingController();
  String _smtpSecurity = 'ssl';
  String _imapSecurity = 'ssl';
  final TextEditingController _timeout = TextEditingController();
  bool _allowInsecure = false;
  int _preset = 0;
  bool _busy = false;
  String? _selected;
  bool get _editing => _selected != null;
  bool _showSecret = false;
  bool _advancedOpen = false;
  OAuthResult? _oauth;
  String? _result;
  bool _resultOk = false;

  bool get _isCustom => _preset == kCustomPresetIndex;
  MailPreset get _presetDef => _isCustom ? kCustomPreset : kMailPresets[_preset];

  /// Match the provider preset to the e-mail domain so servers and address can't mismatch.
  void _autoPreset() {
    final String addr = _address.text.trim();
    final int at = addr.lastIndexOf('@');
    if (at < 0 || at == addr.length - 1) return;
    final String domain = addr.substring(at + 1).toLowerCase();
    if (_isCustom) return; // don't override 自定义
    for (int i = 0; i < kCustomPresetIndex; i++) {
      if (kMailPresets[i].serves(domain) && _preset != i) {
        setState(() => _applyPreset(i));
        return;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _address.addListener(_autoPreset);
    _loadDefault();
  }

  void _loadDefault() {
    final c = widget.controller;
    final account = c.mailConfig ?? c.mailConfigs.firstOrNull;
    if (account == null) {
      _resetForm();
    } else {
      _loadExisting(account);
    }
  }

  void _loadExisting(Map<String, dynamic> cfg) {
    _secret.clear();
    _showSecret = false;
    _advancedOpen = false;
    _result = null;
    // Graph-sending accounts (Outlook) carry no smtp block.
    final Map<String, dynamic> smtp = cfg['smtp'] as Map<String, dynamic>? ?? const <String, dynamic>{'host': '', 'port': 0};
    final Map<String, dynamic> imap = cfg['imap'] as Map<String, dynamic>;
    _address.text = cfg['address'] as String? ?? '';
    _user.text = cfg['username'] as String? ?? '';
    _smtpHost.text = smtp['host'] as String;
    _smtpPort.text = '${smtp['port']}';
    _smtpSecurity = smtp['security'] as String? ?? 'ssl';
    _imapHost.text = imap['host'] as String;
    _imapPort.text = '${imap['port']}';
    _imapSecurity = imap['security'] as String? ?? 'ssl';
    _timeout.text = '${cfg['timeout'] ?? ''}';
    _allowInsecure = cfg['allow_insecure'] == true;
    _preset = presetIndexFor(_imapHost.text, _smtpHost.text);
    if (_preset < 0) {
      _preset = kCustomPresetIndex;
      _advancedOpen = true;
    }
    _oauth = null; // a saved grant must be re-authorized in this session before it can be re-saved
    _selected = mailKey(cfg['address'] as String);
  }

  @override
  void dispose() {
    for (final TextEditingController t in <TextEditingController>[_address, _user, _secret, _smtpHost, _smtpPort, _imapHost, _imapPort, _timeout]) {
      t.dispose();
    }
    super.dispose();
  }

  void _applyPreset(int i) {
    final MailPreset p = kMailPresets[i];
    _preset = i;
    _smtpHost.text = p.smtp?.host ?? '';
    _smtpPort.text = '${p.smtp?.port ?? 0}';
    _smtpSecurity = p.smtp?.security ?? 'ssl';
    _imapHost.text = p.receive.host;
    _imapPort.text = '${p.receive.port}';
    _imapSecurity = 'ssl';
    _oauth = null; // an OAuth grant belongs to the provider it was taken against
    if (_isCustom) _advancedOpen = true; // 自定义 needs the server fields
  }

  void _resetForm() {
    _address.clear();
    _user.clear();
    _secret.clear();
    _oauth = null;
    _result = null;
    _selected = null;
    _timeout.clear();
    _allowInsecure = false;
    _showSecret = false;
    _advancedOpen = false;
    _applyPreset(0);
  }

  Map<String, Object?> _config() {
    final String address = _address.text.trim();
    return _presetDef.toConfig(
      address: address,
      username: _isCustom && _user.text.trim().isNotEmpty ? _user.text.trim() : address,
      incoming: {'host': _imapHost.text.trim(), 'port': int.tryParse(_imapPort.text) ?? 0, 'security': _imapSecurity},
      outgoing: {'host': _smtpHost.text.trim(), 'port': int.tryParse(_smtpPort.text) ?? 0, 'security': _smtpSecurity},
      timeout: int.tryParse(_timeout.text.trim()),
      allowInsecure: _allowInsecure,
    );
  }

  String? _validate() {
    if (!_address.text.contains('@')) return S.errEmailRequired;
    if (_presetDef.needsPasswordField && _secret.text.isEmpty) return S.errSecretRequired;
    if (_oauth != null && _oauth!.email.isNotEmpty && mailKey(_oauth!.email) != mailKey(_address.text)) {
      return S.errAddressMismatch(_oauth!.email);
    }
    if (!_presetDef.needsPasswordField && _oauth == null && widget.controller.savedMailAccount(_address.text)?['oauthProvider'] != _presetDef.oauthProvider) {
      return S.errAuthorizeFirst;
    }
    if ((_presetDef.showsSmtpServer && _smtpHost.text.trim().isEmpty) || _imapHost.text.trim().isEmpty) return S.errServersRequired;
    return null;
  }

  void _show(String text, bool ok) => setState(() {
        _result = text;
        _resultOk = ok;
      });

  Future<bool> _test() async {
    final String? invalid = _validate();
    if (invalid != null) {
      _show(invalid, false);
      return false;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    String describe(String side, Map<String, dynamic> r) {
      if (r['via'] == 'graph') return S.graphSendGranted; // a grant check, not a delivery: nothing is sent here
      if (r['via'] == 'imap-append') return S.imapAppendReady;
      if (r['ok'] == true) return S.sideOk(side);
      final Map<String, dynamic> e = r['error'] as Map<String, dynamic>;
      final String reason = switch (e['code']) {
        'AUTH_FAILED' => S.errAuthFailed,
        'TLS_FAILED' => S.errTlsFailed,
        'QUOTA' => S.errQuota,
        'REJECTED' => S.errRejected,
        'TOO_LARGE' => S.errTooLarge,
        'TEMPORARY' => S.errTemporary,
        'BAD_CONFIG' => S.errBadConfig,
        'UNSUPPORTED' => S.errUnsupported,
        _ => '${e['code']}: ${e['message']}',
      };
      return S.sideFailed(side, reason);
    }

    // OAuth2 presets need an access token: fresh from the just-finished authorization, or refreshed
    // from the stored grant when re-testing a saved account.
    String secret = _secret.text;
    try {
      if (!_presetDef.needsPasswordField) secret = _oauth?.accessToken ?? await widget.controller.mailAccessToken(_address.text);
      final Map<String, dynamic> r = await AppController.testMailAccount(_config(), secret);
      final Map<String, dynamic> send = r['send'] as Map<String, dynamic>, imap = r['receive'] as Map<String, dynamic>;
      final bool ok = send['ok'] == true && imap['ok'] == true;
      if (!mounted) return ok;
      _show('${describe(S.smtpSide, send)}\n${describe(S.imapSide, imap)}', ok);
      return ok;
    } on Object catch (e) {
      if (mounted) _show('$e', false);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _authorize() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final OAuthResult? t = await authorizeMailAccount(context, _presetDef.oauthProvider!,
          caBundle: AppController.caBundlePath, loginHint: _address.text.trim());
      if (!mounted) return;
      if (t == null) return; // user closed the window — stay quiet
      setState(() {
        _oauth = t;
        if (_address.text.trim().isEmpty) _address.text = t.email;
      });
      if (t.email.isNotEmpty && _address.text.trim() != t.email) {
        _show(S.errAddressMismatch(t.email), false);
      }
    } on OAuthException catch (e) {
      if (mounted) {
        _show(switch (e.code) {
          'state_mismatch' => S.errOAuthState,
          'no_refresh_token' => S.errOAuthNoRefresh,
          _ => S.errOAuthDenied,
        }, false);
      }
    } on Object catch (e) {
      if (mounted) _show('$e', false);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!_presetDef.needsPasswordField && _oauth == null) {
      _show(S.errAuthorizeFirst, false);
      return;
    }
    if (!await _test() || !mounted) return;
    final active = widget.controller.mailConfig?['address'] as String?;
    if (active != null && mailKey(active) != mailKey(_address.text)) {
      final change = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        content: Text(S.switchSyncMailbox(_address.text.trim())),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: Text(S.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(S.save))],
      ));
      if (change != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      if (!_presetDef.needsPasswordField) {
        await widget.controller.saveOAuthMailAccount(_config(), _oauth!);
      } else {
        await widget.controller.saveMailAccount(_config(), _secret.text);
      }
      if (mounted) setState(_loadDefault);
    } on Object catch (e) {
      final String? license = e is OceanCoreException ? S.licenseError(e.code) : null;
      if (mounted) _show(license ?? '$e', false);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(String address) async {
    // Removing the active account abandons the whole workspace — every local note is encrypted for
    // the account's device mesh — so the destructive scope must be explicit. Removing a stored
    // non-active account only drops its credentials.
    final bool isActive = widget.controller.mailConfig != null &&
        mailKey(widget.controller.mailConfig!['address'] as String) == mailKey(address);
    if (isActive) {
      final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: Text(S.removeAccountTitle),
          content: Text(S.removeAccountBody),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(S.cancel)),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: context.od.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(S.removeAccountConfirm),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await widget.controller.removeMailAccount(address);
    if (mounted) setState(isActive ? _resetForm : _loadDefault);
  }

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    Widget field(TextEditingController c, String label, {bool obscure = false, String? hint, TextInputType? type, Widget? suffix}) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            controller: c,
            obscureText: obscure,
            keyboardType: type,
            autocorrect: false,
            decoration: InputDecoration(labelText: label, hintText: hint, isDense: true, border: const OutlineInputBorder(), suffixIcon: suffix),
          ),
        );
    Widget security(String value, ValueChanged<String> onChanged) => DropdownButton<String>(
          value: value,
          underline: const SizedBox.shrink(),
          items: <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(value: 'ssl', child: Text('SSL/TLS')),
            const DropdownMenuItem<String>(value: 'starttls', child: Text('STARTTLS')),
            DropdownMenuItem<String>(value: 'plain', child: Text(S.plainTransport)),
          ],
          onChanged: (String? v) => setState(() => onChanged(v ?? 'ssl')),
        );
    // Narrow screens stack the host over a port+security row instead of cramming three controls into one line.
    final bool mobile = Platform.isAndroid || Platform.isIOS;
    Widget server(String title, TextEditingController host, TextEditingController port, String sec, ValueChanged<String> onSec) {
      final Widget portSec = Row(children: <Widget>[
        SizedBox(width: 110, child: field(port, S.port, type: TextInputType.number)),
        const SizedBox(width: 8),
        Padding(padding: const EdgeInsets.only(top: 4), child: security(sec, onSec)),
      ]);
      if (mobile) {
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[field(host, S.serverField(title)), portSec]);
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(flex: 3, child: field(host, S.serverField(title))),
          const SizedBox(width: 8),
          SizedBox(width: 80, child: field(port, S.port, type: TextInputType.number)),
          const SizedBox(width: 8),
          Padding(padding: const EdgeInsets.only(top: 4), child: security(sec, onSec)),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(S.mailConfig), centerTitle: false, titleSpacing: 0, backgroundColor: od.bgCanvas),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (BuildContext context, Widget? _) {
          final accounts = widget.controller.mailConfigs;
          return AbsorbPointer(absorbing: _busy, child: ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              // ---- 已添加的账号 ----
              _Section(S.existingAccounts),
              if (accounts.isEmpty)
                _Card(
                  child: Text(S.noAccounts, style: TextStyle(fontSize: 13, color: od.textTertiary)),
                ),
              for (final account in accounts)
                _AccountCard(
                  selected: _selected == mailKey(account['address'] as String),
                  onTap: () { if (!_busy) setState(() => _loadExisting(account)); },
                  child: Row(children: <Widget>[
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                        Text('${account['address']}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        Text('${((account['smtp'] ?? account['imap']) as Map<String, dynamic>)['host']}', style: TextStyle(fontSize: 12, color: od.textTertiary)),
                      ]),
                    ),
                    IconButton(
                      tooltip: S.removeAccount,
                      onPressed: _busy ? null : () => _remove(account['address'] as String),
                      icon: Icon(Icons.delete_outline, size: 18, color: od.danger),
                    ),
                  ]),
                ),
              const SizedBox(height: 12),
              // ---- 添加/编辑表单 ----
              _Section(_editing ? S.editAccount : S.addAccount),
              _Card(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                  Text(S.mailExplanation,
                      style: TextStyle(fontSize: 12, color: od.textSecondary)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 6, runSpacing: 6, children: <Widget>[
                    for (int i = 0; i < kMailPresets.length; i++)
                      ChoiceChip(label: Text(S.mailPresets[i].$1), selected: _preset == i, onSelected: (_) => setState(() => _applyPreset(i))),
                  ]),
                  const SizedBox(height: 6),
                  if (_preset < kMailPresets.length)
                    Text(S.mailPresets[_preset].$2, style: TextStyle(fontSize: 12, color: od.textTertiary)),
                  const SizedBox(height: 12),
                  field(_address, S.emailAddress, hint: 'me@example.com', type: TextInputType.emailAddress),
                  if (!_presetDef.needsPasswordField)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _authorize,
                          icon: const Icon(Icons.open_in_new, size: 16),
                          label: Text(_busy ? S.authorizing : S.authorizeAccount),
                        ),
                        if (_oauth != null) ...<Widget>[
                          const SizedBox(width: 10),
                          Flexible(child: Text(S.connectedAs(_oauth!.email), style: TextStyle(fontSize: 12, color: od.accent))),
                        ],
                      ]),
                    )
                  else
                    field(
                      _secret,
                      S.passwordLabel,
                      obscure: !_showSecret,
                      hint: _editing ? S.reenterToSave : null,
                      suffix: IconButton(
                        tooltip: _showSecret ? S.hidePassword : S.showPassword,
                        icon: Icon(_showSecret ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                        onPressed: () => setState(() => _showSecret = !_showSecret),
                      ),
                    ),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => setState(() => _advancedOpen = !_advancedOpen),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(children: <Widget>[
                        Icon(_advancedOpen ? Icons.expand_less : Icons.expand_more, size: 18, color: od.textTertiary),
                        const SizedBox(width: 4),
                        Text(S.advancedSettings, style: TextStyle(fontSize: 13, color: od.textSecondary, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                  if (_advancedOpen) ...<Widget>[
                    // Only a custom account can have a login name different from the address.
                    if (_isCustom) field(_user, S.loginUser),
                    if (_presetDef.showsSmtpServer) server('SMTP', _smtpHost, _smtpPort, _smtpSecurity, (String v) => _smtpSecurity = v),
                    server('IMAP', _imapHost, _imapPort, _imapSecurity, (String v) => _imapSecurity = v),
                    Row(children: <Widget>[
                      SizedBox(width: 120, child: field(_timeout, S.timeoutSeconds, hint: '60', type: TextInputType.number)),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => setState(() => _allowInsecure = !_allowInsecure),
                          child: Row(children: <Widget>[
                            Checkbox(
                              value: _allowInsecure,
                              onChanged: (bool? v) => setState(() => _allowInsecure = v ?? false),
                              visualDensity: VisualDensity.compact,
                            ),
                            Flexible(
                              child: Text(S.allowInsecure, style: TextStyle(fontSize: 12, color: od.textSecondary)),
                            ),
                          ]),
                        ),
                      ),
                    ]),
                  ],
                  if (_result != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(_result!, key: const ValueKey('mail-test-result'), style: TextStyle(fontSize: 12, color: _resultOk ? od.accent : od.danger)),
                    ),
                  Row(children: <Widget>[
                    if (_editing)
                      TextButton(onPressed: _busy ? null : () => setState(_resetForm), child: Text(S.newAccount)),
                    const Spacer(),
                    FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? S.connecting : S.save)),
                  ]),
                ]),
              ),
            ],
          ));
        },
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.od.textSecondary)),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.od.bgElevated, borderRadius: BorderRadius.circular(14), border: Border.all(color: context.od.borderSubtle)),
        child: child,
      );
}

/// Selectable account card: tapping echoes the account into the form below.
class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.child, required this.selected, required this.onTap});
  final Widget child;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return Material(
      color: selected ? od.bgActive : od.bgElevated,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected ? od.accent : od.borderSubtle, width: selected ? 1.5 : 1),
          ),
          child: child,
        ),
      ),
    );
  }
}
