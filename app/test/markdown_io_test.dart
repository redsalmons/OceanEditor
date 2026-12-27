import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/io/markdown_io.dart';
import 'package:oceandiary/l10n.dart';

void main() {
  S.zh = true; // tests are written against the zh UI
  group('sanitizeFilename', () {
    test('strips Windows-illegal characters', () {
      expect(sanitizeFilename('a<b>c:d"e/f\\g|h?i*j'), 'a_b_c_d_e_f_g_h_i_j');
      expect(sanitizeFilename('  标题  '), '标题');
      expect(sanitizeFilename('名字. '), '名字');
      expect(sanitizeFilename(''), '未命名笔记');
      expect(sanitizeFilename('   '), '未命名笔记');
    });
  });

  group('decodeDocument', () {
    test('utf-8 passes through, BOM stripped', () {
      expect(decodeDocument(utf8.encode('中文 ABC')), '中文 ABC');
      expect(decodeDocument(Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode('hi')])), 'hi');
    });
    test('falls back to GBK for non-UTF-8 bytes', () {
      final bytes = gbk.encode('中文日记');
      expect(decodeDocument(Uint8List.fromList(bytes)), '中文日记');
    });
  });

  group('parseFrontmatter', () {
    test('parses folder/tags/pinned and strips block', () {
      final fm = parseFrontmatter('''---
folder: 工作/项目A
tags: [工作, 项目]
pinned: true
ocean_id: note_x
---
# 标题
正文''');
      expect(fm.folder, '工作/项目A');
      expect(fm.tags, <String>['工作', '项目']);
      expect(fm.pinned, true);
      expect(fm.oceanId, 'note_x');
      expect(fm.body, '# 标题\n正文');
    });

    test('dash-list tags', () {
      final fm = parseFrontmatter('''---
tags:
  - a
  - b
---
body''');
      expect(fm.tags, <String>['a', 'b']);
    });

    test('no frontmatter returns text untouched', () {
      expect(parseFrontmatter('hello').body, 'hello');
      expect(parseFrontmatter('---not-fm').body, '---not-fm');
    });

    test('CRLF frontmatter works', () {
      final fm = parseFrontmatter('---\r\nfolder: f\r\n---\r\nbody');
      expect(fm.folder, 'f');
      expect(fm.body, 'body');
    });
  });

  group('exportText', () {
    test('round-trips frontmatter and keeps body', () {
      final note = <String, dynamic>{
        'dairy_id': 'note_abc',
        'title': '我的日记',
        'body': '第一行\n==高亮==\n',
        'folder': '工作',
        'tags': <dynamic>['a', 'b'],
        'pinned': true,
        'created_at': 1700000000,
        'updated_at': 1700000100,
      };
      final out = exportText(note);
      expect(out, contains('ocean_id: note_abc'));
      expect(out, contains('folder: 工作'));
      expect(out, contains('tags: [a, b]'));
      expect(out, contains('pinned: true'));
      expect(out, contains('# 我的日记'));
      expect(out.trimRight().endsWith('==高亮=='), isTrue);

      // Re-parse: exported frontmatter is readable again.
      final fm = parseFrontmatter(out);
      expect(fm.folder, '工作');
      expect(fm.tags, <String>['a', 'b']);
      expect(fm.pinned, true);
    });

    test('no title skips the H1 line', () {
      final note = <String, dynamic>{
        'dairy_id': 'n', 'title': '', 'body': 'x', 'folder': '', 'tags': <dynamic>[], 'pinned': false,
        'created_at': 0, 'updated_at': 0,
      };
      expect(exportText(note), isNot(contains('# ')));
    });
  });
}
