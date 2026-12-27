import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oceandiary_core/oceandiary_core.dart';
import 'package:oceandiary/l10n.dart';

void main() {
  S.zh = true; // tests are written against the zh UI
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('native core loads and runs the full note + device pairing flow over FFI', () {
    expect(OceanCore.version(), '0.1.0');
    final Directory tmp = Directory.systemTemp.createTempSync('od_ffi_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final OceanIdentity ida = OceanCore.generateIdentity(accountId: 'acct_ffi', deviceName: 'A');
    final OceanIdentity idb = OceanCore.generateIdentity(accountId: 'acct_ffi', deviceName: 'B');
    expect(ida.serialNo, startsWith('sha256_'));
    expect(ida.serialNo, isNot(idb.serialNo));

    final OceanCore a = OceanCore.open(dbPath: '${tmp.path}/a.db', secretBlob: ida.secretBlob, dbKey: 'ab' * 32, options: <String, Object?>{'chunk_size': 64});
    final OceanCore b = OceanCore.open(dbPath: '${tmp.path}/b.db', secretBlob: idb.secretBlob, options: <String, Object?>{'chunk_size': 64});
    addTearDown(a.close);
    addTearDown(b.close);
    a.useMemoryTransport('ffi-box');
    b.useMemoryTransport('ffi-box');

    for (int i = 0; i < 2; i++) {
      a.sync();
      b.sync();
    }
    a.deviceApprove(idb.serialNo);
    b.deviceApprove(ida.serialNo);
    for (int i = 0; i < 2; i++) {
      a.sync();
      b.sync();
    }

    final String body = List<String>.generate(30, (int i) => 'line $i 日本語 ✓').join('\n');
    final Map<String, dynamic> n = a.noteCreate(<String, Object?>{'title': 'FFI note', 'body': body});
    a.sync();
    b.sync();
    final Map<String, dynamic> got = b.noteGet(n['dairy_id'] as String);
    expect(got['title'], 'FFI note');
    expect(got['body'], body);
    expect(got['decrypt_state'], 'ready');
    expect(b.status()['corrupt_messages'], 0);

    expect(() => a.noteGet('missing'), throwsA(isA<OceanCoreException>().having((OceanCoreException e) => e.code, 'code', 'NOTE_NOT_FOUND')));
  });
}
