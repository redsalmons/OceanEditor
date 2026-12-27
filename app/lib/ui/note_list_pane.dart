import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import '../l10n.dart';
import '../theme.dart';

const double kSwipeSnap = 60;
const double kSwipeActionsWidth = 120;

/// A list row: either a section header or a note.
class _Entry {
  const _Entry.header(this.label) : note = null;
  const _Entry.note(this.note) : label = null;
  final String? label;
  final Map<String, dynamic>? note;
}

class NoteListPane extends StatefulWidget {
  const NoteListPane({
    super.key,
    required this.controller,
    required this.searchFocus,
    required this.showMenu,
    required this.singleStack,
    required this.onMenu,
    required this.onOpen,
    required this.onNew,
  });

  final AppController controller;
  final FocusNode searchFocus;
  final bool showMenu;
  final bool singleStack;
  final VoidCallback onMenu;
  final void Function(String id) onOpen;
  final VoidCallback onNew;

  @override
  State<NoteListPane> createState() => _NoteListPaneState();
}

class _NoteListPaneState extends State<NoteListPane> {
  String? _swipeOpenId;
  int _dismissedJunk = 0;
  late DateTime _calMonth = DateTime(DateTime.now().year, DateTime.now().month);

  AppController get c => widget.controller;

  String get _title {
    if (c.filter == ListFilter.trash) return S.trash;
    if (c.filter == ListFilter.pinned) return S.pinned;
    if (c.filter == ListFilter.todos) return S.todos;
    if (c.filter == ListFilter.calendar) {
      final DateTime? d = c.selectedDay;
      if (d == null) return S.calendar;
      return S.dateLabel(d.year, d.month, d.day);
    }
    if (c.folderFilter != null) return c.folderFilter!.isEmpty ? S.unfiled : c.folderFilter!;
    if (c.tagFilter != null) return '#${c.tagFilter}';
    return S.allNotes;
  }

  /// Date bucket for grouping: 今天 / 昨天 / 本周 / 本月 / 更早, keyed off the timestamp the current sort uses.
  String _bucket(Map<String, dynamic> n) {
    final int t = c.sortMode == SortMode.created ? ((n['created_at'] as int?) ?? 0) : (n['updated_at'] as int);
    if (t == 0) return S.earlier;
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    final DateTime now = DateTime.now();
    final int days = DateTime(now.year, now.month, now.day).difference(DateTime(dt.year, dt.month, dt.day)).inDays;
    if (days <= 0) return S.today;
    if (days == 1) return S.yesterday;
    if (days < 7) return S.thisWeek;
    if (dt.year == now.year && dt.month == now.month) return S.thisMonth;
    return S.earlier;
  }

  List<_Entry> _entries() {
    if (c.filter == ListFilter.trash) return <_Entry>[for (final Map<String, dynamic> n in c.notes) _Entry.note(n)];
    final bool groupByDate = c.sortMode != SortMode.title && c.filter != ListFilter.calendar;
    final List<Map<String, dynamic>> pinned = c.notes.where((Map<String, dynamic> n) => n['pinned'] == true).toList();
    final List<Map<String, dynamic>> rest = c.notes.where((Map<String, dynamic> n) => n['pinned'] != true).toList();
    final List<_Entry> out = <_Entry>[
      if (pinned.isNotEmpty) ...<_Entry>[_Entry.header(S.pin), for (final Map<String, dynamic> n in pinned) _Entry.note(n)],
    ];
    String? lastBucket;
    for (final Map<String, dynamic> n in rest) {
      if (groupByDate) {
        final String b = _bucket(n);
        if (b != lastBucket) {
          lastBucket = b;
          out.add(_Entry.header(b));
        }
      } else if (pinned.isNotEmpty && out.isNotEmpty && out.last.label == null) {
        // alphabetical or calendar: a single 时间流 header separates pinned from the rest
      }
      out.add(_Entry.note(n));
    }
    if (!groupByDate && pinned.isNotEmpty && rest.isNotEmpty) {
      // insert 时间流 header right after the pinned block
      final int idx = out.indexWhere((_Entry e) => e.note != null && e.note!['pinned'] != true);
      if (idx >= 0) out.insert(idx, _Entry.header(S.timeline));
    }
    return out;
  }

