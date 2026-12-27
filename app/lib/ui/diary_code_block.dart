import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../theme.dart';
import 'code_highlight.dart';
import 'embed_edit_dialog.dart';
import 'mermaid_preview.dart';
import '../l10n.dart';

Future<void> _applyEdit(
  BuildContext context,
  af.EditorState editorState,
  af.Node node,
) async {
  final result = await showEmbedEditDialog(
    context,
    language: (node.attributes['language'] ?? '').toString(),
    text: node.delta?.toPlainText().replaceAll(RegExp(r'\n$'), '') ?? '',
  );
  if (result == null || !context.mounted) return;
  final transaction = editorState.transaction
    ..updateNode(node, {
      'language': result.language,
      'delta': (af.Delta()..insert(result.text)).toJson(),
    });
  await editorState.apply(transaction, withUpdateSelection: false);
}

/// Renders fenced `code` nodes as embedded blocks. Plain code nodes get an
/// editable card; `mermaid` nodes render read-only diagrams.
class DiaryCodeBlockComponentBuilder extends af.BlockComponentBuilder {
  DiaryCodeBlockComponentBuilder({super.configuration});

  @override
  af.BlockComponentWidget build(af.BlockComponentContext ctx) {
    final node = ctx.node;
    if ((node.attributes['language'] ?? '').toString().toLowerCase() ==
        'mermaid') {
      return DiaryDiagramBlockComponentWidget(
        node: node,
        key: node.key,
        configuration: configuration,
        showActions: showActions(node),
        actionBuilder: (context, state) => actionBuilder(ctx, state),
        actionTrailingBuilder: (context, state) =>
            actionTrailingBuilder(ctx, state),
      );
    }
    return DiaryCodeBlockComponentWidget(
      node: node,
      key: node.key,
      configuration: configuration,
      showActions: showActions(node),
      actionBuilder: (context, state) => actionBuilder(ctx, state),
      actionTrailingBuilder: (context, state) =>
          actionTrailingBuilder(ctx, state),
    );
  }

  @override
  af.BlockComponentValidate get validate => (node) => node.delta != null;
}

/// Card chrome shared by the code and diagram variants.
class _BlockHeader extends StatelessWidget {
  const _BlockHeader({required this.label, this.onEdit});

  final String label;

  /// Null in a read-only editor (export rendering): no edit affordance.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final od = context.od;
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 2),
      decoration: BoxDecoration(
        color: od.bgElevated,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        border: Border(bottom: BorderSide(color: od.borderSubtle)),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              fontFamilyFallback: kMonoFallback,
              color: od.textSecondary,
            ),
          ),
          const Spacer(),
          if (onEdit != null)
            Tooltip(
              message: S.editSeparately,
              child: IconButton(
                key: const Key('embed_edit_button'),
                icon: const Icon(Icons.edit_outlined, size: 16),
                visualDensity: VisualDensity.compact,
                color: od.textSecondary,
                onPressed: onEdit,
              ),
            ),
        ],
      ),
    );
  }
}

Widget _blockCard({
  required BuildContext context,
  required List<Widget> children,
}) {
  final od = context.od;
  return Container(
    margin: const EdgeInsets.symmetric(vertical: 4),
    decoration: BoxDecoration(
      color: od.bgElevated.withValues(alpha: 0.4),
      border: Border.all(color: od.borderSubtle),
      borderRadius: BorderRadius.circular(8),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    ),
  );
}

/// Editable embedded code block: syntax-highlighted rich text inside a card
/// with a language header and an edit button.
class DiaryCodeBlockComponentWidget extends af.BlockComponentStatefulWidget {
  const DiaryCodeBlockComponentWidget({
    super.key,
    required super.node,
    super.showActions,
    super.actionBuilder,
    super.actionTrailingBuilder,
    super.configuration = const af.BlockComponentConfiguration(),
  });

  @override
  State<DiaryCodeBlockComponentWidget> createState() =>
      _DiaryCodeBlockComponentWidgetState();
}

