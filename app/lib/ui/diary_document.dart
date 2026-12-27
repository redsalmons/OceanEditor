import 'package:appflowy_editor/appflowy_editor.dart';

/// Bridges the block editor and the encrypted Markdown body. Keep the spelling
/// of untouched blocks; never import a block through a lossy conversion.
class DiaryDocument {
  DiaryDocument(String source)
    : newline = source.contains('\r\n') ? '\r\n' : '\n' {
    final physical = source.split('\n');
    final lines = [
      for (final line in physical)
        line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
    ];
    for (final node in _parseNodes(physical, lines)) {
      document.root.insert(node);
    }
  }

  /// Parses [lines] into top-level nodes. [rawSrc] supplies the original
  /// lines for verbatim storage; for nested quote content both arguments
  /// are the `>`-stripped inner lines.
  List<Node> _parseNodes(List<String> rawSrc, List<String> lines) {
    final parents = <Node>[];
    final nodes = <Node>[];
    void attach(Node node) {
      if (parents.isEmpty) {
        nodes.add(node);
      } else {
        parents.last.insert(node);
      }
    }

    void remember(Node node, int depth, int start, int end) {
      final crlf = end < rawSrc.length - 1 && rawSrc[end].endsWith('\r');
      final raw = rawSrc.sublist(start, end + 1).join('\n');
      _original[node.id] = (
        depth: depth,
        encoded: _line(node),
        raw: crlf ? raw.substring(0, raw.length - 1) : raw,
        separator: crlf
            ? '\r\n'
            : end == rawSrc.length - 1
            ? newline
            : '\n',
      );
    }

    for (var i = 0; i < lines.length; i++) {
      final startLine = i;
      var raw = lines[i];
      final fence = fenceStart.firstMatch(raw);
      if (fence != null) {
        final start = i;
        final marker = fence[1]!;
        final close = RegExp('^${marker[0]}{${marker.length},}\\s*\$');
        while (++i < lines.length && !close.hasMatch(lines[i])) {}
        final closed = i < lines.length;
        final node = codeBlock(
          lines.sublist(start + 1, i).join('\n'),
          marker,
          fence[2]!,
          closed,
        );
        parents.clear();
        attach(node);
        remember(node, 0, start, closed ? i : i - 1);
        continue;
      }
      if (RegExp(r'^ {0,3}>').hasMatch(raw)) {
        // Consecutive `>` lines form one blockquote (and one callout).
        final start = i;
        final quoteLine = RegExp(r'^ {0,3}> ?');
        final inner = <String>[];
        while (i < lines.length && quoteLine.hasMatch(lines[i])) {
          inner.add(lines[i].replaceFirst(quoteLine, ''));
          i++;
        }
        i--;
        // The inner content is ordinary Markdown: the first line stays
        // in the delta when it is paragraph text (callout markers and
        // plain-quote first lines live there) and every remaining line
        // becomes a child block so it edits with native block behaviour.
        final innerNodes = _parseNodes(inner, inner);
        final headIsParagraph = innerNodes.isNotEmpty &&
            innerNodes.first.type == ParagraphBlockKeys.type;
        final node = quoteNode(
          delta: Delta()
            ..insert(
              headIsParagraph
                  ? innerNodes.first.delta?.toPlainText() ?? ''
                  : '',
            ),
        );
        for (final child in innerNodes.sublist(headIsParagraph ? 1 : 0)) {
          node.insert(child);
        }
        parents.clear();
        attach(node);
        // The remembered raw covers only the first line; children carry
        // their own originals which regain the `> ` prefix on write.
        if (headIsParagraph) remember(node, 0, start, start);
        continue;
      }
      if (raw.contains('|') &&
          i + 1 < lines.length &&
          RegExp(
            r'^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)+\|?\s*$',
          ).hasMatch(lines[i + 1])) {
        final start = i++;
        while (i + 1 < lines.length && lines[i + 1].contains('|')) {
          i++;
        }
        raw = lines.sublist(start, i + 1).join('\n');
      }
      final prefix = _list.firstMatch(raw)?[1];
      final depth = prefix == null
          ? 0
          : (prefix.replaceAll('\t', '  ').length ~/ 2).clamp(
              0,
              parents.length,
            );
      // Drop the measured list indent (and stray leading whitespace) so
      // inner lines like ` - [ ] x` still parse as blocks, not literals.
      final text = prefix == null
          ? raw
          : raw.substring(prefix.length).trimLeft();
      final node = _parse(text);
      parents.removeRange(depth, parents.length);
      attach(node);
      if (prefix != null) parents.add(node);
      remember(node, depth, startLine, i);
    }
    // A trailing embedded/quote block leaves no place for the caret
    // below it.
    if (nodes.lastOrNull?.type == 'code' ||
        nodes.lastOrNull?.type == QuoteBlockKeys.type) {
      nodes.add(paragraphNode());
    }
    return nodes;
  }

