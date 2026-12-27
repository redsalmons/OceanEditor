import 'dart:io' show IOException, Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:oceandiary_core/oceandiary_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../controller.dart';
import '../iap.dart' as iap;
import '../l10n.dart';
import '../license_server.dart';
import '../theme.dart';

/// Pro upgrade page: license-code redemption, and binding further sync mailboxes through the license server.
class UpgradePage extends StatefulWidget {
  const UpgradePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<UpgradePage> createState() => _UpgradePageState();
}

class _UpgradePageState extends State<UpgradePage> {
  final TextEditingController _code = TextEditingController();
  final TextEditingController _mailbox = TextEditingController();
  String? _error;
  bool _busy = false;
  ProductDetails? _offer;
  bool _offerChecked = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      iap.loadProOffer().then((ProductDetails? o) {
        if (mounted) {
          setState(() {
            _offer = o;
            _offerChecked = true;
          });
        }
      }).catchError((_) {
        if (mounted) setState(() => _offerChecked = true);
      });
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _mailbox.dispose();
    super.dispose();
  }

  /// Runs [action] with the busy flag set and turns license errors into localized text.
  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on OceanCoreException catch (e) {
      _error = S.licenseError(e.code) ?? '${e.code}: ${e.message}';
    } on LicenseServerException catch (e) {
      _error = S.licenseError(e.code) ?? '$e';
    } on iap.IAPException catch (e) {
      _error = switch (e.code) {
        'IAP_UNAVAILABLE' => S.iapUnavailable,
        'IAP_PENDING' => S.iapPending,
        _ => e.message,
      };
    } on IOException catch (e) {
      _error = S.licenseServerFailed('$e');
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Desktop checkout runs in the browser: the license server redirects to Creem.
  Future<void> _openBrowser(String path) async {
    final Uri url = Uri.parse('$kLicenseServer$path');
    if (!await launchUrl(url, mode: LaunchMode.externalApplication) && mounted) {
      setState(() => _error = S.licenseServerFailed('$url'));
    }
  }

  /// Lets a buyer who paid but lost the claim page get back to it and paste the
  /// checkout id manually (the page falls back to a manual order field).
  Future<void> _buy() => _openBrowser('/buy');
  Future<void> _claim() => _openBrowser('/v1/orders/claim?platform=creem');

  /// Asks which sync mailbox the license will be bound to (permanent, like the web claim page).
  Future<String?> _askBindEmail() async {
    final TextEditingController field = TextEditingController();
    final String? email = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(S.buyBindEmailTitle),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          TextField(
            controller: field,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(hintText: S.addMailboxHint, isDense: true, border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Text(S.licenseBindNote, style: TextStyle(fontSize: 12, color: context.od.textTertiary, height: 1.5)),
        ]),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(S.cancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(field.text.trim()), child: Text(S.ok)),
        ],
      ),
    );
    field.dispose();
    return (email == null || email.isEmpty) ? null : email;
  }

  /// Store purchase (or restore) → server verification → redeem the returned activation code.
  Future<void> _buyInStore(Future<PurchaseDetails?> Function() purchase) async {
    await _run(() async {
      final String? email = await _askBindEmail();
      if (email == null || !mounted) return;
      final PurchaseDetails? details = await purchase();
      if (details == null || !mounted) return; // user cancelled in the store sheet
      final String code = await redeemPurchase(
        platform: iap.storePlatform,
        orderId: details.verificationData.serverVerificationData,
        email: email,
      );
      await widget.controller.redeemLicense(code);
      await iap.finishPurchase(details); // acknowledge only after the license is active
    });
  }

  Future<void> _buyIap() {
    final ProductDetails? offer = _offer;
    if (offer == null) {
      return _run(() => throw const iap.IAPException('IAP_UNAVAILABLE', 'pro product unavailable'));
    }
    return _buyInStore(() => iap.buyPro(offer));
  }

  Future<void> _restoreIap() => _buyInStore(iap.restorePro);

  Future<void> _redeem() async {
    final String code = _code.text.trim();
    if (code.isEmpty || _busy) return;
    await _run(() => widget.controller.redeemLicense(code));
  }

  Future<void> _addMailbox() async {
    final String email = _mailbox.text.trim();
    if (email.isEmpty || _busy) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(S.addMailboxTitle),
        content: Text('${S.addMailboxConfirm(email)}\n\n${S.licenseBindNote}'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(S.cancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(S.ok)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await widget.controller.addLicenseMailbox(email);
      _mailbox.clear();
    });
  }

  List<Widget> _form(TextEditingController field, String hint, IconData icon, String label, VoidCallback submit) {
    final OdTokens od = context.od;
    return <Widget>[
      TextField(
        controller: field,
        autocorrect: false,
        decoration: InputDecoration(hintText: hint, isDense: true, border: const OutlineInputBorder()),
        onSubmitted: (_) => submit(),
      ),
      const SizedBox(height: 8),
      Text(S.licenseBindNote, style: TextStyle(fontSize: 12, color: od.textTertiary, height: 1.5)),
      const SizedBox(height: 10),
      Row(children: <Widget>[
        FilledButton.icon(onPressed: _busy ? null : submit, icon: Icon(icon, size: 16), label: Text(label)),
        const SizedBox(width: 10),
        if (_error != null) Expanded(child: Text(_error!, style: TextStyle(fontSize: 12, color: od.danger))),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final AppController c = widget.controller;
        return Scaffold(
          appBar: AppBar(title: Text(S.upgradeTitle), centerTitle: false, titleSpacing: 0, backgroundColor: od.bgCanvas),
          body: ListView(padding: const EdgeInsets.all(16), children: <Widget>[
            _Card(title: S.upgradeTitle, children: <Widget>[
              Text(S.upgradeBlurb, style: TextStyle(fontSize: 13, color: od.textSecondary, height: 1.5)),
            ]),
            if (c.pro) ...<Widget>[
              _Card(title: S.licensedTitle, children: <Widget>[
                for (final String e in (c.license['emails'] as List<dynamic>? ?? const <dynamic>[]).cast<String>())
                  Text(e, style: TextStyle(fontSize: 13, color: od.textSecondary)),
                const SizedBox(height: 10),
                TextFormField(
                  key: ValueKey<String>(c.license['code'] as String? ?? ''),
                  initialValue: c.license['code'] as String? ?? '',
                  readOnly: true,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace', fontFamilyFallback: kMonoFallback),
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: S.copy,
                      iconSize: 16,
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: c.license['code'] as String? ?? ''));
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(S.copied)));
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(S.licenseCodeShare, style: TextStyle(fontSize: 12, color: od.textTertiary)),
              ]),
              _Card(title: S.addMailboxTitle, children: _form(_mailbox, S.addMailboxHint, Icons.add, S.add, _addMailbox)),
            ] else ...<Widget>[
              if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)
                _Card(title: S.buyPro, children: <Widget>[
                  Text(S.buyProStoreHint, style: TextStyle(fontSize: 13, color: od.textSecondary, height: 1.5)),
                  const SizedBox(height: 10),
                  Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: <Widget>[
                    FilledButton.icon(
                      onPressed: _busy || !_offerChecked || _offer == null ? null : _buyIap,
                      icon: const Icon(Icons.shopping_cart_outlined, size: 16),
                      label: Text(_offer == null ? S.buyPro : '${S.buyPro} · ${_offer!.price}'),
                    ),
                    TextButton(onPressed: _busy ? null : _restoreIap, child: Text(S.restorePurchase)),
                  ]),
                  if (_offerChecked && _offer == null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(S.iapUnavailable, style: TextStyle(fontSize: 12, color: od.danger)),
                    ),
                ])
              else
                _Card(title: S.buyPro, children: <Widget>[
                  Text(S.buyProHint, style: TextStyle(fontSize: 13, color: od.textSecondary, height: 1.5)),
                  const SizedBox(height: 10),
                  Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: <Widget>[
                    FilledButton.icon(onPressed: _busy ? null : _buy,
                        icon: const Icon(Icons.shopping_cart_outlined, size: 16), label: Text(S.buyPro)),
                    TextButton(onPressed: _busy ? null : _claim, child: Text(S.paidGetCode)),
                  ]),
                ]),
              _Card(title: S.redeemCode, children: _form(_code, S.licenseCodeHint, Icons.key, S.redeem, _redeem)),
            ],
          ]),
        );
      },
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.od.bgElevated, borderRadius: BorderRadius.circular(14), border: Border.all(color: context.od.borderSubtle)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          ...children,
        ]),
      );
}
