/// Mail profiles describe three independent capabilities. Only the custom profile
/// allows a login name different from the address; labels and hints live in S.mailPresets.
library;

typedef EndpointConfig = Map<String, Object?>;

sealed class ReceiveKind {
  const ReceiveKind(this.host, this.port);
  final String host;
  final int port;
  EndpointConfig config(EndpointConfig endpoint);
}

class ImapReceive extends ReceiveKind {
  const ImapReceive(super.host, [super.port = 993, this.folder]);
  // Sync mailbox: protocol mail lives here instead of the user's INBOX. Created on save.
  final String? folder;
  @override
  EndpointConfig config(EndpointConfig endpoint) => {
    'receive': 'imap',
    'imap': endpoint,
    if (folder != null) 'folder': folder,
  };
}

sealed class SendKind {
  const SendKind();
  EndpointConfig config(EndpointConfig endpoint);
}

class SmtpSend extends SendKind {
  const SmtpSend(this.host, [this.port = 465, this.security = 'ssl']);
  final String host;
  final int port;
  final String security;
  @override
  EndpointConfig config(EndpointConfig endpoint) => {'smtp': endpoint};
}

class GraphSend extends SendKind {
  const GraphSend();
  @override
  EndpointConfig config(EndpointConfig endpoint) => {'send': 'graph'};
}

// IMAP APPEND stores protocol mail directly into the sync folder — nothing is sent through
// the provider's mail transport, so delivery cannot be delayed or screened.
class ImapAppendSend extends SendKind {
  const ImapAppendSend();
  @override
  EndpointConfig config(EndpointConfig endpoint) => {'send': 'imap-append'};
}

enum PasswordKind { password, authCode, appPassword }

sealed class AuthKind {
  const AuthKind();
  String? get provider => null;
  EndpointConfig get config => const {};
}

class PasswordAuth extends AuthKind {
  const PasswordAuth(this.kind);
  final PasswordKind kind;
}

class OAuth2Auth extends AuthKind {
  const OAuth2Auth(this.provider);
  @override
  final String provider;
  @override
  EndpointConfig get config => {'auth': 'xoauth2', 'oauthProvider': provider};
}

class MailPreset {
  const MailPreset(
    this.receive,
    this.send,
    this.auth, {
    this.domains = const [],
  });
  final ReceiveKind receive;
  final SendKind send;
  final AuthKind auth;
  final List<String> domains;

  SmtpSend? get smtp => switch (send) {
    final SmtpSend s => s,
    GraphSend() => null,
    ImapAppendSend() => null,
  };
  bool get showsSmtpServer => smtp != null;
  bool get needsPasswordField => auth is PasswordAuth;
  String? get oauthProvider => auth.provider;
  bool serves(String domain) => domains.isNotEmpty
      ? domains.contains(domain)
      : (smtp?.host.endsWith(domain) ?? false);

  EndpointConfig toConfig({
    required String address,
    required String username,
    required EndpointConfig incoming,
    required EndpointConfig outgoing,
    int? timeout,
    bool allowInsecure = false,
  }) => {
    'address': address,
    'username': username,
    ...receive.config(incoming),
    ...send.config(outgoing),
    ...auth.config,
    'timeout': ?timeout,
    if (allowInsecure) 'allow_insecure': true,
  };
}

/// Order matches the localized label and hint pairs.
const List<MailPreset> kMailPresets = [
  MailPreset(
    ImapReceive('imap.qq.com', 993, 'TideNode'),
    ImapAppendSend(),
    PasswordAuth(PasswordKind.authCode),
    domains: ['qq.com', 'foxmail.com'],
  ),
  MailPreset(
    ImapReceive('imap.163.com', 993, 'TideNode'),
    ImapAppendSend(),
    PasswordAuth(PasswordKind.authCode),
    domains: ['163.com'],
  ),
  MailPreset(
    ImapReceive('imap.126.com', 993, 'TideNode'),
    ImapAppendSend(),
    PasswordAuth(PasswordKind.authCode),
    domains: ['126.com'],
  ),
  MailPreset(
    ImapReceive('imap.sina.com', 993, 'TideNode'),
    ImapAppendSend(),
    PasswordAuth(PasswordKind.authCode),
    domains: ['sina.com', 'sina.cn'],
  ),
  MailPreset(
    ImapReceive('imap.gmail.com', 993, 'TideNode'),
    ImapAppendSend(),
    OAuth2Auth('gmail'),
    domains: ['gmail.com', 'googlemail.com'],
  ),
  MailPreset(
    ImapReceive('outlook.office365.com', 993, 'TideNode'),
    ImapAppendSend(),
    OAuth2Auth('microsoft'),
    domains: ['outlook.com', 'hotmail.com', 'live.com'],
  ),
];

/// Shape used for stored accounts whose servers match no preset — not offered as a
/// choice in the UI, but needed to rebuild and edit such (legacy custom) accounts.
const MailPreset kCustomPreset = MailPreset(
  ImapReceive(''),
  SmtpSend(''),
  PasswordAuth(PasswordKind.password),
);

/// Sentinel preset index meaning "no listed preset" (one past the list).
int get kCustomPresetIndex => kMailPresets.length;

/// Preset index matching stored server fields; -1 means unknown.
int presetIndexFor(String imapHost, String smtpHost) =>
    kMailPresets.indexWhere((p) => p.receive.host == imapHost && (p.smtp == null || p.smtp!.host == smtpHost));

/// Rebuilds a stored account config through its matching preset, so re-saving picks up
/// preset changes (new send mode, sync folder). Unknown server combos keep their servers.
EndpointConfig presetConfigFor(Map<String, dynamic> stored) {
  final imap = stored['imap'] as Map<String, dynamic>? ?? const {};
  final smtp = stored['smtp'] as Map<String, dynamic>?;
  final int i = presetIndexFor(imap['host'] as String? ?? '', smtp?['host'] as String? ?? '');
  return (i >= 0 ? kMailPresets[i] : kCustomPreset).toConfig(
    address: stored['address'] as String? ?? '',
    username: stored['username'] as String? ?? '',
    incoming: {'host': imap['host'], 'port': imap['port'], 'security': imap['security']},
    outgoing: {'host': smtp?['host'] ?? '', 'port': smtp?['port'] ?? 0, 'security': smtp?['security'] ?? 'ssl'},
    timeout: (stored['timeout'] as num?)?.toInt(),
    allowInsecure: stored['allow_insecure'] == true,
  );
}