  Widget _sortMenu(OdTokens od) => PopupMenuButton<SortMode>(
        tooltip: S.sort,
        icon: const Icon(Icons.sort, size: 20),
        initialValue: c.sortMode,
        onSelected: c.setSortMode,
        itemBuilder: (_) => <PopupMenuEntry<SortMode>>[
          PopupMenuItem<SortMode>(value: SortMode.updated, child: Text(S.sortUpdated)),
          PopupMenuItem<SortMode>(value: SortMode.created, child: Text(S.sortCreated)),
          PopupMenuItem<SortMode>(value: SortMode.title, child: Text(S.sortTitle)),
        ],
      );

  Widget _syncButton() => c.syncing
      ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
      : IconButton(tooltip: S.syncNow, icon: const Icon(Icons.sync, size: 20), onPressed: c.syncNow);

  Widget _searchField(OdTokens od) => Padding(
        padding: EdgeInsets.fromLTRB(widget.singleStack ? 16 : 12, 6, widget.singleStack ? 16 : 12, 8),
        child: TextField(
          focusNode: widget.searchFocus,
          onChanged: c.setQuery,
          decoration: InputDecoration(
            isDense: true,
            hintText: widget.singleStack ? S.searchHintMobile : S.searchHintDesktop,
            prefixIcon: const Icon(Icons.search, size: 18),
          ),
        ),
      );

