import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'l10n.dart';

/// Platform secure store for identity secrets (design: Keychain / Keystore / current-user DPAPI).
///
/// Failures surface as [SecretStoreException]; callers must never fall back to plaintext.
abstract class SecretStore {
  factory SecretStore.platform() => Platform.isWindows ? DpapiSecretStore() : _PluginSecretStore();

  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecretStoreException implements Exception {
  SecretStoreException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// All secrets live under the app's own namespace (Keychain service / Android storage namespace), matching the
/// options earlier builds used so existing entries stay reachable.
const String _secureNamespace = 'oceandiary_storage';
const FlutterSecureStorage _plugin = FlutterSecureStorage(
  iOptions: IOSOptions(accountName: _secureNamespace),
  mOptions: MacOsOptions(accountName: _secureNamespace, usesDataProtectionKeychain: false),
  aOptions: AndroidOptions(storageNamespace: _secureNamespace),
);

/// Wraps a plugin channel failure as [SecretStoreException]. Anything else (argument errors, decode bugs) propagates.
SecretStoreException _wrap(Object error, String op) {
  if (error is MissingPluginException) {
    return SecretStoreException(S.storePluginMissing(op, '$error'));
  }
  return SecretStoreException(S.storeOpFailed(op, '$error'));
}

class _PluginSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async {
    try {
      return await _plugin.read(key: key);
    } on PlatformException catch (e) {
      throw _wrap(e, S.storeRead);
    } on MissingPluginException catch (e) {
      throw _wrap(e, S.storeRead);
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _plugin.write(key: key, value: value);
    } on PlatformException catch (e) {
      throw _wrap(e, S.storeWrite);
    } on MissingPluginException catch (e) {
      throw _wrap(e, S.storeWrite);
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _plugin.delete(key: key);
    } on PlatformException catch (e) {
      throw _wrap(e, S.storeDelete);
    } on MissingPluginException catch (e) {
      throw _wrap(e, S.storeDelete);
    }
  }
}

/// Windows: one file per key under the app support directory, holding a current-user DPAPI blob.
///
/// Unlike flutter_secure_storage, a blob that fails to decrypt is kept on disk (it may belong to another user or
/// machine and must not be silently replaced). Entries written by earlier builds through flutter_secure_storage are
/// migrated on first read.
class DpapiSecretStore implements SecretStore {
  DpapiSecretStore({this.directory, this.migrateLegacy = true});

  /// Defaults to the app support directory.
  final Directory? directory;
  final bool migrateLegacy;

  static final RegExp _safeKey = RegExp(r'^[A-Za-z0-9._-]+$');

  Future<File> fileFor(String key) async {
    if (!_safeKey.hasMatch(key)) throw ArgumentError.value(key, 'key', 'only [A-Za-z0-9._-] allowed');
    final Directory dir = directory ?? await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$key.dpapi');
  }

  @override
  Future<String?> read(String key) async {
    final File f = await fileFor(key);
    if (f.existsSync()) {
      final Uint8List plain = dpapiUnprotect(await f.readAsBytes(), _entropy(key));
      try {
        return utf8.decode(plain);
      } on FormatException {
        throw SecretStoreException(S.dpapiCorrupt(f.path));
      }
    }
    if (!migrateLegacy) return null;
    final String? legacy = await _PluginSecretStore().read(key);
    if (legacy == null) return null;
    await write(key, legacy);
    await _plugin.delete(key: key);
    return legacy;
  }

  @override
  Future<void> write(String key, String value) async {
    final File f = await fileFor(key);
    await f.parent.create(recursive: true);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(dpapiProtect(utf8.encode(value), _entropy(key), 'OceanDiary $key'), flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> delete(String key) async {
    final File f = await fileFor(key);
    if (f.existsSync()) await f.delete();
    if (migrateLegacy) await _PluginSecretStore().delete(key);
  }

  static Uint8List _entropy(String key) => utf8.encode('OceanDiary/DPAPI/v1/$key');
}

// ---- DPAPI FFI ---------------------------------------------------------------------------------------------------

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _ProtectC = Int32 Function(
    Pointer<_DataBlob>, Pointer<Utf16>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_DataBlob>);
typedef _ProtectD = int Function(
    Pointer<_DataBlob>, Pointer<Utf16>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, int, Pointer<_DataBlob>);
typedef _UnprotectC = Int32 Function(Pointer<_DataBlob>, Pointer<Pointer<Utf16>>, Pointer<_DataBlob>, Pointer<Void>,
    Pointer<Void>, Uint32, Pointer<_DataBlob>);
typedef _UnprotectD = int Function(
    Pointer<_DataBlob>, Pointer<Pointer<Utf16>>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, int, Pointer<_DataBlob>);

const int _cryptProtectUiForbidden = 0x1;

final DynamicLibrary _crypt32 = DynamicLibrary.open('crypt32.dll');
final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
final _ProtectD _protect = _crypt32.lookupFunction<_ProtectC, _ProtectD>('CryptProtectData');
final _UnprotectD _unprotect = _crypt32.lookupFunction<_UnprotectC, _UnprotectD>('CryptUnprotectData');
final Pointer<Void> Function(Pointer<Void>) _localFree =
    _kernel32.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>('LocalFree');
final int Function() _getLastError = _kernel32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');

Pointer<_DataBlob> _blob(Arena arena, List<int> bytes) {
  final Pointer<Uint8> data = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  data.asTypedList(bytes.length).setAll(0, bytes);
  return arena<_DataBlob>()
    ..ref.cbData = bytes.length
    ..ref.pbData = data;
}

Uint8List _takeOutput(Pointer<_DataBlob> out) {
  try {
    return Uint8List.fromList(out.ref.pbData.asTypedList(out.ref.cbData));
  } finally {
    out.ref.pbData.asTypedList(out.ref.cbData).fillRange(0, out.ref.cbData, 0);
    _localFree(out.ref.pbData.cast());
  }
}

/// Encrypts [plain] with current-user DPAPI, bound to [entropy].
Uint8List dpapiProtect(List<int> plain, List<int> entropy, String description) => using((Arena a) {
      final Pointer<_DataBlob> input = _blob(a, plain);
      final Pointer<_DataBlob> out = a<_DataBlob>();
      try {
        final bool ok = _protect(input, description.toNativeUtf16(allocator: a), _blob(a, entropy), nullptr, nullptr,
                _cryptProtectUiForbidden, out) !=
            0;
        // GetLastError must be read before any other native work; a later FFI call may clobber it. A 0 means it was
        // already lost, so the message omits it rather than reporting a wrong code.
        if (!ok) {
          final int code = _getLastError();
          throw SecretStoreException(S.dpapiEncryptFailed(code));
        }
        return _takeOutput(out);
      } finally {
        input.ref.pbData.asTypedList(plain.length).fillRange(0, plain.length, 0);
      }
    });

/// Decrypts a DPAPI blob produced by [dpapiProtect] for the same user and [entropy].
Uint8List dpapiUnprotect(List<int> cipher, List<int> entropy) => using((Arena a) {
      final Pointer<_DataBlob> out = a<_DataBlob>();
      final bool ok = _unprotect(_blob(a, cipher), nullptr, _blob(a, entropy), nullptr, nullptr,
              _cryptProtectUiForbidden, out) !=
          0;
      if (!ok) {
        final int code = _getLastError();
        throw SecretStoreException(S.dpapiDecryptFailed(code));
      }
      return _takeOutput(out);
    });