class _DiaryCodeBlockComponentWidgetState
    extends State<DiaryCodeBlockComponentWidget>
    with
        af.SelectableMixin,
        af.DefaultSelectableMixin,
        af.BlockComponentConfigurable,
        af.BlockComponentBackgroundColorMixin,
        af.NestedBlockComponentStatefulWidgetMixin,
        af.BlockComponentTextDirectionMixin,
        af.BlockComponentAlignMixin {
  @override
  final forwardKey = GlobalKey(debugLabel: 'diary_code_block');

  @override
  GlobalKey<State<StatefulWidget>> get containerKey => widget.node.key;

  @override
  GlobalKey<State<StatefulWidget>> blockComponentKey = GlobalKey(
    debugLabel: 'diary_code',
  );

  @override
  af.BlockComponentConfiguration get configuration => widget.configuration;

  @override
  af.Node get node => widget.node;

  String get _language => (node.attributes['language'] ?? '').toString();

  @override
  Widget buildComponent(
    BuildContext context, {
    bool withBackgroundColor = true,
  }) {
    final od = context.od;
    final textDirection = calculateTextDirection(
      layoutDirection: Directionality.maybeOf(context),
    );
    const mono = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: kMonoFallback,
      fontSize: 13,
      height: 1.5,
    );
    final highlighter = CodeHighlighter(
      keyword: od.accent,
      string: const Color(0xFF2F9E44),
      comment: od.textTertiary,
      number: od.danger,
    );
    final lang = _language.isEmpty ? 'plain' : _language;

    Widget child = _blockCard(
      context: context,
      children: [
        _BlockHeader(
          label: lang,
          onEdit: editorState.editable ? () => _applyEdit(context, editorState, node) : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
          child: af.AppFlowyRichText(
            key: forwardKey,
            delegate: this,
            node: widget.node,
            editorState: editorState,
            textAlign: alignment?.toTextAlign ?? textAlign,
            textSpanDecorator: (span) =>
                highlighter.highlight(span.toPlainText(), lang, mono),
            textDirection: textDirection,
            cursorColor: editorState.editorStyle.cursorColor,
            selectionColor: editorState.editorStyle.selectionColor,
            cursorWidth: editorState.editorStyle.cursorWidth,
          ),
        ),
      ],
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

    return Container(key: blockComponentKey, child: child);
  }
}

/// Read-only diagram block for `mermaid` nodes: renders the parsed diagram
/// inside the card; the source is only editable through the modal editor.
class DiaryDiagramBlockComponentWidget extends af.BlockComponentStatefulWidget {
  const DiaryDiagramBlockComponentWidget({
    super.key,
    required super.node,
    super.showActions,
    super.actionBuilder,
    super.actionTrailingBuilder,
    super.configuration = const af.BlockComponentConfiguration(),
  });

  @override
  State<DiaryDiagramBlockComponentWidget> createState() =>
      _DiaryDiagramBlockComponentWidgetState();
}

class _DiaryDiagramBlockComponentWidgetState
    extends State<DiaryDiagramBlockComponentWidget>
    with af.SelectableMixin, af.BlockComponentConfigurable {
  @override
  af.BlockComponentConfiguration get configuration => widget.configuration;

  @override
  af.Node get node => widget.node;

  late final editorState = Provider.of<af.EditorState>(
    context,
    listen: false,
  );

  String get _source =>
      node.delta?.toPlainText().replaceAll(RegExp(r'\n$'), '') ?? '';

  @override
  Widget build(BuildContext context) {
    final od = context.od;
    Widget child = _blockCard(
      context: context,
      children: [
        _BlockHeader(
          label: 'mermaid',
          onEdit: editorState.editable ? () => _applyEdit(context, editorState, node) : null,
        ),
        GestureDetector(
          onDoubleTap: editorState.editable ? () => _applyEdit(context, editorState, node) : null,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MermaidPreview(source: _source),
                if (editorState.editable) ...[
                  const SizedBox(height: 4),
                  Text(
                    S.doubleClickEdit,
                    style: TextStyle(fontSize: 11, color: od.textTertiary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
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

    return Padding(padding: padding, child: child);
  }

  RenderBox? get _renderBox => context.findRenderObject() as RenderBox?;

  @override
  af.Position start() => af.Position(path: widget.node.path, offset: 0);

  @override
  af.Position end() => af.Position(path: widget.node.path, offset: 1);

  @override
  af.Position getPositionInOffset(Offset start) => end();

  @override
  bool get shouldCursorBlink => false;

  @override
  af.CursorStyle get cursorStyle => af.CursorStyle.cover;

  @override
  Rect getBlockRect({bool shiftWithBaseOffset = false}) =>
      _renderBox == null ? Rect.zero : Offset.zero & _renderBox!.size;

  @override
  Rect? getCursorRectInPosition(
    af.Position position, {
    bool shiftWithBaseOffset = false,
  }) =>
      null;

  @override
  List<Rect> getRectsInSelection(
    af.Selection selection, {
    bool shiftWithBaseOffset = false,
  }) =>
      _renderBox == null ? [] : [Offset.zero & _renderBox!.size];

  @override
  af.Selection getSelectionInRange(Offset start, Offset end) =>
      af.Selection.single(
        path: widget.node.path,
        startOffset: 0,
        endOffset: 1,
      );

  @override
  Offset localToGlobal(
    Offset offset, {
    bool shiftWithBaseOffset = false,
  }) =>
      _renderBox?.localToGlobal(offset) ?? offset;
}
