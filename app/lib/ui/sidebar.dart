import 'package:flutter/material.dart';

import '../controller.dart';
import '../l10n.dart';
import '../theme.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.controller, required this.onNew, required this.onDevices, required this.onGraph, required this.onMail, required this.onUpgrade});
  final AppController controller;
  final VoidCallback onNew;
  final VoidCallback onDevices;
  final VoidCallback onGraph;
  final VoidCallback onMail;
  final VoidCallback onUpgrade;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final AppController c = controller;
    final bool plain = c.folderFilter == null && c.tagFilter == null;
    final bool inbox = c.filter == ListFilter.all && plain;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        Row(children: <Widget>[
            Image.asset('assets/tide-page.png', width: 32, height: 32, excludeFromSemantics: true),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text(S.appName, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                GestureDetector(
                  onTap: () {
                    Scaffold.of(context).closeDrawer();
                    onDevices();
                  },
                  child: Text(
                    S.sendQueueShort((c.status['outbox_unsent'] as num? ?? 0).toInt()),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: od.textTertiary),
                  ),
                ),
              ]),
            ),
            if (c.pro)
              IconButton(
                tooltip: S.mailConfig,
                iconSize: 18,
                icon: Icon(Icons.alternate_email, color: od.textSecondary),
                onPressed: () {
                  Scaffold.of(context).closeDrawer();
                  onMail();
                },
              ),
          ]),
        const SizedBox(height: 14),
        SizedBox(
          height: 40,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: od.accent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            onPressed: () {
              Scaffold.of(context).closeDrawer();
              onNew();
            },
            icon: const Icon(Icons.add, size: 18),
            label: Text(S.newNote),
          ),
        ),
        const SizedBox(height: 12),
        _Item(icon: Icons.notes, label: S.allNotes, trailing: '${c.allCount}', selected: inbox, onTap: () => _go(context, () => c.setFilter(ListFilter.all))),
        _Item(icon: Icons.star_outline, label: S.pinned, trailing: c.pinnedCount > 0 ? '${c.pinnedCount}' : null, selected: c.filter == ListFilter.pinned && plain, onTap: () => _go(context, () => c.setFilter(ListFilter.pinned))),
        _Item(icon: Icons.checklist, label: S.todos, trailing: c.todoCount > 0 ? '${c.todoCount}' : null, selected: c.filter == ListFilter.todos && plain, onTap: () => _go(context, () => c.setFilter(ListFilter.todos))),
        _Item(icon: Icons.calendar_month, label: S.calendar, selected: c.filter == ListFilter.calendar, onTap: () => _go(context, () => c.setFilter(ListFilter.calendar))),
        _Item(icon: Icons.account_tree_outlined, label: S.graph, onTap: () {
          Scaffold.of(context).closeDrawer();
          onGraph();
        }),
        if (c.pro)
          _Item(icon: Icons.devices, label: S.devices, trailing: c.pendingDevices > 0 ? S.pendingApproval(c.pendingDevices) : null, danger: c.pendingDevices > 0, onTap: () {
            Scaffold.of(context).closeDrawer();
            onDevices();
          })
        else
          _Item(icon: Icons.workspace_premium_outlined, label: S.upgradeTitle, onTap: () {
            Scaffold.of(context).closeDrawer();
            onUpgrade();
          }),
        if (c.unfiledCount > 0 || c.folders.isNotEmpty) ...<Widget>[
          _Section(S.notebooks),
          if (c.unfiledCount > 0)
            _Item(icon: Icons.folder_off_outlined, label: S.unfiled, trailing: '${c.unfiledCount}', selected: c.folderFilter != null && c.folderFilter!.isEmpty && plain, onTap: () => _go(context, () => c.setFilter(ListFilter.all, folder: ''))),
          _FolderTree(
            paths: c.folders,
            selected: c.folderFilter,
            countOf: c.folderCount,
            onSelect: (String path) => _go(context, () => c.setFilter(ListFilter.all, folder: path)),
          ),
        ],
        if (c.tags.isNotEmpty) ...<Widget>[
          _Section(S.tags),
          Wrap(spacing: 6, runSpacing: 6, children: <Widget>[
            for (final String t in c.tags)
              ActionChip(
                label: Text('#$t', style: const TextStyle(fontSize: 12)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: od.borderSubtle)),
                backgroundColor: c.tagFilter == t ? od.bgActive : Colors.transparent,
                onPressed: () => _go(context, () => c.setFilter(ListFilter.all, tag: t)),
              ),
          ]),
        ],
        const SizedBox(height: 12),
        Divider(color: od.borderSubtle),
        _Item(
          icon: switch (c.themeMode) { ThemeMode.light => Icons.light_mode, ThemeMode.dark => Icons.dark_mode, ThemeMode.system => Icons.brightness_auto },
          label: switch (c.themeMode) { ThemeMode.light => S.themeLight, ThemeMode.dark => S.themeDark, ThemeMode.system => S.themeSystem },
          onTap: () => c.setThemeMode(switch (c.themeMode) { ThemeMode.system => ThemeMode.light, ThemeMode.light => ThemeMode.dark, ThemeMode.dark => ThemeMode.system }),
        ),
        _Item(
          icon: Icons.delete_outline,
          label: S.trash,
          trailing: c.trashCount > 0 ? '${c.trashCount}' : null,
          danger: true,
          selected: c.filter == ListFilter.trash,
          onTap: () => _go(context, () => c.setFilter(ListFilter.trash)),
        ),
      ],
    );
  }

  void _go(BuildContext context, VoidCallback action) {
    action();
    Scaffold.of(context).closeDrawer();
  }
}

