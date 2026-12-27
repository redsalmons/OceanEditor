import 'dart:typed_data';

import 'package:appflowy_editor/appflowy_editor.dart' as af;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../l10n.dart';
import '../theme.dart';
import '../ui/diary_document.dart';
import '../ui/diary_document_view.dart';
import 'note_exporter.dart';

/// "PDF 影像": lays the note out off-screen with the editor's own widgets and
/// stores every A4 page as a picture, so the PDF matches the app pixel for
/// pixel. The text is not selectable.
class PdfImageExporter extends PdfExporter {
  const PdfImageExporter();

  /// Printable area of an A4 page at 96 dpi, in logical pixels.
  static const Size _area = Size(682, 1011);

  /// Page margin in PDF points (56 px at 96 dpi).
  static const double _margin = 42;

  /// Pages are captured at twice the logical resolution (192 dpi).
  static const double _ratio = 2;

  @override
  String get label => S.exportPdfImage;

  @override
  Future<Uint8List> build(
    BuildContext context,
    Map<String, dynamic> note,
  ) async {
    final GlobalKey boundary = GlobalKey();
    final af.EditorState editor = af.EditorState(
      document: DiaryDocument(note['body'] as String).document,
    );
    final af.EditorScrollController scroller = af.EditorScrollController(
      editorState: editor,
    );
    final OverlayEntry entry = OverlayEntry(
      builder: (_) => _Stage(
        area: _area,
        boundary: boundary,
        child: DiaryDocumentView(
          editor: editor,
          scrollController: scroller,
          header: _Header(note: note),
        ),
      ),
    );
    Navigator.of(context, rootNavigator: true).overlay!.insert(entry);
    try {
      return await _capture(boundary, scroller, editor);
    } finally {
      entry.remove();
      entry.dispose();
      scroller.dispose();
      editor.dispose();
    }
  }

  /// Steps the document's own scroll offset one page at a time behind the
  /// capture window and appends each slice to the PDF.
  Future<Uint8List> _capture(
    GlobalKey boundary,
    af.EditorScrollController scroller,
    af.EditorState editor,
  ) async {
    final WidgetsBinding binding = WidgetsBinding.instance;
    // First frame builds the stage; the editor settles its layout in a second one.
    await binding.endOfFrame;
    await binding.endOfFrame;
    final RenderRepaintBoundary render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final pw.Document doc = pw.Document();
    double y = 0;
    while (true) {
      scroller.scrollOffsetController.jumpTo(offset: y);
      // A clamped jump dirties nothing, so force a frame: endOfFrame only
      // resolves after a frame actually ran.
      binding.scheduleFrame();
      await binding.endOfFrame;
      final position = editor.scrollableState!.position;
      final image = await render.toImage(pixelRatio: _ratio);
      final ByteData data = (await image.toByteData())!;
      // Pixels of content hidden below the viewport; <= 0 means the last page.
      final int below =
          ((position.maxScrollExtent - position.pixels) * _ratio).ceil();
      final int rows = _pageRows(
        data.buffer.asUint32List(),
        image.width,
        image.height,
        below,
      );
      doc.addPage(
        _page(
          data.buffer.asUint8List(0, rows * image.width * 4),
          image.width,
          rows,
        ),
      );
      image.dispose();
      if (below <= 0) break;
      y = position.pixels + rows / _ratio;
    }
    return doc.save();
  }

  pw.Page _page(Uint8List rgba, int width, int rows) => pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(_margin),
    build: (_) => pw.Align(
      alignment: pw.Alignment.topCenter,
      child: pw.Image(
        pw.RawImage(bytes: rgba, width: width, height: rows),
        width: PdfPageFormat.a4.width - 2 * _margin,
      ),
    ),
  );

  /// Number of pixel rows of the captured slice that go on this page. [belowPx]
  /// is the content hidden below the viewport; none means the last page, so the
  /// whole viewport goes in. Otherwise the page ends on a row that cuts through
  /// no text: preferably a blank row, otherwise the middle of a run of
  /// identical rows (the gap between two lines inside a tinted card).
  static int _pageRows(Uint32List px, int width, int height, int belowPx) {
    if (belowPx <= 0) return height;
    bool blank(int row) {
      final int first = px[row * width];
      for (int x = 1; x < width; x++) {
        if (px[row * width + x] != first) return false;
      }
      return true;
    }

    bool same(int a, int b) {
      for (int x = 0; x < width; x++) {
        if (px[a * width + x] != px[b * width + x]) return false;
      }
      return true;
    }

    const int run = 6;
    final int lowest = (height * 0.65).floor();
    for (int row = height - 1; row >= lowest; row--) {
      if (blank(row)) return row;
    }
    for (int row = height - 1; row >= lowest; row--) {
      int n = 0;
      while (n < run && same(row - n, row - n - 1)) {
        n++;
      }
      if (n == run) return row - run ~/ 2;
    }
    return height;
  }
}

/// Off-screen capture window: one page-sized, white, light-themed viewport
/// showing the scrolling note view.
class _Stage extends StatelessWidget {
  const _Stage({required this.area, required this.boundary, required this.child});
  final Size area;
  final GlobalKey boundary;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: -2 * area.width,
      top: 0,
      width: area.width,
      height: area.height,
      child: IgnorePointer(
        child: ExcludeFocus(
          child: ExcludeSemantics(
            child: Theme(
              data: buildTheme(Brightness.light),
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.noScaling),
                child: RepaintBoundary(
                  key: boundary,
                  child: Material(color: Colors.white, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The note's title, date and tags; inserted as the document's scrolling header
/// so page 1 shows it and later pages continue the body.
class _Header extends StatelessWidget {
  const _Header({required this.note});
  final Map<String, dynamic> note;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          noteTitle(note),
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            height: 1.35,
            color: od.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          noteMeta(note),
          style: TextStyle(fontSize: 12, color: od.textSecondary),
        ),
        const SizedBox(height: 14),
      ],
    );
  }
}
