import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/painting.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../theme.dart';
import '../ui/callout_style.dart';
import '../ui/code_highlight.dart';
import '../ui/mermaid_preview.dart';

/// PDF has no alpha here: blend the app's translucent tokens onto white paper.
PdfColor _pdf(Color c) =>
    PdfColor.fromInt(Color.alphaBlend(c, const Color(0xFFFFFFFF)).toARGB32());

/// Typesets the editor's block tree (the same nodes the editor shows) as real
/// PDF text. Every block is built from spanning widgets only, so any block may
/// continue on the next page.
class PdfNoteRenderer {
  PdfNoteRenderer({
    required this.regular,
    required this.bold,
    required this.area,
  });
  final pw.Font regular, bold;

  /// Printable page area in points; diagrams are scaled to fit inside it.
  final PdfPoint area;

  static const OdTokens _od = OdTokens.light;
  static const double _indent = 16;
  static final PdfColor _ink = _pdf(_od.textPrimary),
      _muted = _pdf(_od.textSecondary),
      _faint = _pdf(_od.textTertiary),
      _accent = _pdf(_od.accent),
      _rule = PdfColor.fromInt(0xFFDDE0E4),
      _tint = _pdf(_od.bgSurface),
      _codeTint = _pdf(_od.bgActive),
      _mark = _pdf(_od.accent.withValues(alpha: 0.22));
  static final CodeHighlighter _highlighter = CodeHighlighter(
    keyword: _od.accent,
    string: const Color(0xFF2F9E44),
    comment: _od.textTertiary,
    number: _od.danger,
  );

  /// `wordSpacing: 0` because [_splitLine] returns spaces as words of their own.
  late final pw.TextStyle body = pw.TextStyle(
    fontNormal: regular,
    fontBold: bold,
    fontItalic: regular,
    fontBoldItalic: bold,
    fontSize: 11,
    lineSpacing: 4,
    wordSpacing: 0,
    color: _ink,
  );
  late final pw.TextStyle mono = pw.TextStyle(
    fontNormal: pw.Font.courier(),
    fontBold: pw.Font.courierBold(),
    fontFallback: <pw.Font>[regular],
    fontSize: 9.5,
    lineSpacing: 3,
    color: _ink,
  );

  List<pw.Widget> header(String title, String meta) => <pw.Widget>[
    _text(<pw.InlineSpan>[
      pw.TextSpan(text: title),
    ], _bold(body.copyWith(fontSize: 22))),
    _pad(
      _text(<pw.InlineSpan>[
        pw.TextSpan(text: meta),
      ], body.copyWith(fontSize: 9, color: _muted)),
      top: 4,
      bottom: 12,
    ),
  ];

  /// Sibling blocks in order; consecutive numbered items count up from the first one's number.
  List<pw.Widget> blocks(Iterable<af.Node> nodes) {
    final out = <pw.Widget>[];
    var number = 0;
    for (final node in nodes) {
      final numbered = node.type == af.NumberedListBlockKeys.type;
      number = !numbered
          ? 0
          : (number == 0
                ? (node.attributes[af.NumberedListBlockKeys.number] as int? ??
                      1)
                : number + 1);
      out.addAll(_block(node, number));
    }
    return out;
  }

  List<pw.Widget> _block(af.Node node, int number) {
    switch (node.type) {
      case af.HeadingBlockKeys.type:
        return <pw.Widget>[_heading(node)];
      case af.BulletedListBlockKeys.type:
        return _item(
          node,
          _text(<pw.InlineSpan>[const pw.TextSpan(text: '\u2022')], body),
        );
      case af.NumberedListBlockKeys.type:
        return _item(
          node,
          _text(<pw.InlineSpan>[pw.TextSpan(text: '$number.')], body),
        );
      case af.TodoListBlockKeys.type:
        final done = node.attributes[af.TodoListBlockKeys.checked] == true;
        return _item(node, _checkbox(done), done: done);
      case af.QuoteBlockKeys.type:
        return _quote(node);
      case 'code':
        return <pw.Widget>[_code(node)];
      case af.TableBlockKeys.type:
        return <pw.Widget>[_table(node)];
      case af.DividerBlockKeys.type:
        return <pw.Widget>[
          _pad(
            _fullWidth(
              pw.DecoratedBox(
                decoration: pw.BoxDecoration(color: _rule),
                child: pw.Padding(padding: const pw.EdgeInsets.only(top: 0.7)),
              ),
            ),
            top: 8,
            bottom: 8,
          ),
        ];
      default:
        return <pw.Widget>[_paragraph(node)];
    }
  }

