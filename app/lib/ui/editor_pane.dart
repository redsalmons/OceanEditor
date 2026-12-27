import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:oceandiary_core/oceandiary_core.dart';

import '../controller.dart';
import '../l10n.dart';
import '../io/note_exporter.dart';
import '../theme.dart';
import 'diary_editor.dart';
import 'mail_account_dialog.dart';

class EditorPane extends StatefulWidget {
  const EditorPane({super.key, required this.controller, required this.showBack, required this.onBack});
  final AppController controller;

  /// True in the single-stack (phone) layout: back button and keyboard-attached toolbar.
  final bool showBack;
  final VoidCallback onBack;

  @override
  State<EditorPane> createState() => _EditorPaneState();
}

class _EditorPaneState extends State<EditorPane> {
  final TextEditingController _title = TextEditingController();
  final FocusNode _titleFocus = FocusNode();
  final FocusNode _bodyFocus = FocusNode();
  String? _loadedId;
  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    _title.dispose();
    c.removeListener(_sync);
    _titleFocus.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  /// Pulls external changes (selection, sync results, checklist toggles) into the text fields, never while typing.
  void _sync() {
    final Map<String, dynamic>? n = c.current;
    if (n == null) return;
    final bool newNote = n['dairy_id'] != _loadedId;
    if (newNote || c.saveState == SaveState.saved) {
      if (_title.text != n['title']) _title.text = n['title'] as String;
    }
    if (newNote) {
      _loadedId = n['dairy_id'] as String;
      if ((n['title'] as String).isEmpty && n['placeholder'] != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _titleFocus.requestFocus());
      }
    }
  }

  // ---- folder / tags ---------------------------------------------------------------------------------------------
  /// Desktop shows a modal dialog; mobile pushes a full-screen page.
  Future<String?> _prompt({required String title, required String hint, required String initial, required String okLabel, String? clearLabel, List<String> suggestions = const <String>[]}) {
    final bool mobile = Platform.isAndroid || Platform.isIOS;
    final Widget w = _PromptDialog(title: title, hint: hint, initial: initial, okLabel: okLabel, clearLabel: clearLabel, suggestions: suggestions, page: mobile);
    if (mobile) {
      return Navigator.of(context).push<String>(MaterialPageRoute<String>(builder: (_) => w));
    }
    return showDialog<String>(context: context, builder: (BuildContext ctx) => w);
  }

  Future<void> _editFolder(Map<String, dynamic> n) async {
    final String? result = await _prompt(title: S.notebooks, hint: S.folderHint, initial: n['folder'] as String, okLabel: S.ok, clearLabel: S.removeFromNotebook, suggestions: c.folders);
    if (result != null) c.updateMeta(folder: result);
  }

  Future<void> _addTag(Map<String, dynamic> n) async {
    final String? result = await _prompt(title: S.addTag, hint: S.tagHint, initial: '', okLabel: S.add);
    if (result == null || result.isEmpty) return;
    final String tag = result.startsWith('#') ? result.substring(1) : result;
    final List<String> tags = (n['tags'] as List<dynamic>).cast<String>();
    if (tag.isNotEmpty && !tags.contains(tag)) c.updateMeta(tags: <String>[...tags, tag]);
  }

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return ListenableBuilder(
      listenable: c,
      builder: (BuildContext context, Widget? _) {
        final Map<String, dynamic>? n = c.current;
        if (n == null) return const SizedBox.shrink();
        final bool placeholder = n['placeholder'] == true;
        final bool deleted = n['deleted'] == true;
        final bool readOnly = placeholder || deleted;
        return ColoredBox(
          color: od.bgCanvas,
          child: Column(children: <Widget>[
            _TopBar(note: n, showBack: widget.showBack, onBack: widget.onBack, controller: c),
            Divider(height: 1, color: od.borderSubtle),
            _Banners(note: n, controller: c),
            Expanded(
              child: placeholder ? const SizedBox.shrink() : DiaryEditor(
                key: ValueKey(n['dairy_id']), body: n['body'] as String,
                focusNode: _bodyFocus, readOnly: readOnly,
                onChanged: (body) {
                  if (c.selectedId == n['dairy_id']) c.edit(body: body);
                },
                documentBuilder: (body) => ValueListenableBuilder<double>(
                valueListenable: c.textWidth,
                builder: (BuildContext context, double width, Widget? _) => Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width),
                  child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                            const SizedBox(height: 16),
                            TextField(
                              controller: _title,
                              focusNode: _titleFocus,
                              readOnly: readOnly,
                              onChanged: (String v) => c.edit(title: v),
                              onSubmitted: (_) => _bodyFocus.requestFocus(),
                              textInputAction: TextInputAction.next,
                              keyboardType: TextInputType.text,
                              style: TextStyle(fontSize: widget.showBack ? 24 : 32, fontWeight: FontWeight.w700, height: 1.3),
                              decoration: InputDecoration(
                                hintText: S.titleHint,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                contentPadding: EdgeInsets.zero,
                                hintStyle: TextStyle(color: od.textTertiary),
                              ),
                            ),
                            const SizedBox(height: 4),
                            _MetaRow(note: n, readOnly: readOnly, onFolder: () => _editFolder(n), onAddTag: () => _addTag(n), onRemoveTag: (String t) => c.updateMeta(tags: (n['tags'] as List<dynamic>).cast<String>().where((String x) => x != t).toList())),
                            const SizedBox(height: 8),
                            Expanded(child: body),
                            _LinksPanel(controller: c, id: n['dairy_id'] as String),
                          ]),
                        ),
                ),
                ),
                ),
              ),
            ),
            _StatusBar(note: n, controller: c),
          ]),
        );
      },
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.note, required this.showBack, required this.onBack, required this.controller});
  final Map<String, dynamic> note;
  final bool showBack;
  final VoidCallback onBack;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final bool deleted = note['deleted'] == true;
    final bool placeholder = note['placeholder'] == true;
    final String folder = note['folder'] as String;
    final String title = (note['title'] as String).isEmpty ? S.untitled : note['title'] as String;
    return SizedBox(
      height: 48,
      child: Row(children: <Widget>[
        if (showBack) TextButton.icon(onPressed: onBack, icon: const Icon(Icons.arrow_back_ios_new, size: 14), label: Text(S.back)) else const SizedBox(width: 16),
        Expanded(
          child: Text(
            placeholder ? S.contentIncomplete : (folder.isEmpty ? title : '$folder / $title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: od.textSecondary),
          ),
        ),
        if (!placeholder) ...<Widget>[
          if (deleted) ...<Widget>[
            TextButton.icon(onPressed: () => controller.restoreNote(note['dairy_id'] as String), icon: const Icon(Icons.restore, size: 16), label: Text(S.restore)),
            TextButton.icon(
              onPressed: () {
                controller.purgeNote(note['dairy_id'] as String);
                if (showBack) onBack();
              },
              icon: Icon(Icons.delete_forever, size: 16, color: od.danger),
              label: Text(S.purge, style: TextStyle(color: od.danger)),
            ),
          ] else ...<Widget>[
            IconButton(
              tooltip: S.pin,
              icon: Icon(note['pinned'] == true ? Icons.push_pin : Icons.push_pin_outlined, size: 18, color: note['pinned'] == true ? od.accent : null),
              onPressed: () => controller.togglePin(note['dairy_id'] as String),
            ),
            MenuAnchor(
              builder: (_, MenuController menu, _) => IconButton(
                tooltip: S.more,
                icon: const Icon(Icons.more_horiz, size: 20),
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              ),
              menuChildren: <Widget>[
                SubmenuButton(
                  menuChildren: <Widget>[
                    for (final NoteExporter e in noteExporters)
                      MenuItemButton(onPressed: () => e.export(context, controller, note), child: Text(e.label)),
                  ],
                  child: Text(S.export),
                ),
                MenuItemButton(
                  onPressed: () {
                    controller.deleteNote(note['dairy_id'] as String);
                    if (showBack) onBack();
                  },
                  child: Text(S.moveToTrash, style: TextStyle(color: od.danger)),
                ),
              ],
            ),
          ],
        ],
        const SizedBox(width: 4),
      ]),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.note, required this.readOnly, required this.onFolder, required this.onAddTag, required this.onRemoveTag});
  final Map<String, dynamic> note;
  final bool readOnly;
  final VoidCallback onFolder, onAddTag;
  final void Function(String tag) onRemoveTag;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final String folder = note['folder'] as String;
    final List<String> tags = (note['tags'] as List<dynamic>).cast<String>();
    final TextStyle small = TextStyle(fontSize: 12, color: od.textSecondary);
    final String meta = <String>[
      if ((note['updated_at'] as int) > 0) formatTime(note['updated_at'] as int),
      S.charCount((note['body'] as String).characters.length),
    ].join(' · ');
    Widget chip(Widget child, {VoidCallback? onTap}) => InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: readOnly ? null : onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), border: Border.all(color: od.borderSubtle)),
            child: child,
          ),
        );
    return Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: <Widget>[
      Text(meta, style: TextStyle(fontSize: 12, color: od.textTertiary)),
      chip(Row(mainAxisSize: MainAxisSize.min, children: <Widget>[Icon(Icons.folder_outlined, size: 13, color: od.textSecondary), const SizedBox(width: 4), Text(folder.isEmpty ? S.unfiled : folder, style: small)]), onTap: onFolder),
      for (final String t in tags)
        chip(Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
          Text('#$t', style: small),
          if (!readOnly) ...<Widget>[const SizedBox(width: 4), InkWell(onTap: () => onRemoveTag(t), child: Icon(Icons.close, size: 12, color: od.textTertiary))],
        ])),
      if (!readOnly) chip(Row(mainAxisSize: MainAxisSize.min, children: <Widget>[Icon(Icons.add, size: 13, color: od.accent), const SizedBox(width: 2), Text(S.tag, style: TextStyle(fontSize: 12, color: od.accent))]), onTap: onAddTag),
    ]);
  }
}

