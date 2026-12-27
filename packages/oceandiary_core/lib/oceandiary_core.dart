/// Dart bindings for the OceanDiary C++ core (see src/ocean_core.h).
///
/// Every native call returns a JSON document `{"ok": ...}` or `{"error": {"code", "message"}}`; errors are surfaced
/// as [OceanCoreException]. Calls are synchronous: run long operations (sync) off the UI isolate by passing
/// [OceanCore.address] to a worker isolate and re-attaching with [OceanCore.attach].
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

const String _libName = 'oceandiary_core';

final DynamicLibrary _dylib = () {
  if (Platform.isMacOS || Platform.isIOS) {
    return DynamicLibrary.open('$_libName.framework/$_libName');
  }
  if (Platform.isAndroid || Platform.isLinux) {
    return DynamicLibrary.open('lib$_libName.so');
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('$_libName.dll');
  }
  throw UnsupportedError('Unknown platform: ${Platform.operatingSystem}');
}();

typedef _Str0C = Pointer<Utf8> Function();
typedef _Str1C = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _Str2C = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _OpenC = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseD = void Function(Pointer<Void>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _Core1C = Pointer<Utf8> Function(Pointer<Void>);
typedef _Core2C = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _Core3C = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);

final _free = _dylib.lookupFunction<_FreeC, _FreeD>('od_free');
final _version = _dylib.lookupFunction<_Str0C, _Str0C>('od_version');
final _identityGenerate = _dylib.lookupFunction<_Str2C, _Str2C>('od_identity_generate');
final _open = _dylib.lookupFunction<_OpenC, _OpenC>('od_open');
final _close = _dylib.lookupFunction<_CloseC, _CloseD>('od_close');
final _mailTest = _dylib.lookupFunction<_Str2C, _Str2C>('od_mail_test');
final _oauthConfig = _dylib.lookupFunction<_Str1C, _Str1C>('od_oauth_config');
final _oauthPkce = _dylib.lookupFunction<_Str0C, _Str0C>('od_oauth_pkce');
final _oauthExchange = _dylib.lookupFunction<_Str1C, _Str1C>('od_oauth_exchange');
final _oauthRefresh = _dylib.lookupFunction<_Str1C, _Str1C>('od_oauth_refresh');

class OceanCoreException implements Exception {
  OceanCoreException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'OceanCoreException($code): $message';
}

class OceanIdentity {
  OceanIdentity({required this.secretBlob, required this.serialNo, required this.certFp});

  /// Private keys and local data key (base64). Store it in the platform secure store, never on disk or in logs.
  final String secretBlob;

  /// Device ID: fingerprint of the device identity CA certificate.
  final String serialNo;
  final String certFp;
}

dynamic _unwrap(Pointer<Utf8> raw) {
  final String text = raw.toDartString();
  _free(raw);
  final Map<String, dynamic> doc = jsonDecode(text) as Map<String, dynamic>;
  if (doc.containsKey('error')) {
    final Map<String, dynamic> e = doc['error'] as Map<String, dynamic>;
    throw OceanCoreException(e['code'] as String, e['message'] as String);
  }
  return doc['ok'];
}

T _withStrings<T>(List<String?> values, T Function(List<Pointer<Utf8>>) body) {
  final List<Pointer<Utf8>> ptrs = <Pointer<Utf8>>[
    for (final String? v in values) v == null ? nullptr : v.toNativeUtf8(),
  ];
  try {
    return body(ptrs);
  } finally {
    for (final Pointer<Utf8> p in ptrs) {
      if (p != nullptr) malloc.free(p);
    }
  }
}

class OceanCore {
  OceanCore._(this._handle);

  final Pointer<Void> _handle;

  /// Native handle address, for re-attaching from another isolate.
  int get address => _handle.address;

  static OceanCore attach(int address) => OceanCore._(Pointer<Void>.fromAddress(address));

  static String version() {
    final Pointer<Utf8> p = _version();
    final String v = p.toDartString();
    _free(p);
    return v;
  }

  static OceanIdentity generateIdentity({required String accountId, required String deviceName}) {
    final Map<String, dynamic> m = _withStrings<dynamic>(
      <String?>[accountId, deviceName],
      (List<Pointer<Utf8>> a) => _unwrap(_identityGenerate(a[0], a[1])),
    ) as Map<String, dynamic>;
    return OceanIdentity(
      secretBlob: m['secret_blob'] as String,
      serialNo: m['serial_no'] as String,
      certFp: m['cert_fp'] as String,
    );
  }

