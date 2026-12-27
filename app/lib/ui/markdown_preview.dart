import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import 'callout_style.dart';
import '../l10n.dart';

/// Read-only rendered view of the note body (Markdown superset).
/// Storage stays plain text; this is purely a render layer.
class MarkdownPreview extends StatelessWidget {
  const MarkdownPreview({super.key, required this.markdown, this.onWikiLink});
  final String markdown;

  /// Called when a [[wikilink]] is tapped; receives the raw target (alias/anchor stripped).
  final void Function(String target)? onWikiLink;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final List<Widget> children = <Widget>[];
    for (final _Block b in _parse(markdown)) {
      children.add(_renderBlock(b, od));
    }
    if (children.isEmpty) {
      return Text(S.emptyMark, style: TextStyle(color: od.textTertiary, fontStyle: FontStyle.italic));
    }
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }

  Widget _renderBlock(_Block b, OdTokens od) {
    switch (b) {
      case _Heading(:final level, :final text):
        final double size = switch (level) { 1 => 26.0, 2 => 22.0, 3 => 19.0, _ => 17.0 };
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text.rich(_spans(text, od), style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, height: 1.35, color: od.textPrimary)),
        );
      case _CodeBlock(:final lang, :final code):
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: od.bgElevated, borderRadius: BorderRadius.circular(8), border: Border.all(color: od.borderSubtle)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            if (lang.isNotEmpty) Text(lang, style: TextStyle(fontSize: 11, color: od.textTertiary, fontFamilyFallback: kMonoFallback)),
            const SizedBox(height: 4),
            SelectableText(code, style: TextStyle(fontSize: 13, height: 1.5, color: od.textPrimary, fontFamilyFallback: kMonoFallback)),
          ]),
        );
      case _Quote(:final lines, :final callout):
        if (callout != null) {
          return _Callout(
            type: callout.type,
            body: callout.body,
            od: od,
            fold: callout.fold,
            title: callout.title,
          );
        }
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(border: Border(left: BorderSide(color: od.borderSubtle, width: 3))),
          child: Text.rich(_spans(lines.join('\n'), od), style: TextStyle(fontSize: 15, height: 1.6, color: od.textSecondary)),
        );
      case _ListBlock(:final items):
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            for (int i = 0; i < items.length; i++) _listItem(items[i], i, od),
          ]),
        );
      case _TableBlock(:final header, :final rows):
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(border: Border.all(color: od.borderSubtle), borderRadius: BorderRadius.circular(8)),
          child: Column(children: <Widget>[
            _tableRow(header, od, header: true),
            Divider(height: 1, color: od.borderSubtle),
            for (final List<String> r in rows) _tableRow(r, od),
          ]),
        );
      case _Hr():
        return Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Divider(color: od.borderSubtle));
      case _Paragraph(:final text):
        return Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Text.rich(_spans(text, od), style: TextStyle(fontSize: 16, height: 1.68, color: od.textPrimary)),
        );
    }
  }

  Widget _listItem(_Item it, int index, OdTokens od) {
    final Widget marker = it.ordered
        ? Text('${index + 1}.', style: TextStyle(fontSize: 15, color: od.textSecondary))
        : Icon(it.taskDone == true ? Icons.check_box : it.taskDone == false ? Icons.check_box_outline_blank : Icons.circle, size: it.taskDone == null ? 6 : 18, color: it.taskDone == true ? od.accent : od.textTertiary);
    return Padding(
      padding: EdgeInsets.only(left: it.depth * 20.0, top: 2, bottom: 2),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        SizedBox(width: it.ordered ? 26 : 24, child: Center(child: marker)),
        Expanded(
          child: Text.rich(
            _spans(it.text, od, strike: it.taskDone == true),
            style: TextStyle(fontSize: 16, height: 1.6, color: it.taskDone == true ? od.textTertiary : od.textPrimary),
          ),
        ),
      ]),
    );
  }

  Widget _tableRow(List<String> cells, OdTokens od, {bool header = false}) {
    return IntrinsicHeight(
      child: Row(children: <Widget>[
        for (final String cell in cells)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Text.rich(_spans(cell, od), style: TextStyle(fontSize: 14, height: 1.4, fontWeight: header ? FontWeight.w600 : FontWeight.normal, color: od.textPrimary)),
            ),
          ),
      ]),
    );
  }

  // ---- inline spans ---------------------------------------------------------------------------------------------
  static final RegExp _inline = RegExp(
    r'(`[^`\n]+`)|(\*\*[^*\n]+\*\*)|(__[^_\n]+__)|(\*[^*\n]+\*)|(_[^_\n]+_)|(~~[^~\n]+~~)|(==[^=\n]+==)|(%%[^%\n]+%%)|(\[\[[^\]\n]+\]\])|(!\[[^\]\n]*\]\([^)\n]*\))|(\[[^\]\n]*\]\([^)\n]*\))',
  );

  TextSpan _spans(String text, OdTokens od, {bool strike = false}) {
    final List<TextSpan> out = <TextSpan>[];
    int pos = 0;
    for (final RegExpMatch m in _inline.allMatches(text)) {
      if (m.start > pos) out.add(TextSpan(text: text.substring(pos, m.start)));
      final String t = m.group(0)!;
      if (m.group(9) != null) {
        // [[wikilink]]
        final String raw = t.substring(2, t.length - 2);
        final int bar = raw.indexOf('|');
        final String target = (bar < 0 ? raw : raw.substring(0, bar)).split('#').first.trim();
        final String alias = bar < 0 ? '' : raw.substring(bar + 1).trim();
        final String label = alias.isNotEmpty ? alias : (target.isEmpty ? raw : target);
        out.add(TextSpan(
          text: label,
          style: TextStyle(color: od.accent, decoration: TextDecoration.underline, decorationColor: od.accent.withValues(alpha: 0.4)),
          recognizer: TapGestureRecognizer()..onTap = () => onWikiLink?.call(target),
        ));
      } else if (m.group(10) != null) {
        // ![alt](url) or ![[embed]] — muted placeholder for now
        final String label = t.startsWith('![[') ? t.substring(3, t.indexOf(']]')) : t.substring(2).split(']').first;
        out.add(TextSpan(text: '🖼 $label', style: TextStyle(color: od.textTertiary, fontStyle: FontStyle.italic)));
      } else if (m.group(11) != null) {
        // [text](url)
        final int lp = t.indexOf('](');
        out.add(TextSpan(
          text: t.substring(1, lp),
          style: TextStyle(color: od.accent, decoration: TextDecoration.underline),
          recognizer: TapGestureRecognizer()..onTap = () {},
        ));
      } else {
        final String body;
        final TextStyle? style;
        if (m.group(1) != null) {
          body = t.substring(1, t.length - 1);
          style = TextStyle(fontFamilyFallback: kMonoFallback, fontSize: 13.5, backgroundColor: od.bgActive);
        } else if (m.group(2) != null || m.group(3) != null) {
          body = t.substring(2, t.length - 2);
          style = const TextStyle(fontWeight: FontWeight.w700);
        } else if (m.group(4) != null || m.group(5) != null) {
          body = t.substring(1, t.length - 1);
          style = const TextStyle(fontStyle: FontStyle.italic);
        } else if (m.group(6) != null) {
          body = t.substring(2, t.length - 2);
          style = TextStyle(decoration: TextDecoration.lineThrough, color: od.textTertiary);
        } else if (m.group(7) != null) {
          body = t.substring(2, t.length - 2);
          style = TextStyle(backgroundColor: od.accent.withValues(alpha: 0.18));
        } else {
          // %%comment%% — invisible
          pos = m.end;
          continue;
        }
        out.add(TextSpan(text: body, style: style));
      }
      pos = m.end;
    }
    if (pos < text.length) out.add(TextSpan(text: text.substring(pos)));
    if (strike) {
      return TextSpan(children: out.map((TextSpan s) => TextSpan(text: s.text, style: (s.style ?? const TextStyle()).copyWith(decoration: TextDecoration.lineThrough, color: od.textTertiary), recognizer: s.recognizer)).toList());
    }
    return TextSpan(children: out.isEmpty ? <TextSpan>[TextSpan(text: '')] : out);
  }

  // ---- block parsing -------------------------------------------------------------------------------------------
  static List<_Block> _parse(String md) {
    final List<String> lines = md.replaceAll('\r\n', '\n').split('\n');
    final List<_Block> out = <_Block>[];
    bool inCode = false;
    final StringBuffer code = StringBuffer();
    String codeLang = '';
    final List<String> para = <String>[];
    void flushPara() {
      if (para.isNotEmpty) {
        out.add(_Paragraph(para.join('\n').trim()));
        para.clear();
      }
    }

    // Skip leading frontmatter.
    int start = 0;
    if (lines.isNotEmpty && lines[0].trim() == '---') {
      for (int i = 1; i < lines.length; i++) {
        if (lines[i].trim() == '---') {
          start = i + 1;
          break;
        }
      }
    }

    int i = start;
    while (i < lines.length) {
      final String line = lines[i];
      final String t = line.trim();
      if (inCode) {
        if (t.startsWith('```')) {
          out.add(_CodeBlock(codeLang, code.toString().trimRight()));
          code.clear();
          codeLang = '';
          inCode = false;
        } else {
          code.writeln(line);
        }
        i++;
        continue;
      }
      if (t.isEmpty) {
        flushPara();
        i++;
        continue;
      }
      if (t.startsWith('```')) {
        flushPara();
        inCode = true;
        codeLang = t.length > 3 ? t.substring(3).trim() : '';
        i++;
        continue;
      }
      final RegExpMatch? h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(t);
      if (h != null) {
        flushPara();
        out.add(_Heading(h.group(1)!.length, h.group(2)!));
        i++;
        continue;
      }
      if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(t)) {
        flushPara();
        out.add(const _Hr());
        i++;
        continue;
      }
      if (t.startsWith('>')) {
        flushPara();
        final List<String> q = <String>[];
        while (i < lines.length && lines[i].trimLeft().startsWith('>')) {
          q.add(lines[i].trimLeft().substring(1).trimLeft());
          i++;
        }
        _CalloutInfo? callout;
        if (q.isNotEmpty) {
          final RegExpMatch? cm = calloutMarkerRe.firstMatch(q[0]);
          if (cm != null) {
            callout = _CalloutInfo(
              cm.group(1)!,
              q.sublist(1).join('\n').trim(),
              fold: cm.group(2) ?? '',
              title: cm.group(3)!.trim(),
            );
          }
        }
        out.add(_Quote(q, callout));
        continue;
      }
      if (_isTableStart(lines, i)) {
        flushPara();
        final List<String> header = _splitRow(lines[i]);
        i += 2; // skip separator
        final List<List<String>> rows = <List<String>>[];
        while (i < lines.length && lines[i].trim().contains('|')) {
          rows.add(_splitRow(lines[i]));
          i++;
        }
        out.add(_TableBlock(header, rows));
        continue;
      }
      final RegExpMatch? li = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (li != null) {
        flushPara();
        final List<_Item> items = <_Item>[];
        final bool ordered = RegExp(r'^\d').hasMatch(li.group(2)!);
        while (i < lines.length) {
          final RegExpMatch? m = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(lines[i]);
          if (m == null) break;
          String text = m.group(3)!;
          bool? done;
          final RegExpMatch? task = RegExp(r'^\[([ xX])\]\s+(.*)$').firstMatch(text);
          if (task != null) {
            done = task.group(1) != ' ';
            text = task.group(2)!;
          }
          items.add(_Item(text, (m.group(1)!.length / 2).floor().clamp(0, 6), ordered, done));
          i++;
        }
        out.add(_ListBlock(items));
        continue;
      }
      para.add(line);
      i++;
    }
    flushPara();
    return out;
  }

  static bool _isTableStart(List<String> lines, int i) {
    if (i + 1 >= lines.length) return false;
    if (!lines[i].contains('|')) return false;
    return RegExp(r'^\s*\|?[\s:|-]+\|?\s*$').hasMatch(lines[i + 1]) && lines[i + 1].contains('-');
  }

  static List<String> _splitRow(String line) =>
      line.trim().replaceFirst(RegExp(r'^\|'), '').replaceFirst(RegExp(r'\|$'), '').split('|').map((String s) => s.trim()).toList();
}

