import 'package:flutter/material.dart';

import '../theme.dart';
import 'code_highlight.dart';
import 'mermaid_preview.dart';
import '../l10n.dart';

/// Languages offered in the embedded-block dialog's picker.
const kEmbedLanguages = [
  'shell',
  'bash',
  'java',
  'c',
  'cpp',
  'js',
  'ts',
  'python',
  'html',
  'css',
  'json',
  'yaml',
  'sql',
  'dart',
  'go',
  'rust',
  'markdown',
];

String get kMindmapTemplate => S.mindmapTemplate;
String get kFlowchartTemplate => S.flowchartTemplate;

/// Edits the fenced block's `language` and raw `text`.
/// Desktop shows a modal dialog covering ~90% of the window; mobile pushes a
/// full page instead. Returns null when cancelled.
Future<({String language, String text})?> showEmbedEditDialog(
  BuildContext context, {
  required String language,
  required String text,
}) {
  final platform = Theme.of(context).platform;
  final mobile = platform == TargetPlatform.iOS ||
      platform == TargetPlatform.android;
  if (mobile) {
    return Navigator.of(context).push<({String language, String text})>(
      MaterialPageRoute(
        builder: (_) => _EmbedEditPage(language: language, text: text),
      ),
    );
  }
  final size = MediaQuery.sizeOf(context);
  return showDialog<({String language, String text})>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: size.width * 0.9,
        height: size.height * 0.9,
        child: _EmbedEditPanel(language: language, text: text),
      ),
    ),
  );
}

class _EmbedEditPage extends StatelessWidget {
  const _EmbedEditPage({required this.language, required this.text});
  final String language, text;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: _EmbedEditPanel(language: language, text: text),
      ),
    );
  }
}

class _EmbedEditPanel extends StatefulWidget {
  const _EmbedEditPanel({required this.language, required this.text});
  final String language, text;

  @override
  State<_EmbedEditPanel> createState() => _EmbedEditPanelState();
}

class _EmbedEditPanelState extends State<_EmbedEditPanel> {
  late final TextEditingController _code;
  late String _language;

  @override
  void initState() {
    super.initState();
    _code = TextEditingController(text: widget.text);
    _language = widget.language.isEmpty ? 'plain' : widget.language;
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  bool get _isMermaid => _language == 'mermaid';
  bool get _isMindmap =>
      _code.text.trimLeft().toLowerCase().startsWith('mindmap');

  @override
  Widget build(BuildContext context) {
    final od = context.od;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
          child: Row(
            children: [
              Text(
                S.editEmbed,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 16),
              if (_isMermaid)
                Chip(
                  label: Text(_isMindmap ? S.mindmap : S.flowchart),
                  labelStyle: const TextStyle(fontSize: 12),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                )
              else
                DropdownButton<String>(
                  value: kEmbedLanguages.contains(_language)
                      ? _language
                      : 'plain',
                  isDense: true,
                  style: TextStyle(fontSize: 13, color: od.textPrimary),
                  items: [
                    for (final l in ['plain', ...kEmbedLanguages])
                      DropdownMenuItem(value: l, child: Text(l)),
                    if (!kEmbedLanguages.contains(_language) &&
                        _language != 'plain')
                      DropdownMenuItem(
                        value: _language,
                        child: Text(_language),
                      ),
                  ],
                  onChanged: (v) => setState(() => _language = v ?? 'plain'),
                ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(S.cancel),
              ),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: () => Navigator.pop(
                  context,
                  (language: _language, text: _code.text),
                ),
                child: Text(S.done),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _code,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: kMonoFallback,
                fontSize: 13,
                height: 1.5,
              ),
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.all(10),
                border: OutlineInputBorder(
                  borderSide: BorderSide(color: od.borderSubtle),
                ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        if (_isMermaid)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  border: Border.all(color: od.borderSubtle),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: MermaidPreview(source: _code.text, maxHeight: 500),
                ),
              ),
            ),
          )
        else if (_language != 'plain')
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  border: Border.all(color: od.borderSubtle),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SingleChildScrollView(
                  child: Text.rich(
                    CodeHighlighter(
                      keyword: od.accent,
                      string: const Color(0xFF2F9E44),
                      comment: od.textTertiary,
                      number: od.danger,
                    ).highlight(
                      _code.text,
                      _language,
                      TextStyle(
                        fontFamily: 'monospace',
                        fontFamilyFallback: kMonoFallback,
                        fontSize: 13,
                        height: 1.5,
                        color: od.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
