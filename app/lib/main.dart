import 'dart:ui' show AppExitResponse;

import 'package:appflowy_editor/appflowy_editor.dart' show AppFlowyEditorLocalizations;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'controller.dart';
import 'l10n.dart';
import 'theme.dart';
import 'ui/home_page.dart';

void main({AppController? controller, Locale? locale}) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(OceanDiaryApp(controller: controller, locale: locale));
}

class OceanDiaryApp extends StatefulWidget {
  const OceanDiaryApp({super.key, this.controller, this.locale});

  /// Injected by tests; defaults to a controller on the platform data directory and secure store.
  final AppController? controller;

  /// Injected by tests to pin the UI language; null follows the system locale.
  final Locale? locale;

  @override
  State<OceanDiaryApp> createState() => _OceanDiaryAppState();
}

class _OceanDiaryAppState extends State<OceanDiaryApp> {
  late final AppController controller = widget.controller ?? AppController();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    S.lang = S.resolveLang(widget.locale ?? WidgetsBinding.instance.platformDispatcher.locale);
    WidgetsBinding.instance.platformDispatcher.onLocaleChanged = () {
      if (widget.locale != null) return;
      final String next = S.resolveLang(WidgetsBinding.instance.platformDispatcher.locale);
      if (next != S.lang) setState(() => S.lang = next);
    };
    controller.init();
    // Desktop close (Windows WM_CLOSE) ends the process without dispose(); persist the debounced edit first.
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        controller.flushPending();
        return AppExitResponse.exit;
      },
      onHide: controller.flushPending,
      onPause: controller.flushPending,
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) => MaterialApp(
        title: S.appName,
        locale: S.zh ? const Locale('zh') : const Locale('en'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          AppFlowyEditorLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        debugShowCheckedModeBanner: false,
        themeMode: controller.themeMode,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: controller.fatalError != null
            ? _FatalScreen(
                message: controller.fatalError!,
                onSetAside: controller.orphanedDb == null ? null : controller.setAsideOrphanedDb,
              )
            : controller.ready
                ? HomePage(controller: controller)
                : const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
    );
  }
}

class _FatalScreen extends StatelessWidget {
  const _FatalScreen({required this.message, this.onSetAside});
  final String message;
  final Future<void> Function()? onSetAside;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(S.fatalTitle, style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 12),
                SelectableText(message),
                if (onSetAside != null) ...<Widget>[
                  const SizedBox(height: 20),
                  FilledButton(onPressed: onSetAside, child: Text(S.fatalSetAside)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