  /// Logs in to SMTP and IMAP without sending anything. Blocking: call off the UI isolate.
  /// Returns `{"send": {"ok": true, "via": "smtp"|"graph"} | {"error": {...}}, "receive": {"ok": true, "junk_folder": ...} | {"error": {...}}}`.
  static Map<String, dynamic> testMailAccount(Map<String, Object?> config, String secret) => _withStrings<dynamic>(
        <String?>[jsonEncode(config), secret],
        (List<Pointer<Utf8>> a) => _unwrap(_mailTest(a[0], a[1])),
      ) as Map<String, dynamic>;

  // ---- OAuth2 helpers (provider is "gmail" or "microsoft") ----------------------------------------------------------

  /// Provider constants for building the authorize URL.
  static Map<String, dynamic> oauthConfig(String provider) => _withStrings<dynamic>(
        <String?>[provider],
        (List<Pointer<Utf8>> a) => _unwrap(_oauthConfig(a[0])),
      ) as Map<String, dynamic>;

  /// PKCE pair {"verifier","challenge"}.
  static Map<String, dynamic> oauthPkce() {
    final Pointer<Utf8> p = _oauthPkce();
    return _unwrap(p) as Map<String, dynamic>;
  }

  /// args: {"provider","code","verifier","caBundle"?} → {"access_token","refresh_token","expires_in","email"}.
  static Map<String, dynamic> oauthExchange(Map<String, Object?> args) => _withStrings<dynamic>(
        <String?>[jsonEncode(args)],
        (List<Pointer<Utf8>> a) => _unwrap(_oauthExchange(a[0])),
      ) as Map<String, dynamic>;

  /// args: {"provider","refresh_token","caBundle"?} → same shape (refresh_token may rotate).
  static Map<String, dynamic> oauthRefresh(Map<String, Object?> args) => _withStrings<dynamic>(
        <String?>[jsonEncode(args)],
        (List<Pointer<Utf8>> a) => _unwrap(_oauthRefresh(a[0])),
      ) as Map<String, dynamic>;

  /// [dbKey] (64 hex chars) turns on SQLCipher whole-database encryption; keep it in the platform secure store.
  /// An existing plaintext database is encrypted in place on the first keyed open.
  static OceanCore open({required String dbPath, required String secretBlob, String? dbKey, Map<String, Object?>? options}) {
    final Map<String, Object?>? opts = dbKey == null ? options : <String, Object?>{...?options, 'db_key': dbKey};
    return _withStrings<OceanCore>(
      <String?>[dbPath, secretBlob, opts == null ? null : jsonEncode(opts)],
      (List<Pointer<Utf8>> a) {
        final Pointer<Pointer<Utf8>> err = calloc<Pointer<Utf8>>();
        try {
          final Pointer<Void> h = _open(a[0], a[1], a[2], err);
          if (h == nullptr) {
            _unwrap(err.value);
            throw StateError('od_open failed without an error document');
          }
          return OceanCore._(h);
        } finally {
          calloc.free(err);
        }
      },
    );
  }

  void close() => _close(_handle);

  late final _Core2D _useMemory = _dylib.lookupFunction<_Core2C, _Core2D>('od_use_memory_transport');
  late final _Core3D _useMail = _dylib.lookupFunction<_Core3C, _Core3D>('od_use_mail_transport');
  late final _Core2D _noteCreate = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_create');
  late final _Core3D _noteUpdate = _dylib.lookupFunction<_Core3C, _Core3D>('od_note_update');
  late final _Core2D _noteDelete = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_delete');
  late final _Core2D _noteRestore = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_restore');
  late final _Core2D _notePurge = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_purge');
  late final _Core2D _noteLinks = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_links');
  late final _Core2D _noteBacklinks = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_backlinks');
  late final _Core2D _noteGet = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_get');
  late final _Core2D _noteList = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_list');
  late final _Core2D _noteVersions = _dylib.lookupFunction<_Core2C, _Core2D>('od_note_versions');
  late final _Core3D _noteResolve = _dylib.lookupFunction<_Core3C, _Core3D>('od_note_resolve');
  late final _Core2D _deviceApprove = _dylib.lookupFunction<_Core2C, _Core2D>('od_device_approve');
  late final _Core2D _deviceRevoke = _dylib.lookupFunction<_Core2C, _Core2D>('od_device_revoke');
  late final _Core2D _licenseApply = _dylib.lookupFunction<_Core2C, _Core2D>('od_license_apply');

  dynamic _call1(String symbol) => _unwrap(_dylib.lookupFunction<_Core1C, _Core1D>(symbol)(_handle));