  /// Folder-scan finding: sits directly under the search field. Closing it dismisses only this
  /// detection; the next 5-minute scan that still finds stray mail raises a new generation and re-shows.
  Widget _junkBanner(OdTokens od) {
    if (!c.junkActive || c.junkGeneration <= _dismissedJunk) return const SizedBox.shrink();
    return Container(
      margin: EdgeInsets.fromLTRB(widget.singleStack ? 16 : 12, 0, widget.singleStack ? 16 : 12, 8),
      padding: const EdgeInsets.only(left: 12, right: 4, top: 6, bottom: 6),
      decoration: BoxDecoration(
        color: od.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: od.danger.withValues(alpha: 0.35)),
      ),
      child: Row(children: <Widget>[
        Icon(Icons.warning_amber_rounded, size: 16, color: od.danger),
        const SizedBox(width: 8),
        Expanded(child: Text(S.alertJunkShort(c.junkCount), style: TextStyle(fontSize: 13, color: od.textSecondary))),
        IconButton(
          tooltip: S.gotIt,
          icon: Icon(Icons.close, size: 16, color: od.textTertiary),
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() => _dismissedJunk = c.junkGeneration),
        ),
      ]),
    );
  }

  Widget _notice(OdTokens od) => c.notice == null
      ? const SizedBox.shrink()
      : MaterialBanner(
          backgroundColor: od.bgActive,
          content: Text(c.notice!, style: const TextStyle(fontSize: 13)),
          actions: <Widget>[TextButton(onPressed: c.dismissNotice, child: Text(S.gotIt))],
        );

  Widget _trashBar(OdTokens od) => c.filter == ListFilter.trash && c.notes.isNotEmpty
      ? Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.singleStack ? 16 : 12),
          child: Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _confirmEmpty(context),
              icon: Icon(Icons.delete_forever, size: 16, color: od.danger),
              label: Text(S.emptyTrash, style: TextStyle(color: od.danger)),
            ),
          ),
        )
      : const SizedBox.shrink();

  Future<void> _confirmEmpty(BuildContext context) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(S.emptyTrash),
        content: Text(S.emptyTrashConfirm),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(S.cancel)),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(S.deleteForever, style: TextStyle(color: ctx.od.danger))),
        ],
      ),
    );
    if (ok == true) c.emptyTrash();
  }

  Widget _card(Map<String, dynamic> n) {
    final String id = n['dairy_id'] as String;
    return NoteCard(
      note: n,
      selected: id == c.selectedId,
      swipeable: widget.singleStack,
      trash: c.filter == ListFilter.trash,
      syncing: c.syncing,
      swipeOpen: _swipeOpenId == id,
      onSwipeOpenChanged: (bool open) => setState(() => _swipeOpenId = open ? id : (_swipeOpenId == id ? null : _swipeOpenId)),
      onTap: () {
        if (_swipeOpenId != null) {
          setState(() => _swipeOpenId = null);
          return;
        }
        widget.onOpen(id);
      },
      onPin: () {
        setState(() => _swipeOpenId = null);
        c.togglePin(id);
      },
      onDelete: () {
        setState(() => _swipeOpenId = null);
        c.deleteNote(id);
      },
      onRestore: () {
        setState(() => _swipeOpenId = null);
        c.restoreNote(id);
      },
      onPurge: () {
        setState(() => _swipeOpenId = null);
        c.purgeNote(id);
      },
    );
  }

  Widget _sectionHeader(OdTokens od, String label) => Padding(
        padding: EdgeInsets.fromLTRB(widget.singleStack ? 4 : 8, 10, 8, 4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: od.borderSubtle)),
          child: Text(label, style: TextStyle(fontSize: 12, color: od.textTertiary, fontWeight: FontWeight.w600)),
        ),
      );

  Widget _fab(OdTokens od) => Positioned(
        right: 20,
        bottom: 20,
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: od.accent,
            borderRadius: BorderRadius.circular(26),
            boxShadow: const <BoxShadow>[BoxShadow(color: Color(0x1F000000), blurRadius: 24, offset: Offset(0, 8))],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(26),
            child: InkWell(
              borderRadius: BorderRadius.circular(26),
              onTap: widget.onNew,
              child: const Icon(Icons.add, color: Colors.white),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final DateTime? sel = c.selectedDay;
    if (c.filter == ListFilter.calendar && sel != null && (sel.year != _calMonth.year || sel.month != _calMonth.month)) {
      _calMonth = DateTime(sel.year, sel.month);
    }
    final List<_Entry> entries = _entries();
    final double hPad = widget.singleStack ? 16 : 8;
    final double gap = widget.singleStack ? 10 : 0;
    final Widget empty = Center(child: Text(c.query.isEmpty ? S.noNotes : S.noMatches, style: TextStyle(color: od.textTertiary)));

    Widget item(_Entry e, int i) {
      if (e.label != null) return _sectionHeader(od, e.label!);
      final bool nextIsNote = i + 1 < entries.length && entries[i + 1].note != null;
      return Padding(padding: EdgeInsets.only(bottom: nextIsNote ? gap : 0), child: _card(e.note!));
    }

    if (widget.singleStack) {
      return Stack(children: <Widget>[
        CustomScrollView(slivers: <Widget>[
          SliverPersistentHeader(
            pinned: true,
            delegate: _LargeTitleDelegate(
              title: '$_title (${c.notes.length})',
              leading: widget.showMenu ? IconButton(tooltip: S.menu, icon: const Icon(Icons.menu), onPressed: widget.onMenu) : null,
              trailing: <Widget>[_sortMenu(od), _syncButton()],
              tokens: od,
            ),
          ),
          if (c.filter == ListFilter.calendar) SliverToBoxAdapter(child: _MonthCalendar(controller: c, month: _calMonth, onMonth: (DateTime m) => setState(() => _calMonth = m))),
          SliverToBoxAdapter(child: Column(children: <Widget>[_searchField(od), _junkBanner(od), _notice(od), _trashBar(od)])),
          if (entries.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: empty)
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 88),
              sliver: SliverList.builder(itemCount: entries.length, itemBuilder: (BuildContext _, int i) => item(entries[i], i)),
            ),
        ]),
        _fab(od),
      ]);
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
        child: Row(children: <Widget>[
          if (widget.showMenu) IconButton(tooltip: S.menu, icon: const Icon(Icons.menu), onPressed: widget.onMenu),
          Expanded(child: Text('$_title (${c.notes.length})', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.2))),
          _sortMenu(od),
          _syncButton(),
        ]),
      ),
      _searchField(od),
      _junkBanner(od),
      _notice(od),
      _trashBar(od),
      if (c.filter == ListFilter.calendar) _MonthCalendar(controller: c, month: _calMonth, onMonth: (DateTime m) => setState(() => _calMonth = m)),
      Expanded(
        child: entries.isEmpty
            ? empty
            : ListView.builder(padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 24), itemCount: entries.length, itemBuilder: (BuildContext _, int i) => item(entries[i], i)),
      ),
    ]);
  }
}

