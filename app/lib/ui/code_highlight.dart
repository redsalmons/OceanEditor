import 'package:flutter/material.dart';

/// Lightweight regex-based syntax highlighting for embedded code blocks.
/// Produces display spans only; the underlying text stays plain Markdown.
class CodeHighlighter {
  const CodeHighlighter({
    required this.keyword,
    required this.string,
    required this.comment,
    required this.number,
  });

  final Color keyword, string, comment, number;

  static const _keywords = <String, String>{
    'java':
        r'\b(abstract|boolean|break|byte|case|catch|class|const|continue|default|do|double|else|enum|extends|final|finally|float|for|if|implements|import|instanceof|int|interface|long|new|package|private|protected|public|return|short|static|super|switch|synchronized|this|throw|throws|transient|try|void|volatile|while|null|true|false|var|record|sealed)\b',
    'js':
        r'\b(async|await|break|case|catch|class|const|continue|debugger|default|delete|do|else|export|extends|finally|for|function|if|import|in|instanceof|let|new|of|return|static|super|switch|this|throw|try|typeof|var|void|while|with|yield|null|undefined|true|false)\b',
    'ts':
        r'\b(async|await|break|case|catch|class|const|continue|debugger|default|delete|do|else|export|extends|finally|for|function|if|import|in|instanceof|interface|let|new|of|return|static|super|switch|this|throw|try|type|typeof|var|void|while|with|yield|null|undefined|true|false|string|number|boolean|any)\b',
    'python':
        r'\b(and|as|assert|async|await|break|class|continue|def|del|elif|else|except|finally|for|from|global|if|import|in|is|lambda|nonlocal|not|or|pass|raise|return|try|while|with|yield|None|True|False|self)\b',
    'shell':
        r'\b(case|do|done|elif|else|esac|export|fi|for|function|if|in|local|return|then|until|while|echo|cd|set|shift|source)\b',
    'dart':
        r'\b(abstract|as|assert|async|await|break|case|catch|class|const|continue|covariant|default|deferred|do|dynamic|else|enum|export|extends|extension|external|factory|final|finally|for|get|if|implements|import|in|interface|is|late|library|mixin|new|null|on|operator|part|required|rethrow|return|set|show|static|super|switch|this|throw|try|typedef|var|void|while|with|yield|true|false)\b',
    'c':
        r'\b(auto|break|case|char|const|continue|default|do|double|else|enum|extern|float|for|goto|if|inline|int|long|register|restrict|return|short|signed|sizeof|static|struct|switch|typedef|union|unsigned|void|volatile|while|NULL)\b',
    'cpp':
        r'\b(auto|bool|break|case|catch|char|class|const|constexpr|continue|decltype|default|delete|do|double|else|enum|explicit|export|extern|float|for|friend|goto|if|inline|int|long|mutable|namespace|new|noexcept|nullptr|operator|private|protected|public|register|return|short|signed|sizeof|static|struct|switch|template|this|throw|try|typedef|typename|union|unsigned|using|virtual|void|volatile|while)\b',
    'go':
        r'\b(break|case|chan|const|continue|default|defer|else|fallthrough|for|func|go|goto|if|import|interface|map|package|range|return|select|struct|switch|type|var|nil|true|false)\b',
    'rust':
        r'\b(as|async|await|break|const|continue|crate|dyn|else|enum|extern|false|fn|for|if|impl|in|let|loop|match|mod|move|mut|pub|ref|return|self|Self|static|struct|super|trait|true|type|unsafe|use|where|while)\b',
    'sql':
        r'\b(ADD|ALL|ALTER|AND|AS|ASC|BETWEEN|BY|CASE|CREATE|DELETE|DESC|DISTINCT|DROP|ELSE|END|EXISTS|FROM|GROUP|HAVING|IN|INSERT|INTO|IS|JOIN|LEFT|LIKE|LIMIT|NOT|NULL|ON|OR|ORDER|OUTER|RIGHT|SELECT|SET|TABLE|THEN|UNION|UPDATE|VALUES|WHEN|WHERE)\b',
  };

  static String _normalize(String language) {
    switch (language.toLowerCase().trim()) {
      case 'sh':
      case 'bash':
      case 'zsh':
      case 'shell':
      case 'fish':
        return 'shell';
      case 'javascript':
      case 'jsx':
      case 'mjs':
      case 'cjs':
        return 'js';
      case 'typescript':
      case 'tsx':
        return 'ts';
      case 'py':
      case 'python3':
        return 'python';
      case 'c++':
      case 'cc':
      case 'cxx':
      case 'hpp':
      case 'objc':
      case 'objective-c':
        return 'cpp';
      case 'golang':
        return 'go';
      case 'rs':
        return 'rust';
      default:
        return language.toLowerCase().trim();
    }
  }

  /// Splits [source] into styled spans. Comments/strings win over keywords.
  TextSpan highlight(String source, String language, TextStyle base) {
    final norm = _normalize(language);
    final keywords = _keywords[norm];
    final pieces = <_Token>[];
    final literal = RegExp(
      switch (norm) {
        'shell' || 'python' || 'yaml' =>
          r"""#[^\n]*|"[^"\n]*"|'[^'\n]*'""",
        'html' || 'xml' =>
          r"""<!--[\s\S]*?-->|"[^"\n]*"|'[^'\n]*'""",
        _ =>
          r"""//[^\n]*|/\*[\s\S]*?\*/|"[^"\n]*"|'[^'\n]*'|`[^`\n]*`""",
      },
    );
    var covered = List<bool>.filled(source.length, false);
    void mark(int s, int e, Color c) {
      pieces.add(_Token(s, e, c));
      for (var i = s; i < e; i++) {
        covered[i] = true;
      }
    }

    for (final m in literal.allMatches(source)) {
      final t = m[0]!;
      final isComment = t.startsWith('//') ||
          t.startsWith('/*') ||
          t.startsWith('<!--') ||
          t.startsWith('#');
      mark(m.start, m.end, isComment ? comment : string);
    }
    final word = RegExp(
      keywords == null
          ? r'\b\d+(\.\d+)?\b'
          : '$keywords|\\b\\d+(\\.\\d+)?\\b',
      caseSensitive: norm != 'sql',
    );
    for (final m in word.allMatches(source)) {
      if (covered.sublist(m.start, m.end).contains(true)) continue;
      mark(
        m.start,
        m.end,
        RegExp(r'^\d').hasMatch(m[0]!) ? number : keyword,
      );
    }
    pieces.sort((a, b) => a.start.compareTo(b.start));
    final children = <TextSpan>[];
    var pos = 0;
    for (final t in pieces) {
      if (t.start > pos) {
        children.add(TextSpan(text: source.substring(pos, t.start)));
      }
      children.add(
        TextSpan(
          text: source.substring(t.start, t.end),
          style: TextStyle(color: t.color),
        ),
      );
      pos = t.end;
    }
    if (pos < source.length) {
      children.add(TextSpan(text: source.substring(pos)));
    }
    return TextSpan(style: base, children: children);
  }
}

class _Token {
  const _Token(this.start, this.end, this.color);
  final int start, end;
  final Color color;
}
