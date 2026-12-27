import 'dart:convert';

/// Address is the account key, not the provider, login name or selected card.
String mailKey(String address) => address.trim().toLowerCase();

class MailAccounts {
  MailAccounts(this.store);
  final Map<String, dynamic> store;

  Map<String, dynamic> get _rows =>
      (store['mailAccounts'] ??= <String, dynamic>{}) as Map<String, dynamic>;
  String? get active => store['activeMailAccount'] as String?;
  Iterable<Map<String, dynamic>> get configs =>
      _rows.values.map((row) => row['config'] as Map<String, dynamic>);
  String? secret(String key) => _rows[key]?['secret'] as String?;

  /// Last minted access token {"token","until"} (unix seconds); OAuth providers expire them,
  /// so callers re-check `until` and refresh once stale.
  Map<String, dynamic>? access(String key) => _rows[key]?['access'] as Map<String, dynamic>?;

  void saveAccess(String key, String token, int until) {
    final row = _rows[key];
    if (row != null) row['access'] = {'token': token, 'until': until};
  }

  void migrate() {
    final old = store['mailConfig'] as String?;
    final secret = store['mailSecret'] as String?;
    if (old == null || secret == null) return;
    put(jsonDecode(old) as Map<String, dynamic>, secret);
    store.remove('mailConfig');
    store.remove('mailSecret');
  }

  void put(Map<String, dynamic> config, String secret) {
    final key = mailKey(config['address'] as String);
    _rows[key] = {'config': config, 'secret': secret};
    store['activeMailAccount'] = key;
  }

  void rotate(String key, String old, String replacement) {
    if (secret(key) == old) _rows[key]['secret'] = replacement;
  }

  void remove(String key) {
    _rows.remove(key);
    if (key == active) store.remove('activeMailAccount');
  }
}