/// Large 28px title that collapses into a 48px frosted-glass sticky bar once the list scrolls past 36px.
class _LargeTitleDelegate extends SliverPersistentHeaderDelegate {
  _LargeTitleDelegate({required this.title, required this.leading, required this.trailing, required this.tokens});

  final String title;
  final Widget? leading;
  final List<Widget> trailing;
  final OdTokens tokens;

  @override
  double get maxExtent => 88;

  @override
  double get minExtent => 48;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final double progress = (shrinkOffset / (maxExtent - minExtent)).clamp(0.0, 1.0);
    final double glass = (shrinkOffset / 36).clamp(0.0, 1.0);
    final Widget row = Row(crossAxisAlignment: CrossAxisAlignment.end, children: <Widget>[
      if (leading != null) leading! else const SizedBox(width: 16),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: lerpDouble(28, 17, progress),
              fontWeight: FontWeight.lerp(FontWeight.w700, FontWeight.w600, progress),
              letterSpacing: lerpDouble(-0.56, 0, progress),
              height: 1.2,
            ),
          ),
        ),
      ),
      ...trailing,
    ]);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16 * glass, sigmaY: 16 * glass),
        child: Container(
          decoration: BoxDecoration(
            color: Color.lerp(tokens.bgSurface, tokens.bgGlass, glass),
            border: Border(bottom: BorderSide(color: tokens.borderSubtle.withValues(alpha: tokens.borderSubtle.a * glass))),
          ),
          alignment: Alignment.bottomCenter,
          child: SizedBox(height: lerpDouble(maxExtent, minExtent, progress), child: row),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _LargeTitleDelegate old) => old.title != title || old.leading != leading || old.trailing.length != trailing.length || old.tokens != tokens;
}

class NoteCard extends StatefulWidget {
  const NoteCard({
    super.key,
    required this.note,
    required this.selected,
    required this.swipeable,
    required this.trash,
    required this.swipeOpen,
    required this.onSwipeOpenChanged,
    required this.onTap,
    required this.onPin,
    required this.onDelete,
    required this.onRestore,
    required this.onPurge,
    required this.syncing,
  });

  final Map<String, dynamic> note;
  final bool selected;
  final bool swipeable;
  final bool trash;
  final bool syncing;
  final bool swipeOpen;
  final ValueChanged<bool> onSwipeOpenChanged;
  final VoidCallback onTap, onPin, onDelete, onRestore, onPurge;

  @override
  State<NoteCard> createState() => _NoteCardState();
}

