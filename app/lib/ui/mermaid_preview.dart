import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Pure-Dart renderer for the mermaid constructs OceanDiary embeds:
/// `mindmap` (indented tree) and `flowchart`/`graph` (A --> B edges).
/// Anything it cannot parse falls back to a plain source card.
class MermaidPreview extends StatelessWidget {
  const MermaidPreview({
    super.key,
    required this.source,
    this.maxHeight = 340,
  });

  final String source;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = TextStyle(fontSize: 12, color: theme.colorScheme.onSurface);
    final kind = MermaidDiagram.parse(source);
    if (kind == null) {
      return _SourceCard(source: source);
    }
    final layout = kind.layout(style);
    return LayoutBuilder(
      builder: (context, box) {
        final scale = math.min(1.0, box.maxWidth / layout.size.width);
        final child = SizedBox(
          width: layout.size.width,
          height: layout.size.height,
          child: Stack(
            children: [
              CustomPaint(
                size: layout.size,
                painter: _EdgePainter(
                  layout.edges,
                  theme.colorScheme.outline,
                ),
              ),
              for (final n in layout.nodes)
                Positioned(
                  left: n.rect.left,
                  top: n.rect.top,
                  width: n.rect.width,
                  height: n.rect.height,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: n.root
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.surface,
                      borderRadius: BorderRadius.circular(n.rounded ? 14 : 6),
                      border: Border.all(color: theme.colorScheme.outline),
                    ),
                    child: Text(
                      n.label,
                      style: style,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        );
        final scaled = scale >= 1.0
            ? child
            : Transform.scale(scale: scale, alignment: Alignment.topLeft, child: child);
        return Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: layout.size.width * scale,
                height: layout.size.height * scale,
                child: scaled,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.source});
  final String source;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Text(
        source,
        maxLines: 8,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: kMonoFallback,
          fontSize: 12,
        ),
      ),
    );
  }
}

/// Parsed diagram: either a tree (mindmap) or a directed graph (flowchart).
class MermaidDiagram {
  MermaidDiagram._(
    this.nodes,
    this.edges,
    this.rankOf,
    this.horizontal, {
    this.tree = false,
  });

  static MermaidDiagram? parse(String source) {
    final lines = source
        .split('\n')
        .map((l) => l.replaceAll('\t', '  '))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return null;
    final head = lines.first.trim().toLowerCase();
    if (head == 'mindmap' || head.startsWith('mindmap')) {
      return _parseMindmap(lines.sublist(1));
    }
    final flow = RegExp(r'^(?:flowchart|graph)\s*(td|tb|bt|lr|rl)?\s*$')
        .firstMatch(head);
    if (flow != null) {
      return _parseFlowchart(
        lines.sublist(1),
        horizontal: (flow[1] ?? 'td').startsWith('l') ||
            (flow[1] ?? '').startsWith('r'),
      );
    }
    return null;
  }

  final List<MermaidNode> nodes;
  final List<(int, int)> edges;
  final List<int> rankOf;
  final bool horizontal;

  /// True for `mindmap`: edges form a single rooted tree laid out left→right
  /// with parents centered on their children.
  final bool tree;

  static String _clean(String raw) {
    var t = raw.trim();
    final shape = RegExp(
      r'^\w*\s*(?:\(\(([^)]*)\)\)|\(([^)]*)\)|\[([^\]]*)\]|\{\{([^}]*)\}\}|\{([^}]*)\})',
    );
    final m = shape.firstMatch(t);
    if (m != null) {
      t = [for (var i = 1; i <= 5; i++) m[i]]
              .firstWhere((g) => g != null && g.isNotEmpty, orElse: () => t) ??
          t;
    }
    return t.replaceAll(RegExp(r'^[-*>]\s+'), '').replaceAll('"', '').trim();
  }

  static MermaidDiagram? _parseMindmap(List<String> lines) {
    final nodes = <MermaidNode>[];
    final edges = <(int, int)>[];
    final rankOf = <int>[];
    final stack = <(int, int)>[]; // (indent, nodeIndex)
    for (final line in lines) {
      final indent = line.length - line.trimLeft().length;
      final label = _clean(line);
      if (label.isEmpty) continue;
      final i = nodes.length;
      nodes.add(MermaidNode(label, root: i == 0));
      while (stack.isNotEmpty && stack.last.$1 >= indent) {
        stack.removeLast();
      }
      rankOf.add(stack.length);
      if (stack.isNotEmpty) edges.add((stack.last.$2, i));
      stack.add((indent, i));
    }
    if (nodes.isEmpty) return null;
    return MermaidDiagram._(nodes, edges, rankOf, true, tree: true);
  }