  pw.Widget _paragraph(af.Node node) {
    final delta = node.delta!;
    if (delta.toPlainText().isEmpty) {
      return pw.Padding(padding: const pw.EdgeInsets.only(top: 9));
    }
    return _pad(_text(_inline(delta, body), body), top: 3, bottom: 3);
  }

  pw.Widget _heading(af.Node node) {
    final level = node.attributes[af.HeadingBlockKeys.level] as int;
    final style = _bold(
      body.copyWith(
        fontSize: switch (level) {
          1 => 19.0,
          2 => 16.0,
          3 => 14.0,
          _ => 12.0,
        },
      ),
    );
    return _pad(_text(_inline(node.delta!, style), style), top: 10, bottom: 4);
  }

  /// A list item: marker hanging in the indent, text beside it, children indented below.
  List<pw.Widget> _item(af.Node node, pw.Widget marker, {bool done = false}) {
    final style = done
        ? body.copyWith(
            color: _faint,
            decoration: pw.TextDecoration.lineThrough,
          )
        : body;
    return <pw.Widget>[
      _pad(
        _Marked(
          marker: marker,
          indent: _indent,
          text: _text(_inline(node.delta!, style), style),
        ),
        top: 2,
        bottom: 2,
      ),
      for (final child in blocks(node.children))
        pw.Padding(
          padding: const pw.EdgeInsets.only(left: _indent),
          child: child,
        ),
    ];
  }