class _Banners extends StatelessWidget {
  const _Banners({required this.note, required this.controller});
  final Map<String, dynamic> note;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final List<Widget> out = <Widget>[];
    Widget banner(IconData icon, String text, {String? action, VoidCallback? onAction, Color? color}) => Container(
          width: double.infinity,
          color: (color ?? od.accent).withValues(alpha: 0.10),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: <Widget>[
            Icon(icon, size: 16, color: color ?? od.accent),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
            if (action != null) TextButton(onPressed: onAction, child: Text(action)),
          ]),
        );

    switch (note['decrypt_state']) {
      case 'waiting_envelope':
        out.add(banner(Icons.hourglass_empty, S.bannerWaitingEnvelope));
      case 'waiting_chunks':
        out.add(banner(Icons.hourglass_empty, S.bannerWaitingChunks));
      case 'no_key':
        out.add(banner(Icons.key_off, S.bannerNoKey,
            action: S.requestHistory, onAction: controller.requestHistory, color: od.danger));
      case 'corrupt':
        out.add(banner(Icons.report_gmailerrorred, S.bannerCorrupt, color: od.danger));
    }
    if (note['conflict'] == true) {
      final bool mobile = Platform.isAndroid || Platform.isIOS;
      out.add(banner(
        Icons.call_split,
        mobile ? S.conflictMobile : S.conflictDesktop,
        action: mobile ? null : S.resolveConflict,
        onAction: mobile ? null : () => showConflictDialog(context, controller, note['dairy_id'] as String),
        color: od.danger,
      ));
    }
    if (note['deleted'] == true) out.add(banner(Icons.delete_outline, S.bannerDeleted, color: od.danger));
    return Column(children: out);
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.note, required this.controller});
  final Map<String, dynamic> note;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        // Toolbar strip sits left of the text column; the rest is usable.
        const double toolStrip = 48;
        final double maxWidth = (box.maxWidth - toolStrip).clamp(kDefaultTextWidth, double.infinity);
        final bool mobile = Platform.isAndroid || Platform.isIOS;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: <Widget>[
            if (!mobile) ...<Widget>[
              Tooltip(
                message: S.textWidth,
                child: Icon(Icons.width_normal_outlined, size: 14, color: od.textTertiary),
              ),
              SizedBox(
                width: 120,
                height: 20,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                  ),
                  child: ValueListenableBuilder<double>(
                    valueListenable: controller.textWidth,
                    builder: (BuildContext context, double width, Widget? _) => Slider(
                      key: const ValueKey('text-width-slider'),
                      min: kMinTextWidth,
                      max: maxWidth,
                      value: width.clamp(kMinTextWidth, maxWidth),
                      onChanged: (double v) => controller.textWidth.value = v,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            // Junk-folder findings are already reported by the banner under the search field;
            // only send/fetch failures warrant the status-bar alert.
            if (syncProblem(controller.status) case final SyncAlert alert when !alert.key.startsWith('junk:'))
              InkWell(
                key: const ValueKey('sync-alert'),
                onTap: () => showSyncAlertDialog(context, controller, alert),
                child: Text(alert.short, style: TextStyle(fontSize: 12, color: od.danger)),
              ),
          ]),
        );
      },
    );
  }
}

