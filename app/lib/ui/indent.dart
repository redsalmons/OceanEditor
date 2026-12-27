/// Line-based Tab/Shift+Tab indentation for the Markdown editor.
library;

int lineEnd(String text, int start) {
  final int n = text.indexOf('\n', start);
  return n < 0 ? text.length : n;
}

/// True when the line starting at [lineStart] sits inside a fenced code block.
bool inCodeBlock(String text, int lineStart) {
  bool inside = false;
  int pos = 0;
  while (pos < lineStart) {
    final int end = lineEnd(text, pos);
    if (text.substring(pos, end).trimLeft().startsWith('```')) inside = !inside;
    pos = end + 1;
  }
  return inside;
}

/// Pure indent/outdent transform over the lines touched by selection [a, b].
/// Returns the new text plus mapped selection, or null when nothing changed.
({String text, int a, int b})? indentText(String text, int a, int b, {required bool outdent}) {
  if (text.isEmpty) return null;

  // Inside a fenced code block, Tab just inserts a tab at the caret.
  final int caretLine = a == 0 ? 0 : text.lastIndexOf('\n', a - 1) + 1;
  if (inCodeBlock(text, caretLine)) {
    return (text: text.replaceRange(a, b, '\t'), a: a + 1, b: a + 1);
  }

  final int start = a == 0 ? 0 : text.lastIndexOf('\n', a - 1) + 1;
  int endPos = b;
  if (b > a && b > 0 && text[b - 1] == '\n') endPos = b - 1;

  final List<int> starts = <int>[];
  int p = start;
  while (p <= endPos) {
    starts.add(p);
    final int n = text.indexOf('\n', p);
    if (n < 0) break;
    p = n + 1;
  }

  final StringBuffer buf = StringBuffer();
  final List<List<int>> changes = <List<int>>[]; // oldStart, newStart, added, removed
  int cursor = 0;
  for (final int ls in starts) {
    final int le = lineEnd(text, ls);
    buf.write(text.substring(cursor, ls));
    final String line = text.substring(ls, le);
    int added = 0, removed = 0;
    String newLine = line;
    if (line.trim().isNotEmpty) {
      if (outdent) {
        if (line.startsWith('\t')) {
          removed = 1;
        } else {
          while (removed < 2 && removed < line.length && line[removed] == ' ') {
            removed++;
          }
        }
        newLine = line.substring(removed);
      } else {
        added = 2;
        newLine = '  $line';
      }
    }
    changes.add(<int>[ls, buf.length, added, removed]);
    buf.write(newLine);
    cursor = le;
  }
  buf.write(text.substring(cursor));
  final String next = buf.toString();
  if (next == text) return null;

  // Positions after a changed line shift by its delta; a position inside the edited
  // prefix collapses onto the new line start (or just past the added indent).
  int mapOffset(int x) {
    int base = 0; // accumulated delta from fully-passed lines
    for (final List<int> ch in changes) {
      final int delta = ch[2] - ch[3];
      if (x > ch[0] + ch[3]) {
        base += delta;
      } else if (x >= ch[0]) {
        final int rel = x - ch[0] - ch[3];
        return ch[1] + ch[2] + (rel > 0 ? rel : 0);
      } else {
        break;
      }
    }
    return x + base;
  }

  return (text: next, a: mapOffset(a).clamp(0, next.length), b: mapOffset(b).clamp(0, next.length));
}

