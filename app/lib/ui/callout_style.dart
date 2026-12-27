import 'package:flutter/material.dart';

import '../l10n.dart';

/// Shared Obsidian callout support: marker parsing and the alias→style map.
/// Marker grammar: `[!type]` optionally followed by `+`/`-` and a title.
const calloutMarker = r'^\[!(\w+)\]([+-]?)\s*(.*)$';
final calloutMarkerRe = RegExp(calloutMarker);

const calloutDanger = Color(0xFFE03131);
const calloutRed = Color(0xFFC92A2A);
const calloutGreen = Color(0xFF2F9E44);
const calloutTeal = Color(0xFF0C8599);
const calloutBlue = Color(0xFF1971C2);
const calloutYellow = Color(0xFFF08C00);
const calloutPurple = Color(0xFF9C36B5);
const calloutGray = Color(0xFF868E96);

/// Obsidian callout aliases → (color, icon); unknown types fall back to note.
const calloutStyles = <String, (Color, IconData)>{
  'note': (calloutGray, Icons.sticky_note_2_outlined),
  'abstract': (calloutTeal, Icons.notes),
  'summary': (calloutTeal, Icons.notes),
  'tldr': (calloutTeal, Icons.notes),
  'info': (calloutBlue, Icons.info_outline),
  'todo': (calloutBlue, Icons.checklist),
  'tip': (calloutTeal, Icons.lightbulb_outline),
  'hint': (calloutTeal, Icons.lightbulb_outline),
  'important': (calloutTeal, Icons.priority_high),
  'success': (calloutGreen, Icons.check_circle_outline),
  'check': (calloutGreen, Icons.check_circle_outline),
  'done': (calloutGreen, Icons.check_circle_outline),
  'question': (calloutYellow, Icons.help_outline),
  'help': (calloutYellow, Icons.help_outline),
  'faq': (calloutYellow, Icons.help_outline),
  'warning': (calloutYellow, Icons.warning_amber_outlined),
  'caution': (calloutYellow, Icons.warning_amber_outlined),
  'attention': (calloutYellow, Icons.warning_amber_outlined),
  'failure': (calloutRed, Icons.cancel_outlined),
  'fail': (calloutRed, Icons.cancel_outlined),
  'missing': (calloutRed, Icons.cancel_outlined),
  'danger': (calloutDanger, Icons.bolt_outlined),
  'error': (calloutDanger, Icons.error_outline),
  'bug': (calloutRed, Icons.bug_report_outlined),
  'example': (calloutPurple, Icons.format_list_bulleted),
  'quote': (calloutGray, Icons.format_quote),
  'cite': (calloutGray, Icons.format_quote),
};

(Color, IconData) calloutStyle(String type) =>
    calloutStyles[type.toLowerCase()] ??
    (calloutGray, Icons.sticky_note_2_outlined);

/// Obsidian's canonical callout types (aliases above parse too); labels are
/// localized for the toolbar menu.
const _calloutTypeKeys = <String>[
  'note', 'abstract', 'info', 'todo', 'tip', 'success',
  'question', 'warning', 'failure', 'danger', 'bug', 'example', 'quote',
];
List<(String, String)> get calloutTypes =>
    <(String, String)>[for (int i = 0; i < _calloutTypeKeys.length; i++) (_calloutTypeKeys[i], S.calloutLabels[i])];