Future<void> showConflictDialog(BuildContext context, AppController c, String id) {
  final List<Map<String, dynamic>> versions = c.versions(id);
  final List<Map<String, dynamic>> heads = versions.where((Map<String, dynamic> v) => v['is_head'] == true).toList();
  // One lane per device (sender); its lane tip is that device's latest head.
  // versions is rev-descending, so the first head seen per sender is that device's newest.
  final Map<String, Map<String, dynamic>> bySender = <String, Map<String, dynamic>>{};
  for (final Map<String, dynamic> h in heads) {
    bySender.putIfAbsent(h['sender_serial_no'] as String, () => h);
  }
  final List<Map<String, dynamic>> tips = bySender.length >= 2 ? bySender.values.toList() : versions.take(2).toList();
  if (tips.length < 2) return Future<void>.value();
  return showDialog<void>(
    context: context,
    builder: (BuildContext ctx) => _ConflictMergeDialog(versions: versions, tips: tips, onResolve: (String title, String body) {
      c.resolveConflict(id, title: title, body: body);
    }),
  );
}

class _ConflictMergeDialog extends StatefulWidget {
  const _ConflictMergeDialog({required this.versions, required this.tips, required this.onResolve});
  // `versions` feeds the fork graph; `tips` are the branch-tip candidates the user picks between.
  final List<Map<String, dynamic>> versions, tips;
  final void Function(String title, String body) onResolve;

