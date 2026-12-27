import 'dart:io';

import 'package:oceandiary/controller.dart';

import 'memory_secret_store.dart';

/// A controller pointed at a throwaway data directory and an in-memory secret store, so integration tests never touch
/// the real %APPDATA%/Application Support state (no leftover notes, tags or keys between runs).
AppController isolatedController() {
  final Directory dir = Directory.systemTemp.createTempSync('od_it_');
  return AppController(secrets: MemorySecretStore(), dataDir: () async => dir);
}