  static final _arrow = RegExp(r'\s*(?:-{2,}>|-{3,}|={2,}>|\.-+>)\s*');
  static final _nodePat = RegExp(
    r'^\s*([\w一-龥]+)\s*(?:(\()|\[|\{)?\s*([^\]\)\}]*)\s*(?:\)|\]|\})?\s*$',
  );

  static MermaidDiagram? _parseFlowchart(
    List<String> lines, {
    required bool horizontal,
  }) {
    final ids = <String, int>{};
    final nodes = <MermaidNode>[];
    final edges = <(int, int)>[];
    int id(String part) {
      final m = _nodePat.firstMatch(part);
      if (m == null) return -1;
      final key = m[1]!;
      final label = (m[3] ?? '').trim().isEmpty ? key : _clean(m[3]!);
      return ids.putIfAbsent(key, () {
        nodes.add(MermaidNode(label, rounded: m[2] == '('));
        return nodes.length - 1;
      });
    }

    for (final line in lines) {
      if (line.trimLeft().startsWith('%%') || line.contains('subgraph')) {
        continue;
      }
      final parts = line.split(_arrow);
      if (parts.length < 2) {
        final lone = id(line);
        if (lone >= 0 && !line.contains('--')) continue;
        continue;
      }
      for (var i = 0; i + 1 < parts.length; i++) {
        final a = id(parts[i]), b = id(parts[i + 1]);
        if (a >= 0 && b >= 0) edges.add((a, b));
      }
    }
    if (nodes.isEmpty) return null;

    final rankOf = List<int>.filled(nodes.length, 0);
    final incoming = List<int>.filled(nodes.length, 0);
    for (final e in edges) {
      incoming[e.$2]++;
    }
    var changed = true;
    var guard = nodes.length * 2;
    while (changed && guard-- > 0) {
      changed = false;
      for (final e in edges) {
        if (rankOf[e.$2] <= rankOf[e.$1]) {
          rankOf[e.$2] = rankOf[e.$1] + 1;
          changed = true;
        }
      }
    }
    return MermaidDiagram._(nodes, edges, rankOf, horizontal);
  }

