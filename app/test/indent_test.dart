import 'package:flutter_test/flutter_test.dart';
import 'package:oceandiary/ui/indent.dart';

void main() {
  test('Tab indents the current line by two spaces', () {
    final r = indentText('- [ ] 任务一\n- [ ] 任务二', 5, 5, outdent: false)!;
    expect(r.text, '  - [ ] 任务一\n- [ ] 任务二');
    expect(r.a, 7); // caret moved with the line content
    expect(r.b, 7);
  });

  test('Shift+Tab outdents one level', () {
    final r = indentText('  - [ ] 子任务\n- [ ] 父任务', 8, 8, outdent: true)!;
    expect(r.text, '- [ ] 子任务\n- [ ] 父任务');
    expect(r.a, 6);
  });

  test('repeated Tab deepens nesting', () {
    var r = indentText('- item', 3, 3, outdent: false)!;
    r = indentText(r.text, r.a, r.b, outdent: false)!;
    expect(r.text, '    - item');
    expect(r.a, 7);
  });

  test('multi-line selection indents every touched line, skips blank lines', () {
    final String src = '- a\n\n- b\n- c';
    // select from inside line1 to inside line3
    final r = indentText(src, 1, src.length - 1, outdent: false)!;
    expect(r.text, '  - a\n\n  - b\n  - c');
    expect(r.a, 3);
    expect(r.b, 17); // caret stays before 'c' in the last line
  });

  test('selection ending at a line start does not indent that line', () {
    final String src = '- a\n- b';
    final r = indentText(src, 0, 4, outdent: false)!; // ends right after "\n" of line 1
    expect(r.text, '  - a\n- b');
  });

  test('outdent removes a tab or up to two spaces', () {
    expect(indentText('\t- x', 3, 3, outdent: true)!.text, '- x');
    expect(indentText('    - x', 5, 5, outdent: true)!.text, '  - x');
    expect(indentText('- x', 2, 2, outdent: true), isNull);
  });

  test('inside fenced code block Tab inserts a tab at the caret', () {
    final String src = '```\ncode\n```';
    final r = indentText(src, 6, 6, outdent: false)!;
    expect(r.text, '```\nco\tde\n```');
    expect(r.a, 7);
  });

  test('caret inside removed prefix collapses to the new line start', () {
    final r = indentText('  - x', 1, 1, outdent: true)!;
    expect(r.text, '- x');
    expect(r.a, 0);
  });

  test('empty document is a no-op', () {
    expect(indentText('', 0, 0, outdent: false), isNull);
  });
}