class _Callout extends StatefulWidget {
  const _Callout({
    required this.type,
    required this.body,
    required this.od,
    this.fold = '',
    this.title = '',
  });
  final String type, body, fold, title;
  final OdTokens od;

  @override
  State<_Callout> createState() => _CalloutState();
}

class _CalloutState extends State<_Callout> {
  late bool _expanded = widget.fold != '-';

  @override
  Widget build(BuildContext context) {
    final od = widget.od;
    final (color, icon) = calloutStyle(widget.type);
    final label = widget.title.isNotEmpty
        ? widget.title
        : widget.type[0].toUpperCase() + widget.type.substring(1);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: color),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                  ),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right,
                    size: 18,
                    color: color.withValues(alpha: 0.7),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded && widget.body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Text(
                widget.body,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.55,
                  color: od.textPrimary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

sealed class _Block {
  const _Block();
}
class _Heading extends _Block { _Heading(this.level, this.text); final int level; final String text; }
class _CodeBlock extends _Block { _CodeBlock(this.lang, this.code); final String lang, code; }
class _Quote extends _Block { _Quote(this.lines, this.callout); final List<String> lines; final _CalloutInfo? callout; }
class _ListBlock extends _Block { _ListBlock(this.items); final List<_Item> items; }
class _TableBlock extends _Block { _TableBlock(this.header, this.rows); final List<String> header; final List<List<String>> rows; }
class _Hr extends _Block { const _Hr(); }
class _Paragraph extends _Block { _Paragraph(this.text); final String text; }

class _Item {
  _Item(this.text, this.depth, this.ordered, this.taskDone);
  final String text;
  final int depth;
  final bool ordered;
  final bool? taskDone;
}

class _CalloutInfo {
  _CalloutInfo(this.type, this.body, {this.fold = '', this.title = ''});
  final String type, body, fold, title;
}