  @override
  State<_ConflictMergeDialog> createState() => _ConflictMergeDialogState();
}

class _ConflictMergeDialogState extends State<_ConflictMergeDialog> {
  // The version node the user picked — may be any revision on any device's lane.
  late Map<String, dynamic> _selV;
  final TextEditingController _title = TextEditingController();
  final TextEditingController _body = TextEditingController();

  @override
  void initState() {
    super.initState();
    _select(widget.tips[0]);
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _select(Map<String, dynamic> v) {
    setState(() {
      _selV = v;
      _title.text = v['title'] as String;
      _body.text = v['body'] as String;
    });
  }

  // DAG walk from a tip down through base_rev (same-sender parent preferred, as in head_shas).
  List<Map<String, dynamic>> _chain(Map<String, dynamic> tip) {
    final List<Map<String, dynamic>> chain = <Map<String, dynamic>>[tip];
    for (int guard = 0; guard < widget.versions.length; ++guard) {
      final int base = chain.last['base_rev'] as int;
      if (base <= 0) break;
      final Iterable<Map<String, dynamic>> atBase = widget.versions.where((Map<String, dynamic> v) => v['rev'] == base);
      if (atBase.isEmpty) break;
      chain.add(atBase.firstWhere((Map<String, dynamic> v) => v['sender_serial_no'] == chain.last['sender_serial_no'], orElse: () => atBase.first));
    }
    return chain;
  }

  // Revisions are keyed by rev+sender: devices number independently, so the same
  // logical base can appear as different map objects across chains.
  static String _revKey(Map<String, dynamic> v) => '${v['rev']}|${v['sender_serial_no']}';

  // Highest-rev node shared by every chain — the common base the tips diverged from.
  Map<String, dynamic>? _commonBase(List<List<Map<String, dynamic>>> chains) {
    if (chains.isEmpty) return null;
    final Set<String> shared = <String>{for (final Map<String, dynamic> v in chains.first) _revKey(v)};
    for (final List<Map<String, dynamic>> c in chains.skip(1)) {
      shared.retainAll(<String>{for (final Map<String, dynamic> v in c) _revKey(v)});
    }
    Map<String, dynamic>? best;
    for (final List<Map<String, dynamic>> c in chains) {
      for (final Map<String, dynamic> v in c) {
        if (shared.contains(_revKey(v)) && (best == null || (v['rev'] as int) > (best['rev'] as int))) best = v;
      }
    }
    return best;
  }


  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    // Full ancestry chains (for the common base) and per-device lanes (own revisions only).
    final List<List<Map<String, dynamic>>> chains = <List<Map<String, dynamic>>>[for (final Map<String, dynamic> t in widget.tips) _chain(t)];
    final Map<String, dynamic>? fork = _commonBase(chains);
    final List<List<Map<String, dynamic>>> lanes = <List<Map<String, dynamic>>>[
      for (int i = 0; i < chains.length; ++i)
        chains[i].where((Map<String, dynamic> v) => v['sender_serial_no'] == widget.tips[i]['sender_serial_no']).toList(),
    ];
    final Map<String, dynamic> tip = _selV;
    return Dialog(
      child: SizedBox(
        width: 980,
        height: 620,
        child: Column(children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(children: <Widget>[
              Expanded(child: Text(S.resolveConflictTitle, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
              Text(S.resolveConflictHint, style: TextStyle(fontSize: 12, color: od.textTertiary)),
            ]),
          ),
          Expanded(
            child: Row(children: <Widget>[
              // Git-style artery: lanes fan out from the shared base at the bottom;
              // every node is clickable and loads that revision into the editor.
              SizedBox(
                width: 280,
                child: _ArteryGraph(lanes: lanes, fork: fork, selV: _selV, onPick: _select, od: od),
              ),
              VerticalDivider(width: 1, color: od.borderSubtle),
              // Content of the tip the user picked in the graph.
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                    Text(
                      'rev ${tip['rev']} · ${(tip['sender_serial_no'] as String).substring(0, 14)}…${tip['is_visible'] == true ? S.currentVisible : ''}',
                      style: TextStyle(fontSize: 12, color: od.textTertiary),
                    ),
                    const SizedBox(height: 8),
                    Row(children: <Widget>[
                      TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(S.handleLater)),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: () {
                          try {
                            widget.onResolve(_title.text.trim(), _body.text);
                            Navigator.of(context).pop();
                          } on OceanCoreException catch (e) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${e.code}: ${e.message}')));
                          }
                        },
                        child: Text(S.adoptThisVersion),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    TextField(controller: _title, decoration: InputDecoration(hintText: S.titleHint, isDense: true), style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Expanded(
                      child: TextField(
                        controller: _body,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        decoration: const InputDecoration(border: OutlineInputBorder(), contentPadding: EdgeInsets.all(10)),
                        style: const TextStyle(fontSize: 13, height: 1.5),
                      ),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Single-line text prompt that owns (and disposes) its controller, so it is safe while the route animates out.
/// [page] renders it as a pushed full-screen page instead of a modal dialog (mobile).
class _PromptDialog extends StatefulWidget {
  const _PromptDialog({required this.title, required this.hint, required this.initial, required this.okLabel, this.clearLabel, this.suggestions = const <String>[], this.page = false});
  final String title, hint, initial, okLabel;
  final String? clearLabel;
  final List<String> suggestions;
  final bool page;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final TextEditingController _tc = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final Widget content = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      TextField(controller: _tc, autofocus: true, decoration: InputDecoration(hintText: widget.hint), onSubmitted: (String v) => Navigator.of(context).pop(v.trim())),
      if (widget.suggestions.isNotEmpty) ...<Widget>[
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: <Widget>[for (final String f in widget.suggestions) ActionChip(label: Text(f), onPressed: () => Navigator.of(context).pop(f))]),
      ],
    ]);
    if (widget.page) {
      return Scaffold(
        backgroundColor: od.bgCanvas,
        appBar: AppBar(
          title: Text(widget.title),
          centerTitle: false,
          titleSpacing: 0,
          backgroundColor: od.bgCanvas,
          actions: <Widget>[
            if (widget.clearLabel != null) TextButton(onPressed: () => Navigator.of(context).pop(''), child: Text(widget.clearLabel!)),
            TextButton(onPressed: () => Navigator.of(context).pop(_tc.text.trim()), child: Text(widget.okLabel)),
          ],
        ),
        body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: content)),
      );
    }
    return AlertDialog(
      title: Text(widget.title),
      content: content,
      actions: <Widget>[
        if (widget.clearLabel != null) TextButton(onPressed: () => Navigator.of(context).pop(''), child: Text(widget.clearLabel!)),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(S.cancel)),
        TextButton(onPressed: () => Navigator.of(context).pop(_tc.text.trim()), child: Text(widget.okLabel)),
      ],
    );
  }
}

/// Obsidian-style relations: outgoing [[links]] (click to open) and incoming backlinks.
class _LinksPanel extends StatefulWidget {
  const _LinksPanel({required this.controller, required this.id});
  final AppController controller;
  final String id;

  @override
  State<_LinksPanel> createState() => _LinksPanelState();
}

class _LinksPanelState extends State<_LinksPanel> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final AppController c = widget.controller;
    final List<Map<String, dynamic>> out = c.linksFor(widget.id);
    final List<Map<String, dynamic>> inn = c.backlinksFor(widget.id);
    if (out.isEmpty && inn.isEmpty) return const SizedBox.shrink();
    Widget chip(Map<String, dynamic> l, {required bool incoming}) {
      final bool found = l['found'] == true || incoming;
      final String label = incoming ? (l['title'] as String).isEmpty ? l['dairy_id'] as String : l['title'] as String : _outLabel(l);
      return ActionChip(
        label: Text(label, style: TextStyle(fontSize: 12, color: found ? od.textPrimary : od.textTertiary)),
        backgroundColor: od.bgSurface,
        side: BorderSide(color: od.borderSubtle),
        onPressed: found ? () => c.select(incoming ? l['dairy_id'] as String : l['dairy_id'] as String) : null,
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: od.bgSurface, borderRadius: BorderRadius.circular(10), border: Border.all(color: od.borderSubtle)),
      child: Column(children: <Widget>[
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(children: <Widget>[
              Icon(Icons.hub_outlined, size: 16, color: od.accent),
              const SizedBox(width: 8),
              Text(S.links, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(width: 8),
              Text('→${out.length}  ←${inn.length}', style: TextStyle(fontSize: 12, color: od.textTertiary)),
              const Spacer(),
              Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: od.textTertiary),
            ]),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              if (out.isNotEmpty) ...<Widget>[
                Text(S.linksTo, style: TextStyle(fontSize: 12, color: od.textTertiary)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: <Widget>[for (final Map<String, dynamic> l in out) chip(l, incoming: false)]),
              ],
              if (inn.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Text(S.mentionedBy, style: TextStyle(fontSize: 12, color: od.textTertiary)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: <Widget>[for (final Map<String, dynamic> l in inn) chip(l, incoming: true)]),
              ],
              const SizedBox(height: 8),
              Text(S.linksHint, style: TextStyle(fontSize: 11, color: od.textTertiary)),
            ]),
          ),
      ]),
    );
  }
}

