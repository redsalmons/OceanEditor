import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';

import 'callout_style.dart';

/// Quote block dispatcher: `> [!type]` callouts render as styled cards,
/// everything else falls back to the stock quote component.
class DiaryQuoteBlockComponentBuilder extends af.BlockComponentBuilder {
  DiaryQuoteBlockComponentBuilder({super.configuration});

  @override
  af.BlockComponentWidget build(af.BlockComponentContext ctx) {
    final node = ctx.node;
    final first =
        node.delta?.toPlainText().split('\n').first ?? '';
    // The stock quote component cannot render nested children, so any
    // quote carrying child blocks goes through the custom widget too.
    if (calloutMarkerRe.hasMatch(first) || node.children.isNotEmpty) {
      return DiaryCalloutBlockComponentWidget(
        node: node,
        key: node.key,
        configuration: configuration,
        showActions: showActions(node),
        actionBuilder: (context, state) => actionBuilder(ctx, state),
        actionTrailingBuilder: (context, state) =>
            actionTrailingBuilder(ctx, state),
      );
    }
    return af.QuoteBlockComponentBuilder(configuration: configuration)
        .build(ctx);
  }

  @override
  af.BlockComponentValidate get validate => (node) => node.delta != null;
}

class DiaryCalloutBlockComponentWidget extends af.BlockComponentStatefulWidget {
  const DiaryCalloutBlockComponentWidget({
    super.key,
    required super.node,
    super.showActions,
    super.actionBuilder,
    super.actionTrailingBuilder,
    super.configuration = const af.BlockComponentConfiguration(),
  });

  @override
  State<DiaryCalloutBlockComponentWidget> createState() =>
      _DiaryCalloutBlockComponentWidgetState();
}

