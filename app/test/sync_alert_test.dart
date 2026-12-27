import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/controller.dart';
import 'package:oceandiary/l10n.dart';

void main() {
  S.zh = true; // tests are written against the zh UI
  Map<String, dynamic> status({Map<String, dynamic>? send, int junk = 0, Map<String, dynamic>? fetch}) => <String, dynamic>{
        'send_error': send,
        'junk': <String, dynamic>{'count': junk, 'dairy_ids': <String>[]},
        'fetch_error': fetch,
      };

  test('no problem, no alert', () => expect(syncProblem(status()), isNull));

  test('quota and rejection pop up with the server text and offer a retry', () {
    final SyncAlert quota = syncProblem(status(send: <String, dynamic>{'code': 'QUOTA', 'message': '550 daily limit exceeded', 'dairy_id': 'note_1'}))!;
    expect(quota.popup, isTrue);
    expect(quota.retry, isTrue);
    expect(quota.short, '配额已用尽');
    expect(quota.message, contains('550 daily limit exceeded'));
    expect(quota.message, contains('note_1'));
    final SyncAlert rejected = syncProblem(status(send: <String, dynamic>{'code': 'REJECTED', 'message': '554 spam'}))!;
    expect(rejected.popup, isTrue);
    expect(rejected.short, '邮件被拒收');
  });

  test('temporary failures only show in the status bar', () {
    final SyncAlert t = syncProblem(status(send: <String, dynamic>{'code': 'TEMPORARY', 'message': 'timeout'}))!;
    expect(t.popup, isFalse);
  });

  test('sync mails in the junk folder ask the user to act', () {
    final SyncAlert j = syncProblem(status(junk: 3))!;
    expect(j.popup, isFalse); // junk findings surface as the banner under the search field, never a popup
    expect(j.short, '有 3 封同步邮件在垃圾箱');
    expect(j.message, contains('非垃圾邮件'));
  });

  test('send problems take precedence over junk and fetch problems', () {
    final SyncAlert a = syncProblem(status(send: <String, dynamic>{'code': 'AUTH_FAILED', 'message': '535'}, junk: 2,
        fetch: <String, dynamic>{'code': 'TEMPORARY', 'message': 'x'}))!;
    expect(a.title, '邮箱登录失败');
  });
}
