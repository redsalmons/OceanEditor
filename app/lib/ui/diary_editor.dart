import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';

import '../l10n.dart';
import '../theme.dart';
import 'callout_style.dart';
import 'diary_callout_block.dart';
import 'diary_code_block.dart';
import 'diary_document.dart';
import 'diary_paragraph_block.dart';
import 'embed_edit_dialog.dart';

/// The editor's block component map, shared by the read-only export view so a
/// rendered page matches the editor. [showPlaceholder] decides which empty
/// paragraph shows the hint (export passes `(_, _) => false`).
Map<String, af.BlockComponentBuilder> diaryBlockBuilders(
  af.ShowPlaceholder showPlaceholder,
) => <String, af.BlockComponentBuilder>{
  ...af.standardBlockComponentBuilderMap,
  af.ParagraphBlockKeys.type: DiaryParagraphBlockComponentBuilder(
    showPlaceholder: showPlaceholder,
    configuration: af.BlockComponentConfiguration(
      placeholderText: (_) => S.startTyping,
    ),
  ),
  'code': DiaryCodeBlockComponentBuilder(),
  af.QuoteBlockKeys.type: DiaryQuoteBlockComponentBuilder(),
};

/// Body text style: platform UI font plus explicit CJK fallback.
af.TextStyleConfiguration diaryTextStyle(BuildContext context) =>
    af.TextStyleConfiguration(
      text: TextStyle(
        fontFamily: Theme.of(context).textTheme.bodyLarge?.fontFamily,
        fontFamilyFallback: kFontFallback,
        fontSize: 16,
        color: context.od.textPrimary,
        height: 1.68,
      ),
    );

class DiaryEditor extends StatefulWidget {
  const DiaryEditor({
    super.key,
    required this.body,
    required this.onChanged,
    required this.readOnly,
    required this.focusNode,
    this.documentBuilder,
  });
  final String body;
  final ValueChanged<String> onChanged;
  final bool readOnly;
  final FocusNode focusNode;
  final Widget Function(Widget body)? documentBuilder;

  @override
  State<DiaryEditor> createState() => _DiaryEditorState();
}

class _DiaryEditorState extends State<DiaryEditor> {
  late af.EditorState editor;
  late String lastBody;
  late StreamSubscription<af.EditorTransactionValue> subscription;
  final source = TextEditingController();
  bool sourceMode = false;
  bool toolsCollapsed = false;
  af.Selection? lastSelection;
  VoidCallback? selectionListener;

  void load(String body) {
    lastBody = body;
    final bridge = DiaryDocument(lastBody);
    editor = af.EditorState(document: bridge.document);
    selectionListener = () {
      final current = editor.selection;
      if (current != null) lastSelection = current;
    };
    editor.selectionNotifier.addListener(selectionListener!);
    subscription = editor.transactionStream.listen((event) {
      if (event.$1 != af.TransactionTime.after ||
          widget.readOnly ||
          sourceMode ||
          event.$2.operations.isEmpty) {
        return;
      }
      final last = editor.document.root.children.lastOrNull;
      const tailTypes = {'code', 'quote'};
      if (last != null && tailTypes.contains(last.type)) {
        // Re-applying inside the 'after' event is illegal; defer it.
        unawaited(
          Future.microtask(() {
            final tail = editor.document.root.children.lastOrNull;
            if (tail == null || !tailTypes.contains(tail.type)) return;
            editor.apply(
              editor.transaction
                ..insertNode(tail.path.next, af.paragraphNode()),
              withUpdateSelection: false,
            );
          }),
        );
      }
      final next = bridge.markdown();
      if (next == lastBody) return;
      lastBody = next;
      widget.onChanged(next);
    });
  }

  @override
  void initState() {
    super.initState();
    load(widget.body);
    widget.focusNode.addListener(placeCaretOnFocus);
  }