  /// Node rects, labels and edge polylines in the diagram's own coordinate
  /// space — shared by the on-screen preview and the PDF text export.
  MermaidLayout layout(TextStyle style) {
    final painter = TextPainter(textDirection: TextDirection.ltr);
    final dims = [
      for (final n in nodes) () {
        painter.text = TextSpan(text: n.label, style: style);
        painter.layout(maxWidth: 160);
        return Size(
          math.min(painter.width + 24, 170),
          math.max(painter.height + 14, 30),
        );
      }(),
    ];

    final placed = List<Rect>.filled(nodes.length, Rect.zero);
    final edgeLines = <List<Offset>>[];
    const gapRank = 70.0, gapNode = 14.0, pad = 8.0;

    final maxRank = rankOf.fold(0, math.max);
    final rankExtent = List<double>.filled(maxRank + 1, 0);
    for (var i = 0; i < nodes.length; i++) {
      final extent = horizontal ? dims[i].width : dims[i].height;
      rankExtent[rankOf[i]] = math.max(rankExtent[rankOf[i]], extent);
    }
    final rankOffset = <double>[pad];
    for (var r = 1; r <= maxRank; r++) {
      rankOffset.add(rankOffset.last + rankExtent[r - 1] + gapRank);
    }

    if (tree) {
      // Mindmap: leaf nodes get sequential y slots; each parent is centered
      // on its children.
      final childrenOf = <int, List<int>>{};
      for (final e in edges) {
        childrenOf.putIfAbsent(e.$1, () => []).add(e.$2);
      }
      var y = pad;
      double place(int i) {
        final kids = childrenOf[i] ?? const <int>[];
        if (kids.isEmpty) {
          placed[i] = Rect.fromLTWH(
            rankOffset[rankOf[i]],
            y,
            dims[i].width,
            dims[i].height,
          );
          y += dims[i].height + gapNode;
          return placed[i].center.dy;
        }
        final centers = [for (final k in kids) place(k)];
        final cy = (centers.first + centers.last) / 2;
        placed[i] = Rect.fromLTWH(
          rankOffset[rankOf[i]],
          cy - dims[i].height / 2,
          dims[i].width,
          dims[i].height,
        );
        return cy;
      }

      place(0);
      for (var i = 0; i < nodes.length; i++) {
        if (placed[i] == Rect.zero) {
          placed[i] = Rect.fromLTWH(
            rankOffset[rankOf[i]],
            y,
            dims[i].width,
            dims[i].height,
          );
          y += dims[i].height + gapNode;
        }
      }
    } else if (horizontal) {
      // LR/RL flowchart: ranks are columns, members stack per column.
      for (var r = 0; r <= maxRank; r++) {
        var y = pad;
        for (var i = 0; i < nodes.length; i++) {
          if (rankOf[i] == r) {
            final d = dims[i];
            placed[i] = Rect.fromLTWH(
              rankOffset[r] + (rankExtent[r] - d.width) / 2,
              y,
              d.width,
              d.height,
            );
            y += d.height + gapNode;
          }
        }
      }
    } else {
      // TD/BT flowchart: ranks are rows, members spread horizontally and the
      // whole row is centered.
      var maxW = pad;
      for (var r = 0; r <= maxRank; r++) {
        var w = pad;
        for (var i = 0; i < nodes.length; i++) {
          if (rankOf[i] == r) w += dims[i].width + gapNode;
        }
        maxW = math.max(maxW, w);
      }
      for (var r = 0; r <= maxRank; r++) {
        var w = pad;
        for (var i = 0; i < nodes.length; i++) {
          if (rankOf[i] == r) w += dims[i].width + gapNode;
        }
        var x = (maxW - w) / 2 + pad;
        for (var i = 0; i < nodes.length; i++) {
          if (rankOf[i] == r) {
            final d = dims[i];
            placed[i] = Rect.fromLTWH(x, rankOffset[r], d.width, d.height);
            x += d.width + gapNode;
          }
        }
      }
    }

    var maxX = 0.0, maxY = 0.0;
    for (final r in placed) {
      maxX = math.max(maxX, r.right);
      maxY = math.max(maxY, r.bottom);
    }
    for (final e in edges) {
      final a = placed[e.$1], b = placed[e.$2];
      edgeLines.add([
        horizontal ? a.centerRight : a.bottomCenter,
        horizontal ? b.centerLeft : b.topCenter,
      ]);
    }
    return MermaidLayout(
      Size(maxX + pad, maxY + pad),
      [
        for (var i = 0; i < nodes.length; i++)
          MermaidPlaced(placed[i], nodes[i].label, nodes[i].root, nodes[i].rounded),
      ],
      edgeLines,
    );
  }
}

class MermaidNode {
  const MermaidNode(this.label, {this.root = false, this.rounded = false});
  final String label;
  final bool root, rounded;
}

class MermaidPlaced {
  const MermaidPlaced(this.rect, this.label, this.root, this.rounded);
  final Rect rect;
  final String label;
  final bool root, rounded;
}

/// Result of [MermaidDiagram.layout]: node placements plus edge polylines.
class MermaidLayout {
  const MermaidLayout(this.size, this.nodes, this.edges);
  final Size size;
  final List<MermaidPlaced> nodes;
  final List<List<Offset>> edges;
}

class _EdgePainter extends CustomPainter {
  const _EdgePainter(this.edges, this.color);
  final List<List<Offset>> edges;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    final fill = Paint()..color = color;
    for (final e in edges) {
      final a = e.first, b = e.last;
      final mid = Offset((a.dx + b.dx) / 2, a.dy);
      final path = Path()
        ..moveTo(a.dx, a.dy)
        ..cubicTo(mid.dx, mid.dy, mid.dx, b.dy, b.dx, b.dy);
      canvas.drawPath(path, paint);
      final angle = math.atan2(b.dy - mid.dy, b.dx - mid.dx);
      const s = 6.0;
      canvas.drawPath(
        Path()
          ..moveTo(b.dx, b.dy)
          ..lineTo(
            b.dx - s * math.cos(angle - 0.4),
            b.dy - s * math.sin(angle - 0.4),
          )
          ..lineTo(
            b.dx - s * math.cos(angle + 0.4),
            b.dy - s * math.sin(angle + 0.4),
          )
          ..close(),
        fill,
      );
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) => old.edges != edges || old.color != color;
}
