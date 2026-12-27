import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';

import '../theme.dart';
import 'diary_editor.dart';

/// Read-only rendering of a note body with the editor's own block components,
/// so an export looks exactly like the note on screen. The document scrolls
/// inside the widget (not shrink-wrapped): the caller owns [editor] and
/// [scrollController] and steps through pages by scrolling.
class DiaryDocumentView extends StatelessWidget {
  const DiaryDocumentView({super.key, required this.editor, required this.scrollController, this.header});

  /// Document and scroll state are owned by the caller, which disposes them.
  final af.EditorState editor;
  final af.EditorScrollController scrollController;

  /// Scrolls with the document as its first item (export puts the note's
  /// title, date and tags here).
  final Widget? header;

  @override
  Widget build(BuildContext context) => af.AppFlowyEditor(
    editorState: editor,
    editable: false,
    header: header,
    editorScrollController: scrollController,
    blockComponentBuilders: diaryBlockBuilders((_, _) => false),
    editorStyle: af.EditorStyle.desktop(
      padding: EdgeInsets.zero,
      cursorColor: context.od.accent,
      textStyleConfiguration: diaryTextStyle(context),
    ),
  );
}