  /// Focus handed over programmatically (e.g. Enter in the note title)
  /// carries no caret; drop one at the last spot or the body start.
  void placeCaretOnFocus() {
    if (!widget.focusNode.hasFocus || sourceMode || widget.readOnly) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || sourceMode || editor.selection != null) return;
      final last = lastSelection;
      editor.selection =
          last != null && editor.getNodeAtPath(last.end.path) != null
          ? last
          : af.Selection.collapsed(af.Position(path: [0]));
    });
  }

  @override
  void didUpdateWidget(DiaryEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.body == lastBody) return;
    if (sourceMode) {
      lastBody = widget.body;
      source.text = lastBody;
      return;
    }
    replaceRich(widget.body);
  }

  void replaceRich(String body) {
    subscription.cancel();
    final previous = editor;
    previous.selectionNotifier.removeListener(selectionListener!);
    load(body);
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  void toggleMode() {
    setState(() {
      if (sourceMode) {
        replaceRich(source.text);
      } else {
        source.text = lastBody;
      }
      sourceMode = !sourceMode;
    });
  }

  void restoreSelection() {
    editor.selection ??= lastSelection;
  }

  int currentBlockStyle() {
    final point = (editor.selection ?? lastSelection)?.end;
    final node = point == null ? null : editor.getNodeAtPath(point.path);
    if (node?.type == af.HeadingBlockKeys.type) {
      return node!.attributes[af.HeadingBlockKeys.level] as int? ?? 1;
    }
    return 0;
  }

  void formatCurrentBlock(int level) {
    final point = (editor.selection ?? lastSelection)?.end;
    if (point == null) return;
    final node = editor.getNodeAtPath(point.path);
    if (node == null) return;
    final attributes = Map<String, dynamic>.from(node.attributes);
    if (level == 0) {
      attributes.remove(af.HeadingBlockKeys.level);
    } else {
      attributes[af.HeadingBlockKeys.level] = level;
    }
    attributes.remove(af.TodoListBlockKeys.checked);
    editor.formatNode(
      af.Selection.collapsed(af.Position(path: node.path)),
      (node) => node.copyWith(
        type: level == 0
            ? af.ParagraphBlockKeys.type
            : af.HeadingBlockKeys.type,
        attributes: attributes,
      ),
    );
  }

  /// Inserts an embedded block (0 = code, 1 = mindmap, 2 = flowchart) at the
  /// caret; on a non-empty line the block goes on the next line instead.
  Future<void> insertEmbedBlock(int kind) async {
    final point = (editor.selection ?? lastSelection)?.end;
    if (point == null) return;
    final node = editor.getNodeAtPath(point.path);
    if (node == null) return;
    final (language, text) = switch (kind) {
      1 => ('mermaid', kMindmapTemplate),
      2 => ('mermaid', kFlowchartTemplate),
      _ => ('plain', ''),
    };
    final empty =
        node.type == af.ParagraphBlockKeys.type &&
        (node.delta?.isEmpty ?? false);
    final path = empty ? node.path : node.path.next;
    final transaction = editor.transaction
      ..insertNode(path, DiaryDocument.codeBlock(text, '```', language, true));
    if (empty) {
      transaction.deleteNode(node);
    }
    if (editor.getNodeAtPath(path.next) == null) {
      transaction.insertNode(path.next, af.paragraphNode());
    }
    transaction.afterSelection = af.Selection.collapsed(
      af.Position(path: path),
    );
    await editor.apply(transaction);
  }

  /// Inserts a `> [!type]` callout at the caret (replacing an empty line)
  /// with an empty body paragraph holding the caret.
  Future<void> insertCallout(String type) async {
    final point = (editor.selection ?? lastSelection)?.end;
    final node = point == null ? null : editor.getNodeAtPath(point.path);
    if (node == null) return;
    final empty =
        node.type == af.ParagraphBlockKeys.type &&
        (node.delta?.isEmpty ?? false) &&
        node.children.isEmpty;
    final path = empty ? node.path : node.path.next;
    final transaction = editor.transaction
      ..insertNode(
        path,
        af.quoteNode(
          delta: af.Delta()..insert('[!$type]'),
          children: [af.paragraphNode()],
        ),
      );
    if (empty) transaction.deleteNode(node);
    transaction.afterSelection = af.Selection.collapsed(
      af.Position(path: path + [0]),
    );
    await editor.apply(transaction);
  }

  /// Inserts `[[双链]]` at the caret (replacing any selected text) and
  /// selects the inner `双链` so the next keystroke overwrites it.
  Future<void> insertWikilink() async {
    var selection = editor.selection ?? lastSelection;
    if (selection == null) return;
    selection = selection.normalized;
    if (!selection.isCollapsed) {
      await editor.deleteSelection(selection);
      selection = editor.selection;
      if (selection == null) return;
    }
    final text = '[[${S.wikilinkPlaceholder}]]';
    final start = selection.start;
    final node = editor.getNodeAtPath(start.path);
    if (node == null || node.delta == null) return;
    final transaction = editor.transaction
      ..insertText(node, start.offset, text);
    transaction.afterSelection = af.Selection(
      start: af.Position(path: start.path, offset: start.offset + 2),
      end: af.Position(
        path: start.path,
        offset: start.offset + 2 + S.wikilinkPlaceholder.length,
      ),
    );
    await editor.apply(transaction);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(placeCaretOnFocus);
    if (selectionListener != null) {
      editor.selectionNotifier.removeListener(selectionListener!);
    }
    subscription.cancel();
    editor.dispose();
    source.dispose();
    super.dispose();
  }

  static final taskShortcut = af.CharacterShortcutEvent(
    key: 'GFM task box',
    character: ' ',
    handler: (editor) => af.formatMarkdownSymbol(
      editor,
      (node) =>
          node.type == af.BulletedListBlockKeys.type ||
          node.type == af.ParagraphBlockKeys.type,
      (_, text, _) => text == '[ ]' || text == '- [ ]',
      (_, node, delta) => [
        af.todoListNode(
          checked: false,
          children: node.children.map((child) => child.copyWith()),
          delta: delta.compose(
            af.Delta()..delete(delta.toPlainText().startsWith('- ') ? 5 : 3),
          ),
        ),
      ],
    ),
  );

  static final quoteShortcut = af.CharacterShortcutEvent(
    key: 'Markdown quote',
    character: ' ',
    handler: (state) => af.formatMarkdownSymbol(
      state,
      (n) => n.type == af.ParagraphBlockKeys.type,
      (_, text, _) => text == '>',
      (_, node, delta) => [
        af.quoteNode(delta: delta.slice(1)),
        ...node.children.map((n) => n.copyWith()),
      ],
    ),
  );

  static final openFence = af.CharacterShortcutEvent(
    key: 'Open code fence',
    character: '\n',
    handler: (state) => af.formatMarkdownSymbol(
      state,
      (n) => n.type == af.ParagraphBlockKeys.type,
      (_, text, _) => DiaryDocument.fenceStart.hasMatch(text),
      (text, node, delta) {
        final match = DiaryDocument.fenceStart.firstMatch(text)!;
        return [
          DiaryDocument.codeBlock(
            delta.toPlainText().substring(text.length),
            match[1]!,
            match[2]!,
            true,
          ),
          ...node.children.map((n) => n.copyWith()),
        ];
      },
    ),
  );

  static final literalCode = af.CharacterShortcutEvent(
    key: 'Literal code input',
    character: '',
    regExp: RegExp(r'[\s\S]'),
    handler: (_) async => false,
    handlerWithCharacter: (state, char) async {
      final point = state.selection?.end;
      if (point == null || state.selection?.isCollapsed != true) return false;
      final node = state.getNodeAtPath(point.path);
      if (node?.type != 'code') return false;
      final text = node!.delta!.toPlainText();
      final fence = node.attributes['fence'] as String;
      if (char == '\n' &&
          point.offset == text.length &&
          text.split('\n').last == fence) {
        final from = text.length - fence.length;
        final start = from == 0 ? 0 : from - 1;
        final next = node.path.next;
        await state.apply(
          state.transaction
            ..deleteText(node, start, text.length - start)
            ..updateNode(node, {'closed': true})
            ..insertNode(next, af.paragraphNode())
            ..afterSelection = af.Selection.collapsed(af.Position(path: next)),
        );
      } else if (char == '\n' &&
          point.offset == text.length &&
          text.endsWith('\n')) {
        // Enter on an empty last line closes the fence and exits below.
        final next = node.path.next;
        await state.apply(
          state.transaction
            ..deleteText(node, text.length - 1, 1)
            ..updateNode(node, {'closed': true})
            ..insertNode(next, af.paragraphNode())
            ..afterSelection = af.Selection.collapsed(af.Position(path: next)),
        );
      } else {
        await state.insertTextAtPosition(char);
      }
      return true;
    },
  );

  /// Enter on a callout's marker line moves the caret into the body
  /// instead of splitting the marker text. Two channels: the raw key
  /// event (desktop) and the inserted `\n` character (mobile IME).
  static bool _calloutEnter(af.EditorState state) {
    final sel = state.selection;
    if (sel == null || !sel.isCollapsed) return false;
    final node = state.getNodeAtPath(sel.start.path);
    if (node?.type != af.QuoteBlockKeys.type) return false;
    final text = node!.delta?.toPlainText() ?? '';
    if (!calloutMarkerRe.hasMatch(text.split('\n').first)) return false;
    final firstEnd = text.indexOf('\n');
    final markerEnd = firstEnd < 0 ? text.length : firstEnd;
    if (sel.start.offset > markerEnd) return false;
    final transaction = state.transaction;
    // Body content lives in child blocks: jump into the first one,
    // into a delta body line, or create a paragraph child.
    af.Position target;
    if (firstEnd >= 0) {
      target = af.Position(path: node.path, offset: firstEnd + 1);
    } else if (node.children.isNotEmpty) {
      target = af.Position(path: node.children.first.path, offset: 0);
    } else {
      final child = af.paragraphNode();
      transaction.insertNode(node.path + [0], child);
      target = af.Position(path: node.path + [0], offset: 0);
    }
    transaction.afterSelection = af.Selection.collapsed(target);
    state.apply(transaction);
    return true;
  }

  static final calloutEnter = af.CharacterShortcutEvent(
    key: 'Callout marker enter',
    character: '',
    regExp: RegExp(r'[\s\S]'),
    handler: (_) async => false,
    handlerWithCharacter: (state, char) async {
      return (char == '\n' || char == '\r') && _calloutEnter(state);
    },
  );

  static final calloutEnterCommand = af.CommandShortcutEvent(
    key: 'Callout marker enter key',
    command: 'enter',
    getDescription: () => 'callout enter',
    handler: (state) {
      return _calloutEnter(state)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    },
  );

  @override
  Widget build(BuildContext context) {
    final od = context.od;
    final style = diaryTextStyle(context);
    final mobile = switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.android => true,
      _ => false,
    };
    final toolSize = mobile ? 48.0 : 36.0;
    Widget button(
      IconData icon,
      String label,
      VoidCallback action, {
      bool modeSwitch = false,
    }) => IconButton(
      tooltip: label,
      icon: Icon(icon, size: 19),
      style: IconButton.styleFrom(
        fixedSize: Size.square(toolSize),
        minimumSize: Size.square(toolSize),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: od.textPrimary,
        hoverColor: od.bgHover,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      onPressed: modeSwitch
          ? action
          : (widget.readOnly || sourceMode)
          ? null
          : () {
              restoreSelection();
              action();
            },
    );
    Widget separator() =>
        Divider(height: 7, indent: 8, endIndent: 8, color: od.borderSubtle);
    final labels = S.blockStyles;
    Widget layoutMenu() => PopupMenuButton<int>(
      tooltip: S.layout,
      enabled: !widget.readOnly && !sourceMode,
      padding: EdgeInsets.zero,
      offset: Offset(toolSize, 0),
      onSelected: formatCurrentBlock,
      itemBuilder: (_) {
        final current = currentBlockStyle();
        return [
          for (var level = 0; level < labels.length; level++)
            PopupMenuItem<int>(
              value: level,
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    child: current == level
                        ? const Icon(Icons.check, size: 16)
                        : null,
                  ),
                  Text(labels[level]),
                ],
              ),
            ),
        ];
      },
      child: SizedBox.square(
        dimension: toolSize,
        child: Icon(
          Icons.title,
          size: 19,
          color: !widget.readOnly && !sourceMode
              ? od.textPrimary
              : od.textTertiary,
        ),
      ),
    );
    final embedBlocks = [
      (S.codeBlock, Icons.code),
      (S.mindmap, Icons.hub_outlined),
      (S.flowchart, Icons.account_tree_outlined),
    ];
    Widget blockMenu() => PopupMenuButton<int>(
      tooltip: S.blocks,
      enabled: !widget.readOnly && !sourceMode,
      padding: EdgeInsets.zero,
      offset: Offset(toolSize, 0),
      onSelected: insertEmbedBlock,
      itemBuilder: (_) => [
        for (var i = 0; i < embedBlocks.length; i++)
          PopupMenuItem<int>(
            value: i,
            child: Row(
              children: [
                Icon(embedBlocks[i].$2, size: 16, color: od.textSecondary),
                const SizedBox(width: 8),
                Text(embedBlocks[i].$1),
              ],
            ),
          ),
      ],
      child: SizedBox.square(
        dimension: toolSize,
        child: Icon(
          Icons.widgets_outlined,
          size: 19,
          color: !widget.readOnly && !sourceMode
              ? od.textPrimary
              : od.textTertiary,
        ),
      ),
    );
    Widget calloutMenu() => PopupMenuButton<String>(
      tooltip: S.callout,
      enabled: !widget.readOnly && !sourceMode,
      padding: EdgeInsets.zero,
      offset: Offset(toolSize, 0),
      onSelected: (type) {
        restoreSelection();
        insertCallout(type);
      },
      itemBuilder: (_) => [
        for (final (type, label) in calloutTypes)
          PopupMenuItem<String>(
            value: type,
            child: Row(
              children: [
                Icon(
                  calloutStyle(type).$2,
                  size: 16,
                  color: calloutStyle(type).$1,
                ),
                const SizedBox(width: 8),
                Text(label),
                const SizedBox(width: 6),
                Text(
                  type,
                  style: TextStyle(fontSize: 12, color: od.textTertiary),
                ),
              ],
            ),
          ),
      ],
      child: SizedBox.square(
        dimension: toolSize,
        child: Icon(
          Icons.campaign_outlined,
          size: 19,
          color: !widget.readOnly && !sourceMode
              ? od.textPrimary
              : od.textTertiary,
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Material(
              key: const ValueKey('format-tool-strip'),
              color: od.bgSurface,
              elevation: 2,
              shadowColor: Colors.black38,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
                side: BorderSide(color: od.borderSubtle),
              ),
              child: SizedBox(
                width: toolSize + 6,
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.all(3),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      button(
                        toolsCollapsed
                            ? Icons.keyboard_double_arrow_down
                            : Icons.keyboard_double_arrow_up,
                        toolsCollapsed ? S.expandTools : S.collapseTools,
                        () => setState(() => toolsCollapsed = !toolsCollapsed),
                        modeSwitch: true,
                      ),
                      if (!toolsCollapsed) ...[
                        button(
                          sourceMode
                              ? Icons.data_object
                              : Icons.visibility_outlined,
                          sourceMode ? S.toRich : S.toSource,
                          toggleMode,
                          modeSwitch: true,
                        ),
                        separator(),
                        layoutMenu(),
                        blockMenu(),
                        calloutMenu(),
                        button(Icons.check_box_outlined, S.todo, () {
                          final selection = editor.selection;
                          if (selection == null) return;
                          editor.formatNode(
                            selection,
                            (node) => node.copyWith(
                              type: af.TodoListBlockKeys.type,
                              attributes: {
                                ...node.attributes,
                                af.TodoListBlockKeys.checked: false,
                              },
                            ),
                          );
                        }),
                        button(
                          Icons.add_link,
                          S.insertWikilink,
                          insertWikilink,
                        ),
                        separator(),
                        button(
                          Icons.format_bold,
                          S.bold,
                          () => af.toggleBoldCommand.handler(editor),
                        ),
                        button(
                          Icons.format_italic,
                          S.italic,
                          () => af.toggleItalicCommand.handler(editor),
                        ),
                        separator(),
                        button(
                          Icons.format_indent_increase,
                          S.indent,
                          () => af.indentCommand.handler(editor),
                        ),
                        button(
                          Icons.format_indent_decrease,
                          S.outdent,
                          () => af.outdentCommand.handler(editor),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: _document(
            sourceMode
                ? TextField(
                    key: const ValueKey('markdown-source'),
                    controller: source,
                    focusNode: widget.focusNode,
                    readOnly: widget.readOnly,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    autocorrect: false,
                    enableSuggestions: false,
                    smartDashesType: SmartDashesType.disabled,
                    smartQuotesType: SmartQuotesType.disabled,
                    style: TextStyle(
                      fontFamilyFallback: kMonoFallback,
                      fontSize: 15,
                      height: 1.5,
                      color: od.textPrimary,
                    ),
                    decoration: InputDecoration.collapsed(
                      hintText: S.sourceHint,
                    ),
                    onChanged: (text) {
                      lastBody = text;
                      widget.onChanged(text);
                    },
                  )
                : af.AppFlowyEditor(
                    key: ObjectKey(editor),
                    editorState: editor,
                    editable: !widget.readOnly,
                    focusNode: widget.focusNode,
                    blockComponentBuilders: diaryBlockBuilders(
                      (state, node) =>
                          node == state.document.first && node.delta!.isEmpty,
                    ),
                    commandShortcutEvents: [
                      calloutEnterCommand,
                      ...af.standardCommandShortcutEvents,
                    ],
                    characterShortcutEvents: [
                      literalCode,
                      calloutEnter,
                      openFence,
                      taskShortcut,
                      quoteShortcut,
                      ...af.standardCharacterShortcutEvents.where(
                        (e) => e != af.slashCommand,
                      ),
                    ],
                    editorStyle: mobile
                        ? af.EditorStyle.mobile(
                            padding: EdgeInsets.zero,
                            cursorColor: od.accent,
                            textStyleConfiguration: style,
                          )
                        : af.EditorStyle.desktop(
                            padding: EdgeInsets.zero,
                            cursorColor: od.accent,
                            textStyleConfiguration: style,
                          ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _document(Widget body) => widget.documentBuilder?.call(body) ?? body;
}
