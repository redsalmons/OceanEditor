import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../l10n.dart';
import '../ui/diary_document.dart';
import 'note_exporter.dart';
import 'pdf_note_renderer.dart';

/// "PDF 文件": a typeset PDF with selectable, searchable text. Fonts are
/// embedded (subset to the glyphs used) so it reads the same everywhere.
class PdfTextExporter extends PdfExporter {
  const PdfTextExporter();

  static const double _margin = 42;

  @override
  String get label => S.exportPdfFile;

  @override
  Future<Uint8List> build(
    BuildContext context,
    Map<String, dynamic> note,
  ) async {
    const PdfPageFormat format = PdfPageFormat.a4;
    final PdfNoteRenderer renderer = PdfNoteRenderer(
      regular: pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf'),
      ),
      bold: pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSansSC-Bold.ttf'),
      ),
      area: PdfPoint(format.width - 2 * _margin, format.height - 2 * _margin),
    );
    final DiaryDocument bridge = DiaryDocument(note['body'] as String);
    final pw.Document doc = pw.Document()
      ..addPage(
        pw.MultiPage(
          pageFormat: format,
          margin: const pw.EdgeInsets.all(_margin),
          maxPages: 1000,
          build: (_) => <pw.Widget>[
            ...renderer.header(noteTitle(note), noteMeta(note)),
            ...renderer.blocks(bridge.document.root.children),
          ],
        ),
      );
    final Uint8List bytes = await doc.save();
    bridge.document.dispose();
    return bytes;
  }
}
