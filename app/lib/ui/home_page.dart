import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import '../l10n.dart';
import '../theme.dart';
import 'devices_page.dart';
import 'graph_page.dart';
import 'mail_account_dialog.dart';
import 'mail_account_page.dart';
import 'upgrade_page.dart';
import 'editor_pane.dart';
import 'note_list_pane.dart';
import 'sidebar.dart';

const double kDesktopWide = 1024;
const double kTablet = 768;

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final FocusNode _searchFocus = FocusNode();
  double _listWidth = 300;
  bool _navCollapsed = false;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_showAlert);
  }

  @override
  void dispose() {
    c.removeListener(_showAlert);
    _searchFocus.dispose();
    super.dispose();
  }

  /// Quota, rejection and login problems pop up once; the status bar keeps showing them.
  /// Junk-folder findings use the banner under the search field instead of a dialog.
  void _showAlert() {
    final SyncAlert? alert = c.pendingAlert;
    if (alert == null || !mounted) return;
    c.clearAlert();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showSyncAlertDialog(context, c, alert);
    });
  }

  void _openDevices() {
    if (!c.pro) return _openUpgrade();
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => DevicesPage(controller: c)));
  }

  void _openMail() {
    if (!c.pro) return _openUpgrade();
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => MailAccountPage(controller: c)));
  }

  void _openUpgrade() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => UpgradePage(controller: c)));
  }

  void _openGraph(bool singleStack) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            GraphPage(controller: c, onOpen: (id) => _open(id, singleStack)),
      ),
    );
  }

  Future<void> _newNote(bool singleStack) async {
    c.newNote();
    if (singleStack) await _pushEditor();
  }

  Future<void> _pushEditor() async {
    final search = await Navigator.of(context).push(
      MaterialPageRoute<bool>(
        builder: (routeContext) => CallbackShortcuts(
          // The route sits above HomePage, so HomePage's shortcuts do not reach it; keep note shortcuts working inside the editor.
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
                c.newNote,
            const SingleActivator(LogicalKeyboardKey.keyN, control: true):
                c.newNote,
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
                c.flushPending,
            const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                c.flushPending,
            const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
                Navigator.pop(routeContext, true),
            const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
                Navigator.pop(routeContext, true),
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              body: SafeArea(
                child: EditorPane(
                  controller: c,
                  showBack: true,
                  onBack: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    c.leaveEditor();
    if (mounted && search == true) _searchFocus.requestFocus();
  }

  Future<void> _open(String id, bool singleStack) async {
    c.select(id);
    if (singleStack) await _pushEditor();
  }

  Map<ShortcutActivator, VoidCallback> _bindings(bool singleStack) {
    void search() => _searchFocus.requestFocus();
    void create() => _newNote(singleStack);
    void save() => c.flushPending();
    return <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true): search,
      const SingleActivator(LogicalKeyboardKey.keyK, control: true): search,
      const SingleActivator(LogicalKeyboardKey.keyN, meta: true): create,
      const SingleActivator(LogicalKeyboardKey.keyN, control: true): create,
      const SingleActivator(LogicalKeyboardKey.keyS, meta: true): save,
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): save,
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (BuildContext context, Widget? _) => LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final wide = box.maxWidth >= kDesktopWide;
          final singleStack = box.maxWidth < kTablet;
          final od = context.od;
          final sidebar = Sidebar(
            controller: c,
            onNew: () => _newNote(singleStack),
            onDevices: _openDevices,
            onGraph: () => _openGraph(singleStack),
            onMail: _openMail,
            onUpgrade: _openUpgrade,
          );
          final list = NoteListPane(
            controller: c,
            searchFocus: _searchFocus,
            showMenu: !wide,
            singleStack: singleStack,
            onMenu: () => _scaffoldKey.currentState?.openDrawer(),
            onOpen: (id) => _open(id, singleStack),
            onNew: () => _newNote(singleStack),
          );
          final body = singleStack
              ? list
              : Row(
                  children: [
                    if (wide) ...[
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeInOut,
                        width: _navCollapsed ? 0 : 240,
                        clipBehavior: Clip.hardEdge,
                        decoration: BoxDecoration(color: od.bgSurface),
                        child: OverflowBox(
                          maxWidth: 240,
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 240,
                            child: ColoredBox(color: od.bgSurface, child: sidebar),
                          ),
                        ),
                      ),
                      if (!_navCollapsed) VerticalDivider(width: 1, color: od.borderSubtle),
                    ],
                    SizedBox(
                      width: _listWidth,
                      child: ColoredBox(color: od.bgSurface, child: list),
                    ),
                    MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragUpdate: (d) => setState(
                          () => _listWidth = (_listWidth + d.delta.dx).clamp(
                            260,
                            380,
                          ),
                        ),
                        child: SizedBox(
                          width: 6,
                          child: VerticalDivider(
                            width: 6,
                            color: od.borderSubtle,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        children: [
                          if (wide)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: IconButton(
                                tooltip: _navCollapsed ? S.expandNav : S.collapseNav,
                                icon: Icon(
                                  _navCollapsed ? Icons.menu : Icons.menu_open,
                                  size: 20,
                                ),
                                onPressed: () => setState(
                                  () => _navCollapsed = !_navCollapsed,
                                ),
                              ),
                            ),
                          Expanded(
                            child: c.selectedId == null
                                ? Center(
                                    child: Text(
                                      S.selectOrCreate,
                                      style: TextStyle(color: od.textTertiary),
                                    ),
                                  )
                                : EditorPane(
                                    controller: c,
                                    showBack: false,
                                    onBack: () {},
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
          return CallbackShortcuts(
            bindings: _bindings(singleStack),
            child: Focus(
              autofocus: true,
              child: Scaffold(
                key: _scaffoldKey,
                drawerEdgeDragWidth: 28,
                drawer: wide
                    ? null
                    : Drawer(
                        width: 280,
                        backgroundColor: od.bgSurface,
                        child: SafeArea(child: sidebar),
                      ),
                body: SafeArea(child: body),
              ),
            ),
          );
        },
      ),
    );
  }
}