  pw.Widget _checkbox(bool done) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 4.6),
    child: pw.Container(
      width: 8,
      height: 8,
      decoration: pw.BoxDecoration(
        color: done ? _accent : null,
        border: pw.Border.all(color: done ? _accent : _faint, width: 0.8),
        borderRadius: pw.BorderRadius.circular(1.5),
      ),
      child: done
          ? pw.CustomPaint(
              painter: (PdfGraphics canvas, PdfPoint size) => canvas
                ..setStrokeColor(PdfColors.white)
                ..setLineWidth(1)
                ..moveTo(1.8, 4.1)
                ..lineTo(3.4, 2.4)
                ..lineTo(6.3, 5.9)
                ..strokePath(),
            )
          : null,
    ),
  );

  /// A quote or `> [!type]` callout: every inner block carries the same left
  /// bar (and tint), so the frame continues across page breaks.
  List<pw.Widget> _quote(af.Node node) {
    final lines = node.delta!.toPlainText().split('\n');
    final marker = calloutMarkerRe.firstMatch(lines.first);
    final type = marker?.group(1) ?? '';
    final color = marker == null ? _rule : _pdf(calloutStyle(type).$1);
    final title = (marker?.group(3) ?? '').trim();
    final text = (marker == null ? lines : lines.skip(1)).join('\n');
    final titleStyle = _bold(body.copyWith(color: color));
    final textStyle = marker == null ? body.copyWith(color: _muted) : body;
    final inner = <pw.Widget>[
      if (marker != null)
        _text(<pw.InlineSpan>[
          pw.TextSpan(
            text: title.isNotEmpty
                ? title
                : type[0].toUpperCase() + type.substring(1),
          ),
        ], titleStyle),
      if (text.isNotEmpty)
        _pad(
          _text(_marked(text, textStyle, null).toList(), textStyle),
          top: 2,
          bottom: 2,
        ),
      ...blocks(node.children),
    ];
    final fill = marker == null
        ? null
        : _pdf(calloutStyle(type).$1.withValues(alpha: 0.08));
    return <pw.Widget>[
      for (final (i, w) in inner.indexed)
        _pad(
          _fullWidth(
            pw.DecoratedBox(
              decoration: pw.BoxDecoration(
                color: fill,
                border: pw.Border(
                  left: pw.BorderSide(color: color, width: 2.2),
                ),
              ),
              child: pw.Padding(
                padding: pw.EdgeInsets.fromLTRB(
                  9,
                  i == 0 ? 5 : 0,
                  7,
                  i == inner.length - 1 ? 6 : 0,
                ),
                child: w,
              ),
            ),
          ),
          top: i == 0 ? 4 : 0,
          bottom: i == inner.length - 1 ? 4 : 0,
        ),
    ];
  }

  pw.Widget _code(af.Node node) {
    final lang = (node.attributes['language'] ?? '').toString().trim();
    final source = node.delta!.toPlainText().replaceAll(RegExp(r'\n$'), '');
    final diagram = lang.toLowerCase() == 'mermaid'
        ? MermaidDiagram.parse(source)
        : null;
    if (diagram != null) return _diagram(diagram);
    final spans = _highlighter
        .highlight(source.replaceAll('\t', '  '), lang, const TextStyle())
        .children!
        .cast<TextSpan>();
    return _pad(
      _fullWidth(
        pw.DecoratedBox(
          decoration: pw.BoxDecoration(color: _tint),
          child: pw.Padding(
            padding: const pw.EdgeInsets.all(8),
            child: _text(
              <pw.InlineSpan>[
                if (lang.isNotEmpty)
                  pw.TextSpan(
                    text: '$lang\n',
                    style: pw.TextStyle(fontSize: 8, color: _faint),
                  ),
                for (final s in spans)
                  pw.TextSpan(
                    text: s.text,
                    style: s.style?.color == null
                        ? null
                        : pw.TextStyle(color: _pdf(s.style!.color!)),
                  ),
              ],
              mono,
              code: true,
            ),
          ),
        ),
      ),
      top: 5,
      bottom: 5,
    );
  }

  /// Draws a mindmap / flowchart with the app's own layout, as vectors, scaled to fit the page.
  pw.Widget _diagram(MermaidDiagram diagram) {
    final layout = diagram.layout(
      const TextStyle(fontSize: 12, fontFamilyFallback: kFontFallback),
    );
    final w = layout.size.width, h = layout.size.height;
    final scale = <double>[0.75, area.x / w, area.y * 0.9 / h].reduce(math.min);
    final label = body.copyWith(fontSize: 11, lineSpacing: 0, wordSpacing: 1);
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 6),
      child: pw.SizedBox(
        width: w * scale,
        height: h * scale,
        child: pw.FittedBox(
          child: pw.SizedBox(
            width: w,
            height: h,
            child: pw.Stack(
              children: <pw.Widget>[
                pw.Positioned.fill(
                  child: pw.CustomPaint(
                    painter: (PdfGraphics canvas, PdfPoint size) =>
                        _paintEdges(canvas, layout.edges, h),
                  ),
                ),
                for (final n in layout.nodes)
                  pw.Positioned(
                    left: n.rect.left,
                    top: n.rect.top,
                    child: pw.Container(
                      width: n.rect.width,
                      height: n.rect.height,
                      alignment: pw.Alignment.center,
                      padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                      decoration: pw.BoxDecoration(
                        color: n.root ? _codeTint : PdfColors.white,
                        border: pw.Border.all(color: _faint, width: 0.9),
                        borderRadius: pw.BorderRadius.circular(
                          n.rounded ? 14 : 6,
                        ),
                      ),
                      child: pw.Text(
                        n.label,
                        style: label,
                        textAlign: pw.TextAlign.center,
                        maxLines: 2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Same curve and arrowhead as the on-screen painter; PDF's y axis points up, hence `h - y`.
  static void _paintEdges(
    PdfGraphics canvas,
    List<List<Offset>> edges,
    double h,
  ) {
    canvas
      ..setStrokeColor(_faint)
      ..setFillColor(_faint)
      ..setLineWidth(1.1);
    for (final e in edges) {
      final a = e.first, b = e.last;
      final midX = (a.dx + b.dx) / 2;
      canvas
        ..moveTo(a.dx, h - a.dy)
        ..curveTo(midX, h - a.dy, midX, h - b.dy, b.dx, h - b.dy)
        ..strokePath();
      final angle = math.atan2(b.dy - a.dy, b.dx - midX);
      const s = 6.0;
      canvas
        ..moveTo(b.dx, h - b.dy)
        ..lineTo(
          b.dx - s * math.cos(angle - 0.4),
          h - (b.dy - s * math.sin(angle - 0.4)),
        )
        ..lineTo(
          b.dx - s * math.cos(angle + 0.4),
          h - (b.dy - s * math.sin(angle + 0.4)),
        )
        ..closePath()
        ..fillPath();
    }
  }

  pw.Widget _table(af.Node node) {
    final rows = node.attributes[af.TableBlockKeys.rowsLen] as int,
        cols = node.attributes[af.TableBlockKeys.colsLen] as int;
    final cells = <(int, int), af.Node>{
      for (final c in node.children)
        (
          c.attributes[af.TableCellBlockKeys.rowPosition] as int,
          c.attributes[af.TableCellBlockKeys.colPosition] as int,
        ): c,
    };
    final cell = body.copyWith(fontSize: 10);
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 6),
      child: pw.Table(
        border: pw.TableBorder.all(color: _rule, width: 0.6),
        defaultColumnWidth: const pw.FlexColumnWidth(),
        children: <pw.TableRow>[
          for (var r = 0; r < rows; r++)
            pw.TableRow(
              decoration: r == 0 ? pw.BoxDecoration(color: _tint) : null,
              children: <pw.Widget>[
                for (var c = 0; c < cols; c++)
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: _text(
                      _inline(
                        cells[(r, c)]!.children.first.delta!,
                        r == 0 ? _bold(cell) : cell,
                      ),
                      r == 0 ? _bold(cell) : cell,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  // ---- inline text -----------------------------------------------------------------------------------------------

  static pw.TextStyle _bold(pw.TextStyle s) =>
      s.copyWith(fontWeight: pw.FontWeight.bold);

  pw.RichText _text(
    List<pw.InlineSpan> spans,
    pw.TextStyle style, {
    bool code = false,
  }) => pw.RichText(
    text: pw.TextSpan(children: spans, style: style),
    overflow: pw.TextOverflow.span,
    lineSplitter: code ? null : _splitLine,
  );

  List<pw.InlineSpan> _inline(af.Delta delta, pw.TextStyle style) =>
      <pw.InlineSpan>[
        for (final op in delta.whereType<af.TextInsert>())
          ..._marked(
            op.text,
            _styled(style, op.attributes ?? const <String, dynamic>{}),
            op.attributes?['href'] as String?,
          ),
      ];

  /// Editor text attributes. Italic has no PDF counterpart: the CJK font ships no italic face.
  pw.TextStyle _styled(pw.TextStyle style, Map<String, dynamic> a) {
    var s = a['code'] == true
        ? mono.copyWith(
            fontSize: style.fontSize! * 0.9,
            wordSpacing: 0,
            background: pw.BoxDecoration(color: _codeTint),
          )
        : style;
    if (a['bold'] == true) s = _bold(s);
    final link = a['href'] != null;
    if (link) s = s.copyWith(color: _accent);
    final lines = <pw.TextDecoration>[
      if (link || a['underline'] == true) pw.TextDecoration.underline,
      if (a['strikethrough'] == true) pw.TextDecoration.lineThrough,
    ];
    return lines.isEmpty
        ? s
        : s.copyWith(decoration: pw.TextDecoration.combine(lines));
  }

  static final RegExp _syntax = RegExp(
    r'\[\[([^\]\n]+)\]\]|==([^=\n]+)==|%%[^%\n]+%%',
  );

  /// Diary inline syntax inside plain text: `[[wikilink]]` shows its alias in
  /// accent, `==mark==` gets a highlight, `%%comment%%` is dropped.
  Iterable<pw.InlineSpan> _marked(
    String text,
    pw.TextStyle style,
    String? href,
  ) sync* {
    pw.TextSpan span(String t, pw.TextStyle s) => pw.TextSpan(
      text: t,
      style: s,
      annotation: href == null ? null : pw.AnnotationUrl(href),
    );
    var pos = 0;
    for (final m in _syntax.allMatches(text)) {
      if (m.start > pos) yield span(text.substring(pos, m.start), style);
      if (m[1] != null) {
        yield span(_wikiLabel(m[1]!), style.copyWith(color: _accent));
      }
      if (m[2] != null) {
        yield span(
          m[2]!,
          style.copyWith(background: pw.BoxDecoration(color: _mark)),
        );
      }
      pos = m.end;
    }
    if (pos < text.length) yield span(text.substring(pos), style);
  }

  static String _wikiLabel(String raw) {
    final bar = raw.indexOf('|');
    return bar < 0
        ? raw.split('#').first.trim()
        : raw.substring(bar + 1).trim();
  }

  static const String _cjk =
      r'\u2E80-\u2FFF\u3040-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF';
  static final RegExp _word = RegExp(
    '[\uFF08\u300C\u300E\u3010\u300A\u201C\u2018]*[$_cjk][\uFF0C\u3002\u3001\uFF1B\uFF1A\uFF1F\uFF01\uFF09\u300D\u300F\u3011\u300B\u201D\u2019\u2026]*'
    '|\\s|[^\\s$_cjk]+',
  );

  /// Line-break opportunities: the pdf package only wraps at spaces, which
  /// never occur in Chinese. Every CJK character is its own word (keeping
  /// opening punctuation before it and closing punctuation after it attached);
  /// spaces are returned as words so their width survives `wordSpacing: 0`.
  static List<String> _splitLine(String line) => <String>[
    for (final m in _word.allMatches(line)) m[0]!.trim().isEmpty ? ' ' : m[0]!,
  ];

  // ---- layout helpers --------------------------------------------------------------------------------------------

  static pw.Widget _pad(pw.Widget child, {double top = 0, double bottom = 0}) =>
      pw.Padding(
        padding: pw.EdgeInsets.only(top: top, bottom: bottom),
        child: child,
      );

  /// Stretches a block to the full line width so its tint and bar span the page, not just the text.
  static pw.Widget _fullWidth(pw.Widget child) => pw.ConstrainedBox(
    constraints: const pw.BoxConstraints(minWidth: double.infinity),
    child: child,
  );
}

/// Text with a hanging marker (bullet, number, checkbox) in its left indent.
/// The marker is painted only with the first lines, not when the text
/// continues on a following page.
class _Marked extends pw.Padding {
  _Marked({
    required this.marker,
    required double indent,
    required pw.RichText text,
  }) : super(
         padding: pw.EdgeInsets.only(left: indent),
         child: text,
       );
  final pw.Widget marker;

  @override
  void layout(
    pw.Context context,
    pw.BoxConstraints constraints, {
    bool parentUsesSize = false,
  }) {
    super.layout(context, constraints, parentUsesSize: parentUsesSize);
    marker.layout(context, const pw.BoxConstraints());
  }

  @override
  void paint(pw.Context context) {
    super.paint(context);
    if ((saveContext() as pw.RichTextContext).spanStart > 0) return;
    final size = marker.box!.size;
    marker.box = PdfRect(box!.left, box!.top - size.y, size.x, size.y);
    marker.paint(context);
  }
}