class _FolderNode {
  _FolderNode(this.name, this.path);
  final String name;
  final String path;
  final Map<String, _FolderNode> children = <String, _FolderNode>{};
  int count = 0;
}

/// Renders slash-separated folder paths ("work/proj") as an expandable tree; selecting a node includes its descendants.
class _FolderTree extends StatefulWidget {
  const _FolderTree({required this.paths, required this.selected, required this.countOf, required this.onSelect});
  final List<String> paths;
  final String? selected;
  final int Function(String path) countOf;
  final void Function(String path) onSelect;

  @override
  State<_FolderTree> createState() => _FolderTreeState();
}

class _FolderTreeState extends State<_FolderTree> {
  final Set<String> _expanded = <String>{};

  List<_FolderNode> get _roots {
    final _FolderNode root = _FolderNode('', '');
    for (final String p in widget.paths) {
      _FolderNode cur = root;
      final List<String> parts = p.split('/').where((String s) => s.isNotEmpty).toList();
      String prefix = '';
      for (final String part in parts) {
        prefix = prefix.isEmpty ? part : '$prefix/$part';
        cur = cur.children.putIfAbsent(part, () => _FolderNode(part, prefix));
      }
    }
    void fill(_FolderNode n) {
      n.count = widget.countOf(n.path);
      n.children.values.forEach(fill);
    }

    root.children.values.forEach(fill);
    return root.children.values.toList()..sort((_FolderNode a, _FolderNode b) => a.name.compareTo(b.name));
  }

  Widget _row(_FolderNode n, int depth) {
    final OdTokens od = context.od;
    final bool hasKids = n.children.isNotEmpty;
    final bool open = _expanded.contains(n.path);
    final bool sel = widget.selected == n.path || (widget.selected != null && widget.selected!.startsWith('${n.path}/'));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => widget.onSelect(n.path),
        child: Container(
          height: 34,
          padding: EdgeInsets.only(left: 8.0 + depth * 16),
          decoration: BoxDecoration(color: sel ? od.bgActive : Colors.transparent, borderRadius: BorderRadius.circular(8)),
          child: Row(children: <Widget>[
            SizedBox(
              width: 18,
              child: hasKids
                  ? InkWell(
                      onTap: () => setState(() => open ? _expanded.remove(n.path) : _expanded.add(n.path)),
                      child: Icon(open ? Icons.expand_more : Icons.chevron_right, size: 16, color: od.textTertiary),
                    )
                  : const SizedBox.shrink(),
            ),
            Icon(Icons.folder_outlined, size: 16, color: sel ? od.accent : od.textSecondary),
            const SizedBox(width: 8),
            Expanded(child: Text(n.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: sel ? od.textPrimary : od.textSecondary))),
            if (n.count > 0) Text('${n.count}', style: TextStyle(fontSize: 12, color: od.textTertiary)),
          ]),
        ),
      ),
      if (open) for (final _FolderNode k in n.children.values.toList()..sort((_FolderNode a, _FolderNode b) => a.name.compareTo(b.name))) _row(k, depth + 1),
    ]);
  }

  String? _autoSelected;

  @override
  Widget build(BuildContext context) {
    // Auto-expand ancestors once per selection change so the active folder becomes visible,
    // but let a later manual collapse stick (don't re-add on every build).
    if (widget.selected != _autoSelected) {
      _autoSelected = widget.selected;
      String? p = widget.selected;
      while (p != null && p.contains('/')) {
        p = p.substring(0, p.lastIndexOf('/'));
        _expanded.add(p);
      }
    }
    return Column(children: <Widget>[for (final _FolderNode n in _roots) _row(n, 0)]);
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
        child: Text(label, style: TextStyle(fontSize: 12, color: context.od.textTertiary)),
      );
}

class _Item extends StatelessWidget {
  const _Item({required this.icon, required this.label, required this.onTap, this.trailing, this.selected = false, this.danger = false});
  final IconData icon;
  final String label;
  final String? trailing;
  final bool selected;
  final bool danger;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final Color fg = danger ? od.danger : (selected ? od.accent : od.textSecondary);
    return Material(
      color: selected ? od.bgActive : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: od.bgHover,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(children: <Widget>[
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: TextStyle(fontSize: 14, color: selected ? od.textPrimary : fg))),
            if (trailing != null) Text(trailing!, style: TextStyle(fontSize: 12, color: danger ? od.danger : od.textTertiary)),
          ]),
        ),
      ),
    );
  }
}