  dynamic _call2(_Core2D fn, String? a) =>
      _withStrings<dynamic>(<String?>[a], (List<Pointer<Utf8>> p) => _unwrap(fn(_handle, p[0])));

  dynamic _call3(_Core3D fn, String a, String? b) =>
      _withStrings<dynamic>(<String?>[a, b], (List<Pointer<Utf8>> p) => _unwrap(fn(_handle, p[0], p[1])));

  void useMemoryTransport(String mailbox) => _call2(_useMemory, mailbox);

  /// SMTP send + IMAP INBOX read. [secret] stays in native memory only.
  void useMailTransport(Map<String, Object?> config, String secret) => _call3(_useMail, jsonEncode(config), secret);

  /// Detaches the transport so sync reports NO_TRANSPORT.
  void clearTransport() => _call1('od_clear_transport');

  /// Deletes mailbox-scoped sync state (send queue, inbox scan state, in-flight protocol tables).
  /// Identity data — notes, keys, devices, merged revisions — is unaffected. Call when the mail
  /// account is removed.
  void purgeMailState() => _call1('od_purge_mail_state');

  /// Clears send back-off and an auth/TLS pause so the queue is retried on the next sync.
  void retryNow() => _call1('od_retry_now');

  Map<String, dynamic> noteCreate([Map<String, Object?> args = const <String, Object?>{}]) =>
      _call2(_noteCreate, jsonEncode(args)) as Map<String, dynamic>;
  Map<String, dynamic> noteUpdate(String id, Map<String, Object?> patch) =>
      _call3(_noteUpdate, id, jsonEncode(patch)) as Map<String, dynamic>;
  Map<String, dynamic> noteDelete(String id) => _call2(_noteDelete, id) as Map<String, dynamic>;
  Map<String, dynamic> noteRestore(String id) => _call2(_noteRestore, id) as Map<String, dynamic>;
  Map<String, dynamic> notePurge(String id) => _call2(_notePurge, id) as Map<String, dynamic>;
  List<Map<String, dynamic>> noteLinks(String id) => (_call2(_noteLinks, id) as List<dynamic>).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> noteBacklinks(String id) => (_call2(_noteBacklinks, id) as List<dynamic>).cast<Map<String, dynamic>>();
  Map<String, dynamic> noteGraph() => _call1('od_note_graph') as Map<String, dynamic>;
  Map<String, dynamic> noteGet(String id) => _call2(_noteGet, id) as Map<String, dynamic>;
  List<Map<String, dynamic>> noteList([Map<String, Object?> opts = const <String, Object?>{}]) =>
      (_call2(_noteList, jsonEncode(opts)) as List<dynamic>).cast<Map<String, dynamic>>();
  List<Map<String, dynamic>> noteVersions(String id) =>
      (_call2(_noteVersions, id) as List<dynamic>).cast<Map<String, dynamic>>();
  Map<String, dynamic> noteResolve(String id, Map<String, Object?> merged) =>
      _call3(_noteResolve, id, jsonEncode(merged)) as Map<String, dynamic>;

  Map<String, dynamic> commit() => _call1('od_commit') as Map<String, dynamic>;
  Map<String, dynamic> push() => _call1('od_push') as Map<String, dynamic>;
  Map<String, dynamic> pull() => _call1('od_pull') as Map<String, dynamic>;
  Map<String, dynamic> sync() => _call1('od_sync') as Map<String, dynamic>;
  void announce() => _call1('od_announce');
  Map<String, dynamic> requestHistory() => _call1('od_request_history') as Map<String, dynamic>;

  List<Map<String, dynamic>> devices() => (_call1('od_devices') as List<dynamic>).cast<Map<String, dynamic>>();
  void deviceApprove(String serialNo) => _call2(_deviceApprove, serialNo);
  void deviceRevoke(String serialNo) => _call2(_deviceRevoke, serialNo);
  Map<String, dynamic> status() => _call1('od_status') as Map<String, dynamic>;

  /// {"pro":false} or {"pro":true,"product","id","emails":[bound sync mailboxes],"issued","code"}.
  Map<String, dynamic> licenseStatus() => _call1('od_license_status') as Map<String, dynamic>;

  /// Verifies and stores a signed ODL1 code. Throws LICENSE_BAD / LICENSE_UNAVAILABLE.
  Map<String, dynamic> licenseApply(String code) => _call2(_licenseApply, code) as Map<String, dynamic>;
}

typedef _Core1D = Pointer<Utf8> Function(Pointer<Void>);
typedef _Core2D = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _Core3D = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