String _outLabel(Map<String, dynamic> l) {
  if (l['found'] != true) return '[[${l['target']}]]';
  final String alias = l['alias'] as String;
  if (alias.isNotEmpty) return alias;
  final String t = l['title'] as String;
  return t.isEmpty ? l['dairy_id'] as String : t;
}

// Git-style artery graph: one lane per device fanning out from the shared base
// at the bottom. Nodes are the device's own revisions, newest on top; tapping a
// node loads that revision into the editor.
class _ArteryGraph extends StatelessWidget {
  const _ArteryGraph({required this.lanes, required this.fork, required this.selV, required this.onPick, required this.od});

  final List<List<Map<String, dynamic>>> lanes;
  final Map<String, dynamic>? fork;
  final Map<String, dynamic> selV;
  final void Function(Map<String, dynamic>) onPick;
  final OdTokens od;

  static const double _gap = 96, _nodeGap = 26, _topPad = 36, _rise = 46, _botPad = 48;
  static const List<Color> _colors = <Color>[
    Color(0xFF4DA3FF), Color(0xFFFF8C5A), Color(0xFF3ED6B0),
    Color(0xFFC792EA), Color(0xFFFFD166), Color(0xFF7FD8FF),
  ];

  Size get _size {
    int len = 0;
    for (final List<Map<String, dynamic>> l in lanes) {
      if (l.length > len) len = l.length;
    }
    final double w = lanes.length * _gap + 20;
    return Size(w < 280 ? 280 : w, _topPad + (len - 1) * _nodeGap + _rise + _botPad);
  }

