import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

import '../controller.dart';
import '../l10n.dart';
import 'markdown_io.dart';
import 'pdf_image_exporter.dart';
import 'pdf_text_exporter.dart';

/// One export format of the open note. Subclasses only produce the file
/// content; the save dialog and the result notice are shared.
abstract class NoteExporter {
  const NoteExporter();

  /// Menu label, also used in the save dialog title.
  String get label;
  String get extension;
  String get mimeType;

  Future<Uint8List> build(BuildContext context, Map<String, dynamic> note);

  Future<void> export(
    BuildContext context,
    AppController c,
    Map<String, dynamic> note,
  ) async {
    final bytes = await build(context, note);
    final uri = await FilePicker.saveFile(
      dialogTitle: '${S.export} $label',
      fileName: '${sanitizeFilename(noteTitle(note))}.$extension',
      bytes: bytes,
      mimeType: mimeType,
    );
    if (uri != null) {
      c.notice = S.exportedTo(uri.toFilePath());
      c.refresh();
    }
  }
}

/// PDF exporters share the file type; they differ in how pages are produced.
abstract class PdfExporter extends NoteExporter {
  const PdfExporter();

  @override
  String get extension => 'pdf';
  @override
  String get mimeType => 'application/pdf';
}

/// Formats offered under the note's Export menu, in display order.
const List<NoteExporter> noteExporters = <NoteExporter>[
  PdfImageExporter(),
  PdfTextExporter(),
  MarkdownExporter(),
];

String noteTitle(Map<String, dynamic> note) {
  final title = note['title'] as String;
  return title.isEmpty ? S.unnamedNote : title;
}

/// Sub-heading of an exported PDF: last-modified time followed by the tags.
String noteMeta(Map<String, dynamic> note) {
  final t = DateTime.fromMillisecondsSinceEpoch(
    (note['updated_at'] as int) * 1000,
  );
  String two(int v) => v.toString().padLeft(2, '0');
  final tags = (note['tags'] as List<dynamic>).cast<String>();
  return <String>[
    '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}',
    for (final tag in tags) '#$tag',
  ].join('  ');
}
