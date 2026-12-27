import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import '../l10n.dart';
import '../theme.dart';

class DevicesPage extends StatelessWidget {
  const DevicesPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        final AppController c = controller;
        final Map<String, dynamic> s = c.status;
        return Scaffold(
          appBar: AppBar(title: Text(S.devices), centerTitle: false, titleSpacing: 0, backgroundColor: od.bgCanvas),
          body: ListView(padding: const EdgeInsets.all(16), children: <Widget>[
            _Card(title: S.thisDevice, children: <Widget>[
              _KeyValue(S.name, '${s['device_name']}'),
              _KeyValue(S.serialNoLabel, '${s['serial_no']}', copy: true),
              _KeyValue(S.certFp, '${s['cert_fp']}', copy: true),
              if (s['pairing_fp'] case final String fp) _KeyValue(S.pairingFp, fp, copy: true),
            ]),
            _Card(title: S.sync, children: <Widget>[
              _KeyValue(S.outboxUnsent, '${s['outbox_unsent']}'),
              _KeyValue(S.outboxAccepted, '${s['outbox_accepted']} / ${s['outbox_verified']}'),
              if (syncProblem(s) != null) _KeyValue(S.problem, syncProblem(s)!.short),
              _KeyValue(S.pendingMessages, '${s['pending_messages']}'),
              _KeyValue(S.corruptMessages, '${s['corrupt_messages']}'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: <Widget>[
                FilledButton.icon(onPressed: c.syncing ? null : c.syncNow, icon: const Icon(Icons.sync, size: 16), label: Text(S.syncNow)),
                if (syncProblem(s)?.retry == true)
                  OutlinedButton.icon(onPressed: c.syncing ? null : c.retrySendNow, icon: const Icon(Icons.replay, size: 16), label: Text(S.retrySend)),
                OutlinedButton.icon(onPressed: c.requestHistory, icon: const Icon(Icons.key, size: 16), label: Text(S.requestHistory)),
              ]),
            ]),
            _Card(title: S.devices, children: <Widget>[
              for (final Map<String, dynamic> d in c.devices) _DeviceTile(device: d, controller: c),
            ]),
          ]),
        );
      },
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, required this.controller});
  final Map<String, dynamic> device;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final String trust = device['trust'] as String;
    final bool self = device['is_self'] == true;
    final String id = (device['pairing_id'] ?? device['serial_no']) as String;
    final Color color = switch (trust) { 'trusted' => od.accent, 'pending' || 'awaiting_identity' => Colors.orange, _ => od.danger };
    final String label = switch (trust) { 'trusted' => S.trustTrusted, 'pending' => S.trustPending, 'awaiting_identity' => S.awaitingIdentity, _ => S.trustRevoked };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Row(children: <Widget>[
          Expanded(child: Text('${device['device_name'] ?? S.nearbyPeer}${self ? S.thisMachine : ''}', style: const TextStyle(fontWeight: FontWeight.w600))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Text(label, style: TextStyle(fontSize: 12, color: color)),
          ),
        ]),
        const SizedBox(height: 2),
        if (device['serial_no'] case final String serial)
          SelectableText(serial, style: TextStyle(fontSize: 11, color: od.textTertiary, fontFamilyFallback: kMonoFallback)),
        if (device['pairing_fp'] case final String fp) _KeyValue(S.pairingFp, fp, copy: true),
        if (!self)
          Wrap(spacing: 8, children: <Widget>[
            if (trust == 'pending') TextButton(onPressed: () => controller.approveDevice(id), child: Text(S.approveAfterCheck)),
            if (trust != 'revoked') TextButton(onPressed: () => controller.revokeDevice(id), child: Text(S.revoke, style: TextStyle(color: od.danger))),
          ]),
        const Divider(height: 8),
      ]),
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

class _KeyValue extends StatelessWidget {
  const _KeyValue(this.k, this.v, {this.copy = false});
  final String k, v;
  final bool copy;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Text(k, style: TextStyle(fontSize: 12, color: od.textTertiary)),
        Row(children: <Widget>[
          Expanded(child: SelectableText(v, style: const TextStyle(fontSize: 13))),
          if (copy) IconButton(tooltip: S.copy, iconSize: 16, icon: const Icon(Icons.copy), onPressed: () => Clipboard.setData(ClipboardData(text: v))),
        ]),
      ]),
    );
  }
}