  static final _list = RegExp(r'^([ \t]*)(?:[-*+]|\d+\.) ');
  static final fenceStart = RegExp(r'^(`{3,}|~{3,})([^`]*)$');
  static Node codeBlock(
    String text,
    String fence,
    String language,
    bool closed,
  ) => Node(
    type: 'code',
    attributes: {
      'delta': (Delta()..insert(text)).toJson(),
      'fence': fence,
      'language': language,
      'closed': closed,
    },
  );
  final String newline;
  final document = Document.blank();
  final _original =
      <String, ({int depth, String raw, String encoded, String separator})>{};

  static String _line(Node node) {
    if (node.type == 'code') {
      final fence = node.attributes['fence'] ?? '```';
      final close = node.attributes['closed'] == false ? '' : '\n$fence';
      return '$fence${node.attributes['language'] ?? ''}\n${node.delta!.toPlainText()}$close';
    }
    final delta = node.delta;
    if (delta != null) {
      final text = DeltaMarkdownEncoder().convert(delta);
      switch (node.type) {
        case ParagraphBlockKeys.type:
          return text;
        case TodoListBlockKeys.type:
          return '- [${node.attributes[TodoListBlockKeys.checked] == true ? 'x' : ' '}] $text';
        case HeadingBlockKeys.type:
          return '${'#' * (node.attributes[HeadingBlockKeys.level] as int)} $text';
        case BulletedListBlockKeys.type:
          return '- $text';
        case NumberedListBlockKeys.type:
          return '${node.attributes[NumberedListBlockKeys.number] ?? 1}. $text';
        case QuoteBlockKeys.type:
          return text.split('\n').map((l) => '> $l').join('\n');
      }
    }
    // The upstream encoder reparents children; never give it live editor nodes.
    final copy = node.type == TableBlockKeys.type
        ? node.copyWith()
        : node.copyWith(children: []);
    final temp = Document(root: pageNode(children: [copy]));
    try {
      final encoded = documentToMarkdown(temp);
      return encoded.endsWith('\n')
          ? encoded.substring(0, encoded.length - 1)
          : encoded;
    } finally {
      temp.dispose();
    }
  }

  static Node _parse(String raw) {
    if (raw.isEmpty || raw.contains('![')) return paragraphNode(text: raw);
    final parsed = markdownToDocument(raw);
    try {
      final node = parsed.first;
      if (node != null && parsed.root.children.length == 1) {
        final encoded = _line(node);
        String normalized(String s) => s
            .replaceFirst(RegExp(r'^[-+] '), '* ')
            .replaceAllMapped(
              RegExp(r'(?<!\*)\*([^*\n]+)\*(?!\*)'),
              (m) => '_${m[1]}_',
            );
        if (normalized(raw) == normalized(encoded)) return node.copyWith();
        if (node.type == TableBlockKeys.type) {
          String cells(String table) => table
              .split('\n')
              .asMap()
              .entries
              .map(
                (e) => e.key == 1
                    ? e.value.replaceAll(RegExp(r'[-\s]'), '')
                    : e.value.split('|').map((cell) => cell.trim()).join('|'),
              )
              .join('\n');
          if (cells(raw) == cells(encoded)) return node.copyWith();
        }
      }
      return paragraphNode(text: raw);
    } finally {
      parsed.dispose();
    }
  }

  String markdown() {
    final buffer = StringBuffer();
    var separator = '';
    void visit(Node node, int depth, int quoteLevel) {
      final isQuote = node.type == QuoteBlockKeys.type;
      // A quote that is only a container (empty delta) emits no `>` line
      // of its own; its children carry all the content.
      final skipOwnLine = isQuote &&
          (node.delta?.toPlainText().isEmpty ?? true) &&
          node.children.isNotEmpty;
      final encoded = _line(node);
      final original = _original[node.id];
      final linePrefix = '${'> ' * quoteLevel}${'  ' * depth}';
      if (!skipOwnLine) {
        buffer.write(separator);
        if (original != null &&
            original.depth == depth &&
            original.encoded == encoded) {
          buffer.write(
            quoteLevel == 0
                ? original.raw
                : original.raw
                    .split('\n')
                    .map((l) => '${'> ' * quoteLevel}$l')
                    .join(newline),
          );
        } else {
          buffer.write(
            linePrefix +
                encoded.split('\n').join('$newline$linePrefix'),
          );
        }
      }
      separator = original?.separator ?? newline;
      if (node.type != TableBlockKeys.type) {
        for (final child in node.children) {
          visit(child, isQuote ? 0 : depth + 1, quoteLevel + (isQuote ? 1 : 0));
        }
      }
    }

    for (final node in document.root.children) {
      visit(node, 0, 0);
    }
    return buffer.toString();
  }
}