class _NoteCardState extends State<NoteCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final Map<String, dynamic> n = widget.note;
    final bool placeholder = n['placeholder'] == true;
    final bool pinned = n['pinned'] == true;
    final String title = (n['title'] as String).isEmpty ? (placeholder ? S.contentIncomplete : S.untitled) : n['title'] as String;
    final int total = n['todo_total'] as int, done = n['todo_done'] as int;
    final String decrypt = n['decrypt_state'] as String;
    final double radius = widget.swipeable ? 14 : 8;

    final Widget card = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: widget.selected ? od.bgActive : (widget.swipeable ? od.bgElevated : (_hover ? od.bgHover : Colors.transparent)),
        borderRadius: BorderRadius.circular(radius),
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          onTap: widget.onTap,
          child: Container(
            decoration: widget.swipeable ? BoxDecoration(borderRadius: BorderRadius.circular(radius), border: Border.all(color: od.borderSubtle)) : null,
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              Row(children: <Widget>[
                if (pinned) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.push_pin, size: 13, color: od.accent)),
                Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: widget.swipeable ? 16 : 15, fontWeight: FontWeight.w600))),
                if (!widget.swipeable && _hover && !placeholder) ...<Widget>[
                  if (widget.trash) ...<Widget>[
                    _MiniButton(icon: Icons.restore, tooltip: S.restore, onTap: widget.onRestore),
                    _MiniButton(icon: Icons.delete_forever, tooltip: S.purge, onTap: widget.onPurge, color: od.danger),
                  ] else ...<Widget>[
                    _MiniButton(icon: pinned ? Icons.push_pin : Icons.push_pin_outlined, tooltip: S.pin, onTap: widget.onPin),
                    _MiniButton(icon: Icons.delete_outline, tooltip: S.delete, onTap: widget.onDelete, color: od.danger),
                  ],
                ],
              ]),
              if ((n['summary'] as String).isNotEmpty) ...<Widget>[
                const SizedBox(height: 3),
                Text(n['summary'] as String, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, color: od.textSecondary, height: 1.35)),
              ],
              const SizedBox(height: 6),
              Row(children: <Widget>[
                Text(formatTime(n['updated_at'] as int), style: TextStyle(fontSize: 12, color: od.textTertiary)),
                const Spacer(),
                if (n['conflict'] == true) _Badge(label: S.conflict, color: od.danger),
                if (decrypt != 'ready') _Badge(label: _decryptLabel(decrypt), color: od.textTertiary),
                if (total > 0) _Badge(label: '$done/$total', color: od.textSecondary, filled: true),
                Padding(padding: const EdgeInsets.only(left: 6), child: _SyncIcon(state: n['sync_state'] as String, syncing: widget.syncing)),
              ]),
            ]),
          ),
        ),
      ),
    );

    if (!widget.swipeable || placeholder) {
      if (widget.selected && !widget.swipeable) {
        return Stack(children: <Widget>[
          card,
          Positioned(
            right: 0,
            top: 8,
            bottom: 8,
            child: Container(width: 2.5, decoration: BoxDecoration(color: od.accent, borderRadius: BorderRadius.circular(2))),
          ),
        ]);
      }
      return card;
    }
    return _SwipeReveal(
      radius: radius,
      open: widget.swipeOpen,
      onOpenChanged: widget.onSwipeOpenChanged,
      actions: widget.trash
          ? <_SwipeAction>[
              _SwipeAction(icon: Icons.restore, label: S.restore, color: od.accent, onTap: widget.onRestore),
              _SwipeAction(icon: Icons.delete_forever, label: S.purge, color: od.danger, onTap: widget.onPurge),
            ]
          : <_SwipeAction>[
              _SwipeAction(icon: pinned ? Icons.push_pin : Icons.push_pin_outlined, label: pinned ? S.unpin : S.pin, color: od.accent, onTap: widget.onPin),
              _SwipeAction(icon: Icons.delete_outline, label: S.delete, color: od.danger, onTap: widget.onDelete),
            ],
      child: card,
    );
  }
}