  double _laneX(int i, double w) => w / 2 + (i - (lanes.length - 1) / 2.0) * _gap;

  // Position of node j in lane i (j == 0 is the newest/tip, drawn topmost).
  Offset _nodeAt(int i, int j, Size s) {
    final double baseY = s.height - _botPad;
    return Offset(_laneX(i, s.width), baseY - _rise - (lanes[i].length - 1 - j) * _nodeGap);
  }

  void _tap(TapUpDetails d, Size s) {
    for (int i = 0; i < lanes.length; ++i) {
      for (int j = 0; j < lanes[i].length; ++j) {
        if ((_nodeAt(i, j, s) - d.localPosition).distance <= 14) {
          onPick(lanes[i][j]);
          return;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final Size s = _size;
    return SingleChildScrollView(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: s.width,
          height: s.height,
          child: GestureDetector(
            onTapUp: (TapUpDetails d) => _tap(d, s),
            child: CustomPaint(
              size: s,
              painter: _ArteryPainter(lanes: lanes, fork: fork, selV: selV, od: od, colors: _colors, botPad: _botPad, nodeAt: _nodeAt),
            ),
          ),
        ),
      ),
    );
  }
}

class _ArteryPainter extends CustomPainter {
  _ArteryPainter({required this.lanes, required this.fork, required this.selV, required this.od, required this.colors, required this.botPad, required this.nodeAt});

