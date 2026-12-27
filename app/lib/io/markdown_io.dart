import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

import '../controller.dart';
import '../l10n.dart';
import 'note_exporter.dart';

/// Markdown import/export (design doc §5, phases 1–2): `.md` single files and
/// Obsidian-style folders. Pure Dart layer — notes land through noteCreate.

/// Characters illegal in Windows filenames (plus control chars) are replaced.
String sanitizeFilename(String name) {
  var s = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) s = S.unnamedNote;
  return s.length > 80 ? s.substring(0, 80) : s;
}

/// UTF-8 first (strict); GBK (covers GB18030's double-byte Chinese) fallback.
String decodeDocument(Uint8List bytes) {
  var b = bytes;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    b = b.sublist(3);
  }
  try {
    return utf8.decode(b, allowMalformed: false);
  } on FormatException {
    return gbk.decode(b);
  }
}

typedef Frontmatter = ({String? title, String? folder, List<String> tags, String? oceanId, bool? pinned, String body});

/// Parses a leading `---` YAML-lite block. Only the keys the spec uses are
/// read: title, folder, tags ([a, b] or dash list), ocean_id, pinned.
Frontmatter parseFrontmatter(String text) {
  final normalized = text.replaceAll('\r\n', '\n');
  if (!normalized.startsWith('---\n')) {
    return (title: null, folder: null, tags: const <String>[], oceanId: null, pinned: null, body: text);
  }
  final close = normalized.indexOf('\n---', 4);
  if (close < 0) {
    return (title: null, folder: null, tags: const <String>[], oceanId: null, pinned: null, body: text);
  }
  var end = close + 4; // skip '\n---'
  if (end < normalized.length && normalized[end] == '\n') end++;
  final block = normalized.substring(4, close);
  String? title, folder, oceanId;
  bool? pinned;
  final tags = <String>[];
  var inTagList = false;
  for (final raw in block.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('- ')) {
      if (inTagList) tags.add(line.substring(2).trim());
      continue;
    }
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final key = line.substring(0, colon).trim();
    var value = line.substring(colon + 1).trim();
    inTagList = false;
    switch (key) {
      case 'title':
        title = _unquote(value);
      case 'folder':
        folder = _unquote(value);
      case 'ocean_id' || 'uid':
        oceanId = _unquote(value);
      case 'pinned':
        pinned = value == 'true';
      case 'tags':
        if (value.isEmpty) {
          inTagList = true;
        } else {
          tags.addAll(_tagValues(value));
        }
    }
  }
  return (title: title, folder: folder, tags: tags, oceanId: oceanId, pinned: pinned, body: normalized.substring(end));
}

String _unquote(String v) {
  if (v.length >= 2 && ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'")))) {
    return v.substring(1, v.length - 1);
  }
  return v;
}

List<String> _tagValues(String v) {
  var inner = v.trim();
  if (inner.startsWith('[') && inner.endsWith(']')) inner = inner.substring(1, inner.length - 1);
  return inner.split(',').map((String t) => _unquote(t.trim())).where((String t) => t.isNotEmpty).toList();
}

final _yamlNeedsQuotes = RegExp("[:#\\[\\]{},&*!|>\"%@` ']|\\s\$");
String _escapeYaml(String v) =>
    _yamlNeedsQuotes.hasMatch(v) ? '"${v.replaceAll('"', '\\"')}"' : v;

/// Obsidian-compatible frontmatter + `# title` + raw body (design doc §5.2).
String exportText(Map<String, dynamic> note) {
  final buf = StringBuffer('---\n');
  buf.writeln('ocean_id: ${note['dairy_id']}');
  final folder = note['folder'] as String;
  if (folder.isNotEmpty) buf.writeln('folder: ${_escapeYaml(folder)}');
  final tags = (note['tags'] as List<dynamic>).cast<String>();
  if (tags.isNotEmpty) buf.writeln('tags: [${tags.map(_escapeYaml).join(', ')}]');
  buf.writeln('pinned: ${note['pinned'] == true}');
  buf.writeln('created: ${DateTime.fromMillisecondsSinceEpoch((note['created_at'] as int) * 1000).toIso8601String()}');
  buf.writeln('updated: ${DateTime.fromMillisecondsSinceEpoch((note['updated_at'] as int) * 1000).toIso8601String()}');
  buf.writeln('---\n');
  final title = note['title'] as String;
  if (title.isNotEmpty) buf.writeln('# $title\n');
  buf.write(note['body'] as String);
  return buf.toString();
}