class _SwipeAction {
  const _SwipeAction({required this.icon, required this.label, required this.color, required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
}

/// Drag the card left: past 60px it snaps open and exposes a 120px action area (light haptic on snap); otherwise it springs back.
class _SwipeReveal extends StatefulWidget {
  const _SwipeReveal({required this.child, required this.actions, required this.open, required this.onOpenChanged, required this.radius});
  final Widget child;
  final List<_SwipeAction> actions;
  final bool open;
  final ValueChanged<bool> onOpenChanged;
  final double radius;

  @override
  State<_SwipeReveal> createState() => _SwipeRevealState();
}

class _SwipeRevealState extends State<_SwipeReveal> {
  double _dx = 0;
  bool _dragging = false;
  bool _crossed = false;

  @override
  void didUpdateWidget(covariant _SwipeReveal old) {
    super.didUpdateWidget(old);
    if (!_dragging) _dx = widget.open ? -kSwipeActionsWidth : 0;
  }

  @override
  void initState() {
    super.initState();
    _dx = widget.open ? -kSwipeActionsWidth : 0;
  }

  void _update(DragUpdateDetails d) {
    setState(() {
      _dx = (_dx + d.delta.dx).clamp(-kSwipeActionsWidth - 16, 0.0);
      final bool nowCrossed = _dx <= -kSwipeSnap;
      if (nowCrossed && !_crossed) HapticFeedback.lightImpact();
      _crossed = nowCrossed;
    });
  }

  void _end(DragEndDetails _) {
    final bool open = _dx <= -kSwipeSnap;
    setState(() {
      _dragging = false;
      _dx = open ? -kSwipeActionsWidth : 0;
    });
    widget.onOpenChanged(open);
  }

  @override
  Widget build(BuildContext context) {
    final double revealed = (-_dx).clamp(0, kSwipeActionsWidth);
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: Stack(children: <Widget>[
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerRight,
            child: Opacity(
              opacity: (revealed / kSwipeSnap).clamp(0.0, 1.0),
              child: SizedBox(
                width: kSwipeActionsWidth,
                child: Row(children: <Widget>[
                  for (final _SwipeAction a in widget.actions)
                    Expanded(
                      child: Material(
                        color: a.color,
                        child: InkWell(
                          onTap: a.onTap,
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: <Widget>[
                            Icon(a.icon, color: Colors.white, size: 20),
                            const SizedBox(height: 2),
                            Text(a.label, style: const TextStyle(color: Colors.white, fontSize: 11)),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: _update,
          onHorizontalDragEnd: _end,
          child: AnimatedContainer(
            duration: _dragging ? Duration.zero : const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            transform: Matrix4.translationValues(_dx, 0, 0),
            child: widget.child,
          ),
        ),
      ]),
    );
  }
}

String _decryptLabel(String s) => switch (s) {
      'waiting_envelope' => S.waitingKey,
      'waiting_chunks' => S.chunksMissing,
      'no_key' => S.noKey,
      'corrupt' => S.corrupted,
      _ => s,
    };

class _MiniButton extends StatelessWidget {
  const _MiniButton({required this.icon, required this.tooltip, required this.onTap, this.color});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        visualDensity: VisualDensity.compact,
        iconSize: 16,
        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
        padding: EdgeInsets.zero,
        icon: Icon(icon, color: color ?? context.od.textSecondary),
      );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color, this.filled = false});
  final String label;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
        decoration: BoxDecoration(color: filled ? context.od.bgHover : Colors.transparent, borderRadius: BorderRadius.circular(12), border: filled ? null : Border.all(color: color.withValues(alpha: 0.5))),
        child: Text(label, style: TextStyle(fontSize: 11, color: color)),
      );
}

class _SyncIcon extends StatelessWidget {
  const _SyncIcon({required this.state, required this.syncing});
  final String state;
  final bool syncing;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final (IconData, Color, String) v = switch ((state, syncing)) {
      ('pending' || 'partial', true) => (Icons.sync, od.accent, S.syncing),
      ('pending', false) => (Icons.cloud_upload_outlined, od.textTertiary, S.pendingSync),
      ('partial', false) => (Icons.cloud_sync_outlined, od.danger, S.partialSync),
      _ => (Icons.cloud_done, od.textTertiary, S.synced),
    };
    return Tooltip(message: v.$3, child: Icon(v.$1, size: 14, color: v.$2));
  }
}

/// Compact month grid for the 日历 filter: days with notes get a dot, tap a day to filter, arrows move months.
class _MonthCalendar extends StatelessWidget {
  const _MonthCalendar({required this.controller, required this.month, required this.onMonth});
  final AppController controller;
  final DateTime month;
  final ValueChanged<DateTime> onMonth;

  static List<String> get _weekdays => S.weekdays;

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    final AppController c = controller;
    final Set<String> daysWithNotes = <String>{
      for (final Map<String, dynamic> n in c.allNotes)
        if (((n['created_at'] as int?) ?? 0) > 0) DateTime.fromMillisecondsSinceEpoch(((n['created_at'] as int) * 1000)).toIso8601String().substring(0, 10),
    };
    final DateTime sel = c.selectedDay ?? DateTime.now();
    final DateTime first = DateTime(month.year, month.month);
    // Monday-first offset: DateTime.weekday is 1=Mon..7=Sun
    final int leadBlanks = first.weekday - 1;
    final int daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    String key(int d) {
      String two(int v) => v.toString().padLeft(2, '0');
      return '${month.year}-${two(month.month)}-${two(d)}';
    }

    Widget cell(int day, {bool outside = false}) {
      final bool isSel = !outside && sel.year == month.year && sel.month == month.month && sel.day == day;
      final bool hasNote = daysWithNotes.contains(key(day));
      final bool isToday = !outside && DateTime.now().year == month.year && DateTime.now().month == month.month && DateTime.now().day == day;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: outside ? null : () => c.setDay(DateTime(month.year, month.month, day)),
          child: Container(
            height: 38,
            margin: const EdgeInsets.all(1),
            decoration: BoxDecoration(color: isSel ? od.accent : Colors.transparent, borderRadius: BorderRadius.circular(8)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: <Widget>[
              Text('$day', style: TextStyle(fontSize: 13, color: outside ? od.textTertiary.withValues(alpha: 0.4) : (isSel ? Colors.white : (isToday ? od.accent : od.textPrimary)))),
              SizedBox(height: 2, child: hasNote && !isSel ? Container(width: 4, height: 4, decoration: BoxDecoration(color: od.accent, shape: BoxShape.circle)) : null),
            ]),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: od.bgSurface, borderRadius: BorderRadius.circular(12), border: Border.all(color: od.borderSubtle)),
      child: Column(children: <Widget>[
        Row(children: <Widget>[
          IconButton(tooltip: S.prevMonth, icon: const Icon(Icons.chevron_left, size: 20), onPressed: () => onMonth(DateTime(month.year, month.month - 1))),
          Expanded(child: Center(child: Text(S.monthLabel(month.year, month.month), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)))),
          IconButton(tooltip: S.backToToday, icon: const Icon(Icons.today_outlined, size: 18), onPressed: () {
            final DateTime t = DateTime.now();
            onMonth(DateTime(t.year, t.month));
            c.setDay(t);
          }),
          IconButton(tooltip: S.nextMonth, icon: const Icon(Icons.chevron_right, size: 20), onPressed: () => onMonth(DateTime(month.year, month.month + 1))),
        ]),
        Row(children: <Widget>[for (final String w in _weekdays) Expanded(child: Center(child: Text(w, style: TextStyle(fontSize: 12, color: od.textTertiary))))]),
        for (int w = 0; w < ((leadBlanks + daysInMonth + 6) ~/ 7); w++)
          Row(children: <Widget>[
            for (int i = 0; i < 7; i++)
              if (w * 7 + i < leadBlanks || w * 7 + i >= leadBlanks + daysInMonth)
                const Expanded(child: SizedBox(height: 38))
              else
                cell(w * 7 + i - leadBlanks + 1),
          ]),
      ]),
    );
  }
}