  final List<List<Map<String, dynamic>>> lanes;
  final Map<String, dynamic>? fork;
  final Map<String, dynamic> selV;
  final OdTokens od;
  final List<Color> colors;
  final double botPad;
  final Offset Function(int lane, int node, Size size) nodeAt;

  void _label(Canvas c, String text, Offset at, bool strong, [Color? color]) {
    final TextPainter tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(fontSize: 11, fontWeight: strong ? FontWeight.w600 : FontWeight.w400, color: color ?? od.textSecondary)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double baseY = size.height - botPad;
    final Offset base = Offset(size.width / 2, baseY);
    final Paint line = Paint()
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    for (int i = 0; i < lanes.length; ++i) {
      final List<Map<String, dynamic>> lane = lanes[i];
      if (lane.isEmpty) continue;
      final Color col = colors[i % colors.length];
      final Offset newest = nodeAt(i, 0, size);
      final Offset oldest = nodeAt(i, lane.length - 1, size);

      final Path p = Path();
      if (fork != null) {
        // Fan out from the shared base up to this lane's oldest node.
        p.moveTo(base.dx, base.dy);
        p.cubicTo(base.dx, base.dy - 34, oldest.dx, oldest.dy + 30, oldest.dx, oldest.dy);
      } else {
        // No shared base: this lane's own start point on the bottom row.
        p.moveTo(oldest.dx, base.dy);
        p.lineTo(oldest.dx, oldest.dy);
        canvas.drawCircle(Offset(oldest.dx, base.dy), 5, Paint()..color = const Color(0xFF202028));
        canvas.drawCircle(Offset(oldest.dx, base.dy), 5, Paint()..color = col..style = PaintingStyle.stroke..strokeWidth = 2);
      }
      p.lineTo(newest.dx, newest.dy);
      canvas.drawPath(p, line..color = col);

      // Nodes: paint oldest first so tip/selected nodes stay on top.
      for (int j = lane.length - 1; j >= 0; --j) {
        final Map<String, dynamic> v = lane[j];
        final Offset c = nodeAt(i, j, size);
        final bool tip = j == 0, sel = identical(selV, v);
        if (sel) canvas.drawCircle(c, 11, Paint()..color = col..style = PaintingStyle.stroke..strokeWidth = 1.5);
        canvas.drawCircle(c, tip ? 8 : 4.5, Paint()..color = sel ? od.danger : col);
        if (tip) canvas.drawCircle(c, 3.5, Paint()..color = const Color(0xFF202028));
        _label(canvas, 'rev ${v['rev']}', c + const Offset(13, -7), tip || sel);
      }

      // Sender label above the lane tip.
      final String snd = lane.first['sender_serial_no'] as String;
      _label(canvas, '${snd.substring(0, snd.length > 8 ? 8 : snd.length)}…${lane.first['is_visible'] == true ? ' (visible)' : ''}', Offset(newest.dx - 24, newest.dy - 28), false, col);
    }

    if (fork != null) {
      // Shared base ring — the convergence point.
      canvas.drawCircle(base, 9, Paint()..color = const Color(0xFF202028));
      canvas.drawCircle(base, 9, Paint()..color = colors.first..style = PaintingStyle.stroke..strokeWidth = 2);
      _label(canvas, '${S.commonBase} rev ${fork!['rev']}', Offset(base.dx - 34, base.dy + 15), false);
    }
  }

  @override
  bool shouldRepaint(_ArteryPainter old) => !identical(old.selV, selV);
}
