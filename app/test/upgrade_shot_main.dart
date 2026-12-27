import 'package:appflowy_editor/appflowy_editor.dart' show AppFlowyEditorLocalizations;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'package:oceandiary/controller.dart';
import 'package:oceandiary/l10n.dart';
import 'package:oceandiary/theme.dart';
import 'package:oceandiary/ui/upgrade_page.dart';

/// Temporary entrypoint for capturing the App Review screenshot of the Pro IAP:
/// renders [UpgradePage] alone with a non-initialized controller (no native core).
/// Run: flutter run -d <simulator> -t test/upgrade_shot_main.dart
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  S.lang = S.resolveLang(const Locale('en'));
  runApp(MaterialApp(
    locale: const Locale('en'),
    supportedLocales: const <Locale>[Locale('zh'), Locale('en')],
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppFlowyEditorLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.light),
    home: UpgradePage(controller: AppController()),
  ));
}
