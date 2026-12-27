import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';

/// Paragraph block identical to the stock component except the rich text is
/// decorated for diary inline syntax: `[[wikilink]]` in accent color,
/// `==highlight==` with a marked background, and `%%comments%%` collapsed
/// to nothing. The delta text itself is unchanged (markers stay editable).
class DiaryParagraphBlockComponentBuilder extends af.BlockComponentBuilder {
  DiaryParagraphBlockComponentBuilder({super.configuration, this.showPlaceholder});

  final af.ShowPlaceholder? showPlaceholder;

  @override
  af.BlockComponentWidget build(af.BlockComponentContext ctx) {
    final node = ctx.node;
    return DiaryParagraphBlockComponentWidget(
      node: node,
      key: node.key,
      configuration: configuration,
      showActions: showActions(node),
      showPlaceholder: showPlaceholder,
      actionBuilder: (context, state) => actionBuilder(ctx, state),
      actionTrailingBuilder: (context, state) => actionTrailingBuilder(ctx, state),
    );
  }

  @override
  af.BlockComponentValidate get validate => (node) => node.delta != null;
}

class DiaryParagraphBlockComponentWidget extends af.BlockComponentStatefulWidget {
  const DiaryParagraphBlockComponentWidget({
    super.key,
    required super.node,
    super.showActions,
    super.actionBuilder,
    super.actionTrailingBuilder,
    super.configuration = const af.BlockComponentConfiguration(),
    this.showPlaceholder,
  });

  final af.ShowPlaceholder? showPlaceholder;

  @override
  State<DiaryParagraphBlockComponentWidget> createState() => _DiaryParagraphBlockComponentWidgetState();
}

class _DiaryParagraphBlockComponentWidgetState extends State<DiaryParagraphBlockComponentWidget>
    with
        af.SelectableMixin,
        af.DefaultSelectableMixin,
        af.BlockComponentConfigurable,
        af.BlockComponentBackgroundColorMixin,
        af.NestedBlockComponentStatefulWidgetMixin,
        af.BlockComponentTextDirectionMixin,
        af.BlockComponentAlignMixin {
  @override
  final forwardKey = GlobalKey(debugLabel: 'diary_paragraph');

  @override
  GlobalKey<State<StatefulWidget>> get containerKey => widget.node.key;

  @override
  GlobalKey<State<StatefulWidget>> blockComponentKey = GlobalKey(debugLabel: af.ParagraphBlockKeys.type);

  @override
  af.BlockComponentConfiguration get configuration => widget.configuration;

  @override
  af.Node get node => widget.node;

  bool _showPlaceholder = false;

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

  void _onSelectionChange() {
    final selection = editorState.selection;
    if (widget.showPlaceholder != null) {
      final show = widget.showPlaceholder!(editorState, node);
      if (show != _showPlaceholder) setState(() => _showPlaceholder = show);
    } else {
      final show = selection != null && (selection.isSingle && selection.start.path.equals(node.path));
      if (show != _showPlaceholder) setState(() => _showPlaceholder = show);
    }
  }

  static const _hidden = TextStyle(fontSize: 0.01, height: 0.01, color: Colors.transparent);

  static final _inlineRe = RegExp(r'\[\[[^\]\n]+\]\]|==[^=\n]+==|%%[^%\n]+%%');

  /// Splits [span]'s children on inline syntax: `[[...]]` accent, `==...==`
  /// marked background, `%%...%%` hidden. Children keep their own styles.
  TextSpan _decorate(TextSpan span, Color accent, Color highlightBg) {
    final children = span.children;
    if (children == null || children.isEmpty) return span;
    final out = <InlineSpan>[];
    for (final child in children) {
      final text = child.toPlainText();
      var cur = 0;
      for (final m in _inlineRe.allMatches(text)) {
        if (m.start > cur) out.add(_slice(child, text, cur, m.start, null));
        final String kind = text.startsWith('[[', m.start) ? 'link' : (text.startsWith('==', m.start) ? 'mark' : 'hide');
        out.add(_slice(child, text, m.start, m.end, kind));
        cur = m.end;
      }
      if (cur < text.length) out.add(_slice(child, text, cur, text.length, null));
    }
    return TextSpan(style: span.style, children: out);
  }

  InlineSpan _slice(InlineSpan child, String text, int a, int b, String? kind) {
    final TextStyle? base = child is TextSpan ? child.style : null;
    final TextStyle? style = switch (kind) {
      'link' => (base ?? const TextStyle()).merge(TextStyle(color: _accent)),
      'mark' => (base ?? const TextStyle()).merge(TextStyle(backgroundColor: _highlightBg)),
      'hide' => _hidden,
      _ => base,
    };
    return TextSpan(text: text.substring(a, b), style: style);
  }

  Color get _accent => editorState.editorStyle.cursorColor;
  Color get _highlightBg => _accent.withValues(alpha: 0.22);

  @override
  Widget buildComponent(BuildContext context, {bool withBackgroundColor = true}) {
    final textDirection = calculateTextDirection(layoutDirection: Directionality.maybeOf(context));

    Widget child = Container(
      width: double.infinity,
      alignment: alignment,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        textDirection: textDirection,
        children: [
          af.AppFlowyRichText(
            key: forwardKey,
            delegate: this,
            node: widget.node,
            editorState: editorState,
            textAlign: alignment?.toTextAlign ?? textAlign,
            placeholderText: _showPlaceholder ? placeholderText : ' ',
            textSpanDecorator: (textSpan) => _decorate(
              textSpan.updateTextStyle(textStyleWithTextSpan(textSpan: textSpan)),
              _accent,
              _highlightBg,
            ),
            placeholderTextSpanDecorator: (textSpan) =>
                textSpan.updateTextStyle(placeholderTextStyleWithTextSpan(textSpan: textSpan)),
            textDirection: textDirection,
            cursorColor: editorState.editorStyle.cursorColor,
            selectionColor: editorState.editorStyle.selectionColor,
            cursorWidth: editorState.editorStyle.cursorWidth,
          ),
        ],
      ),
    );

    child = Container(
      key: blockComponentKey,
      decoration: withBackgroundColor ? decoration : null,
      padding: padding,
      child: child,
    );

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