class _DiaryCalloutBlockComponentWidgetState
    extends State<DiaryCalloutBlockComponentWidget>
    with
        af.SelectableMixin,
        af.DefaultSelectableMixin,
        af.BlockComponentConfigurable,
        af.BlockComponentBackgroundColorMixin,
        af.NestedBlockComponentStatefulWidgetMixin,
        af.BlockComponentTextDirectionMixin,
        af.BlockComponentAlignMixin {
  @override
  final forwardKey = GlobalKey(debugLabel: 'diary_callout_block');

  @override
  GlobalKey<State<StatefulWidget>> get containerKey => widget.node.key;

  @override
  GlobalKey<State<StatefulWidget>> blockComponentKey = GlobalKey(
    debugLabel: 'diary_callout',
  );

  @override
  af.BlockComponentConfiguration get configuration => widget.configuration;

  @override
  af.Node get node => widget.node;

  bool _caretInside = false;

  @override
  void initState() {
    super.initState();
    editorState.selectionNotifier.addListener(_onSelectionChange);
    _onSelectionChange();
  }

  @override
  void dispose() {
    editorState.selectionNotifier.removeListener(_onSelectionChange);
    super.dispose();
  }

  bool _insideBlock(List<int> path) =>
      path.length >= node.path.length &&
      _samePath(path.sublist(0, node.path.length), node.path);

  static bool _samePath(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _onSelectionChange() {
    final sel = editorState.selection;
    final inside = sel != null &&
        (_insideBlock(sel.start.path) || _insideBlock(sel.end.path));
    if (inside != _caretInside) {
      setState(() => _caretInside = inside);
    }
  }

  String get _text => node.delta?.toPlainText() ?? '';

  RegExpMatch? get _marker =>
      calloutMarkerRe.firstMatch(_text.split('\n').first);

  String get _fold => _marker?.group(2) ?? '';

  /// Tapping the title row places the caret on the marker line's title
  /// text so it can be edited (and Enter then jumps into the body).
  Future<void> _focusTitle() async {
    final text = _text;
    final close = text.indexOf(']');
    var offset = close < 0 ? text.length : close + 1;
    if (offset < text.length && text[offset] == ' ') offset++;
    editorState.selection = af.Selection.collapsed(
      af.Position(path: node.path, offset: offset),
    );
    editorState.service.keyboardService?.enable();
  }

  Future<void> _toggleFold() async {
    final close = _text.indexOf(']');
    if (close < 0) return;
    final foldIdx = close + 1;
    final hasFold = foldIdx < _text.length &&
        (_text[foldIdx] == '-' || _text[foldIdx] == '+');
    final collapse = _fold != '-';
    final transaction = editorState.transaction;
    if (hasFold) {
      transaction.deleteText(node, foldIdx, 1);
    }
    if (collapse) {
      transaction.insertText(node, foldIdx, '-');
    }
    await editorState.apply(transaction, withUpdateSelection: false);
  }

  static const _hidden = TextStyle(
    fontSize: 0.01,
    height: 0.01,
    color: Colors.transparent,
  );

  /// Rebuilds the rich-text span, shrinking [hidden] char ranges so the
  /// marker line (and body when collapsed) occupies no space while staying
  /// editable.
  TextSpan _decorate(TextSpan span, List<(int, int)> hidden) {
    final out = <InlineSpan>[];
    var pos = 0;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final text = child.toPlainText();
      final end = pos + text.length;
      var cur = pos;
      for (final h in hidden) {
        if (h.$2 <= cur || h.$1 >= end) continue;
        if (h.$1 > cur) {
          out.add(_slice(child, text, cur - pos, h.$1 - pos, false));
        }
        out.add(
          _slice(
            child,
            text,
            math.max(cur, h.$1) - pos,
            math.min(end, h.$2) - pos,
            true,
          ),
        );
        cur = math.min(end, math.max(cur, h.$2));
      }
      if (cur < end) {
        out.add(_slice(child, text, cur - pos, end - pos, false));
      }
      pos = end;
    }
    return TextSpan(style: span.style, children: out);
  }

  InlineSpan _slice(
    InlineSpan child,
    String text,
    int a,
    int b,
    bool hide,
  ) =>
      TextSpan(
        text: text.substring(a, b),
        style: hide
            ? _hidden
            : (child is TextSpan ? child.style : null),
      );

  // The stock NestedBlockComponentStatefulWidgetMixin would place children
  // below the component; render them inside the card/quote container
  // instead.
  @override
  Widget buildComponentWithChildren(BuildContext context) =>
      buildComponent(context, withBackgroundColor: true);

  @override
  Widget buildComponent(
    BuildContext context, {
    bool withBackgroundColor = true,
  }) {
    final textDirection = calculateTextDirection(
      layoutDirection: Directionality.maybeOf(context),
    );
    final marker = _marker;
    final type = marker?.group(1) ?? 'note';
    final title = (marker?.group(3) ?? '').trim();
    final (color, icon) = calloutStyle(type);
    final label = title.isNotEmpty
        ? title
        : type[0].toUpperCase() + type.substring(1);
    final text = _text;
    final firstLineEnd = text.indexOf('\n');
    final deltaHasBody =
        firstLineEnd >= 0 && text.length > firstLineEnd + 1;
    final hasBody = deltaHasBody || node.children.isNotEmpty;
    final collapsed = marker != null && _fold == '-' && !_caretInside;

    final hidden = <(int, int)>[
      if (!_caretInside && marker != null)
        (0, firstLineEnd < 0 ? text.length : firstLineEnd + 1),
      if (collapsed && deltaHasBody) (firstLineEnd + 1, text.length),
    ];

    Widget child = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: marker != null
            ? color.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: marker != null
                ? color
                : editorState.editorStyle.selectionColor,
            width: 3,
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10, 4, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (marker != null)
            Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: InkWell(
                    onTap: _focusTitle,
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                  ),
                ),
                if (hasBody)
                  InkWell(
                    onTap: _toggleFold,
                    child: Icon(
                      collapsed
                          ? Icons.keyboard_arrow_right
                          : Icons.keyboard_arrow_down,
                      size: 18,
                      color: color.withValues(alpha: 0.7),
                    ),
                  ),
              ],
            ),
          af.AppFlowyRichText(
            key: forwardKey,
            delegate: this,
            node: widget.node,
            editorState: editorState,
            textAlign: alignment?.toTextAlign ?? textAlign,
            textSpanDecorator: (span) => _decorate(span, hidden),
            textDirection: textDirection,
            cursorColor: editorState.editorStyle.cursorColor,
            selectionColor: editorState.editorStyle.selectionColor,
            cursorWidth: editorState.editorStyle.cursorWidth,
          ),
          if (!collapsed)
            ...editorState.renderer.buildList(context, node.children),
        ],
      ),
    );

    child = Padding(key: blockComponentKey, padding: padding, child: child);

    child = af.BlockSelectionContainer(
      node: node,
      delegate: this,
      listenable: editorState.selectionNotifier,
      remoteSelection: editorState.remoteSelections,
      blockColor: editorState.editorStyle.selectionColor,
      supportTypes: const [af.BlockSelectionType.block],
      child: child,
    );

    if (widget.showActions && widget.actionBuilder != null) {
      child = af.BlockComponentActionWrapper(
        node: node,
        actionBuilder: widget.actionBuilder!,
        actionTrailingBuilder: widget.actionTrailingBuilder,
        child: child,
      );
    }

    return child;
  }
}
