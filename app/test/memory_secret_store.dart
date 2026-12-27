import 'package:oceandiary/secure_store.dart';

/// Platform-neutral stand-in for the secure store in tests.
class MemorySecretStore implements SecretStore {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}
