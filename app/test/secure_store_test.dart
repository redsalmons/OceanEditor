import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/secure_store.dart';

import 'memory_secret_store.dart';
import 'package:oceandiary/l10n.dart';

void main() {
  // init() extracts the bundled CA certificate via rootBundle, which needs the services binding.
  TestWidgetsFlutterBinding.ensureInitialized();
  S.zh = true; // tests are written against the zh UI
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('od_dpapi_'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('DPAPI', () {
    test('roundtrip stores ciphertext only', () async {
      final DpapiSecretStore s = DpapiSecretStore(directory: dir, migrateLegacy: false);
      const String secret = 'secret-blob-身份-✓';
      await s.write('oceandiary.identity.v1', secret);
      final File f = await s.fileFor('oceandiary.identity.v1');
      final List<int> raw = f.readAsBytesSync();
      expect(latin1.decode(raw).contains('secret-blob'), isFalse);
      expect(File('${f.path}.tmp').existsSync(), isFalse);
      expect(await s.read('oceandiary.identity.v1'), secret);
      await s.write('oceandiary.identity.v1', 'v2');
      expect(await s.read('oceandiary.identity.v1'), 'v2');
    });

    test('missing key reads as null', () async {
      expect(await DpapiSecretStore(directory: dir, migrateLegacy: false).read('absent'), isNull);
    });

    test('tampered blob fails loudly and is kept on disk', () async {
      final DpapiSecretStore s = DpapiSecretStore(directory: dir, migrateLegacy: false);
      await s.write('k', 'value');
      final File f = await s.fileFor('k');
      final List<int> raw = f.readAsBytesSync();
      raw[raw.length - 5] ^= 0xFF;
      f.writeAsBytesSync(raw);
      await expectLater(s.read('k'), throwsA(isA<SecretStoreException>()));
      expect(f.readAsBytesSync(), raw);
    });

    test('blob is bound to its key (entropy)', () async {
      final DpapiSecretStore s = DpapiSecretStore(directory: dir, migrateLegacy: false);
      await s.write('a', 'value');
      (await s.fileFor('a')).copySync((await s.fileFor('b')).path);
      await expectLater(s.read('b'), throwsA(isA<SecretStoreException>()));
    });

    test('unsafe key names are rejected', () async {
      expect(() => DpapiSecretStore(directory: dir).fileFor(r'..\evil'), throwsArgumentError);
    });
  }, skip: !Platform.isWindows);

  group('AppController identity guard', () {
    test('existing database without a key does not create a new identity', () async {
      File('${dir.path}${Platform.pathSeparator}oceandiary.db').writeAsStringSync('old');
      final MemorySecretStore store = MemorySecretStore();
      final AppController c = AppController(secrets: store, dataDir: () async => dir);
      await c.init();
      expect(c.ready, isFalse);
      expect(c.fatalError, contains('不会自动创建新身份'));
      expect(c.orphanedDb, isNotNull);
      expect(store.values, isEmpty);
    });

    test('setting the orphaned database aside renames it with its WAL files', () async {
      final String db = '${dir.path}${Platform.pathSeparator}oceandiary.db';
      File(db).writeAsStringSync('old');
      File('$db-wal').writeAsStringSync('wal');
      final AppController c = AppController(secrets: MemorySecretStore(), dataDir: () async => dir);
      await c.init();
      // init() runs again afterwards; the native core is not loaded in host unit tests, so only the files are checked.
      await c.setAsideOrphanedDb();
      expect(File(db).existsSync(), isFalse);
      final List<String> names = dir.listSync().map((FileSystemEntity e) => e.uri.pathSegments.last).toList();
      expect(names.where((String n) => RegExp(r'^oceandiary\.db\.unreadable-\d+$').hasMatch(n)), hasLength(1));
      expect(names.where((String n) => RegExp(r'^oceandiary\.db\.unreadable-\d+-wal$').hasMatch(n)), hasLength(1));
      expect(c.orphanedDb, isNull);
    });
  });
}