/// Imports .md/.markdown/.txt files chosen by the user. Dedupe: identical
/// title+body is skipped and reported (doc: 默认跳过并报告).
Future<void> importMarkdownFiles(AppController c) async {
  final picked = await FilePicker.pickFiles(
    dialogTitle: S.importMarkdownTitle,
    type: FileType.custom,
    allowedExtensions: const <String>['md', 'markdown', 'txt'],
  );
  if (picked.isEmpty) return;
  var ok = 0, skipped = 0;
  final existing = c.allNotes;
  for (final f in picked) {
    try {
      final bytes = await f.readAsBytes();
      final text = decodeDocument(bytes);
      final fm = parseFrontmatter(text);
      final ext = (f.extension ?? '').toLowerCase();
      final title = (fm.title != null && fm.title!.isNotEmpty)
          ? fm.title!
          : (f.name.contains('.') ? f.name.substring(0, f.name.lastIndexOf('.')) : f.name);
      final body = fm.body.trimLeft();
      if (existing.any((n) => n['title'] == title && n['body'] == body)) {
        skipped++;
        continue;
      }
      c.core.noteCreate(<String, Object?>{
        'title': title,
        'body': body,
        'folder': ?fm.folder,
        'tags': fm.tags.isEmpty ? null : fm.tags,
        'pinned': ?fm.pinned,
        'content_type': ext == 'txt' ? 'plain' : 'markdown',
      });
      ok++;
    } catch (_) {
      skipped++;
    }
  }
  c.notice = S.importDone(ok, skipped);
  c.refresh();
}

/// Imports every .md/.markdown/.txt under a picked directory as an Obsidian
/// vault: filename→title, relative path→folder, frontmatter tags→tags.
Future<void> importFolder(AppController c) async {
  final uri = await FilePicker.pickDirectory(dialogTitle: S.importObsidianTitle);
  if (uri == null) return;
  final root = Directory(uri.toFilePath());
  if (!await root.exists()) return;
  var ok = 0, skipped = 0;
  final rootPath = root.path.replaceAll('\\', '/');
  await for (final ent in root.list(recursive: true, followLinks: false)) {
    if (ent is! File) continue;
    final name = ent.path.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
    if (ext != 'md' && ext != 'markdown' && ext != 'txt') continue;
    try {
      final text = decodeDocument(await ent.readAsBytes());
      final fm = parseFrontmatter(text);
      final relDir = ent.parent.path.replaceAll('\\', '/');
      var folder = relDir.startsWith(rootPath) ? relDir.substring(rootPath.length) : '';
      if (folder.startsWith('/')) folder = folder.substring(1);
      if (fm.folder != null && fm.folder!.isNotEmpty) {
        folder = folder.isEmpty ? fm.folder! : '$folder/${fm.folder!}';
      }
      final title = (fm.title != null && fm.title!.isNotEmpty) ? fm.title! : name.substring(0, dot);
      final body = fm.body.trimLeft();
      if (c.allNotes.any((n) => n['title'] == title && n['body'] == body)) {
        skipped++;
        continue;
      }
      c.core.noteCreate(<String, Object?>{
        'title': title,
        'body': body,
        'folder': folder.isEmpty ? null : folder,
        'tags': fm.tags.isEmpty ? null : fm.tags,
        'pinned': ?fm.pinned,
        'content_type': ext == 'txt' ? 'plain' : 'markdown',
      });
      ok++;
    } catch (_) {
      skipped++;
    }
  }
  c.notice = S.importDoneVault(ok, skipped);
  c.refresh();
}

/// Markdown entry of the note's Export menu; the save dialog and the result
/// notice live in [NoteExporter]. The bytes are exactly [exportText]'s output.
class MarkdownExporter extends NoteExporter {
  const MarkdownExporter();

  @override
  String get label => 'Markdown';

  @override
  String get extension => 'md';

  @override
  String get mimeType => 'text/markdown';

  @override
  Future<Uint8List> build(BuildContext context, Map<String, dynamic> note) async => utf8.encode(exportText(note));
}

/// Exports every note into a picked directory: folder→subdirectories,
/// tags→frontmatter — a vault Obsidian can open directly.
Future<void> exportAll(AppController c) async {
  final uri = await FilePicker.pickDirectory(dialogTitle: S.exportAllTitle);
  if (uri == null) return;
  final root = Directory(uri.toFilePath());
  var ok = 0, failed = 0;
  for (final n in c.allNotes) {
    try {
      final title = n['title'] as String;
      var folder = (n['folder'] as String).split('/').map(sanitizeFilename).where((s) => s.isNotEmpty).join(Platform.pathSeparator);
      final dir = folder.isEmpty ? root : Directory('${root.path}${Platform.pathSeparator}$folder');
      await dir.create(recursive: true);
      var file = File('${dir.path}${Platform.pathSeparator}${sanitizeFilename(title.isEmpty ? S.unnamedNote : title)}.md');
      for (var i = 2; await file.exists(); i++) {
        file = File('${dir.path}${Platform.pathSeparator}${sanitizeFilename(title.isEmpty ? S.unnamedNote : title)} $i.md');
      }
      await file.writeAsString(exportText(n));
      ok++;
    } catch (_) {
      failed++;
    }
  }
  c.notice = S.exportedAll(ok, root.path, failed);
  c.refresh();
}
