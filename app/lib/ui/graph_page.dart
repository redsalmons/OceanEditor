import 'dart:math' as math;
import 'dart:typed_data' show Float64List;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../controller.dart';
import '../l10n.dart';
import '../theme.dart';

class _GNode {
  _GNode(this.id, this.title, this.folder, this.pinned);
  final String id, title, folder;
  final bool pinned;
  double x = 0, y = 0, vx = 0, vy = 0;
  int degree = 0;
}

class _GEdge {
  _GEdge(this.a, this.b, this.count);
  final _GNode a, b;
  final int count;
}

/// Obsidian-style graph of [[wikilinks]]: notes as nodes, resolved links as weighted edges.
class GraphPage extends StatefulWidget {
  const GraphPage({super.key, required this.controller, required this.onOpen});
  final AppController controller;

  /// Called after the page pops; selects the note (and pushes the editor on single-stack layouts).
  final void Function(String id) onOpen;

  @override
  State<GraphPage> createState() => _GraphPageState();
}

class _GraphPageState extends State<GraphPage> {
  List<_GNode> _nodes = <_GNode>[];
  List<_GEdge> _edges = <_GEdge>[];
  String? _hover;
  String? _focusId;
  Map<_GNode, (double, double)>? _savedPos;
  bool _ready = false;
  bool _fitted = false;
  late final TransformationController _tc = TransformationController();
  Size? _viewport;

  static const double _canvasSize = 1600;
  static const int _iterations = 260;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  void _load() {
    final Map<String, dynamic> g = widget.controller.core.noteGraph();
    final List<Map<String, dynamic>> rawNodes = (g['nodes'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final List<Map<String, dynamic>> rawEdges = (g['edges'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final Map<String, _GNode> byId = <String, _GNode>{
      for (final Map<String, dynamic> n in rawNodes)
        n['dairy_id'] as String: _GNode(
          n['dairy_id'] as String,
          n['title'] as String,
          n['folder'] as String,
          n['pinned'] == true,
        ),
    };
    _edges = <_GEdge>[
      for (final Map<String, dynamic> e in rawEdges)
        if (byId.containsKey(e['from']) && byId.containsKey(e['to']))
          _GEdge(byId[e['from']]!, byId[e['to']]!, e['count'] as int),
    ];
    _nodes = byId.values.toList();
    for (final _GEdge e in _edges) {
      e.a.degree++;
      e.b.degree++;
    }
    _layout(_nodes, _edges);
    _ready = true;
    if (mounted) setState(() {});
  }

  /// Fruchterman-Reingold-lite: pairwise repulsion + edge springs + weak gravity. Deterministic seed.
  void _layout(List<_GNode> nodes, List<_GEdge> edges) {
    final int n = nodes.length;
    if (n == 0) return;
    final double area = _canvasSize * _canvasSize;
    final double k = math.sqrt(area / math.max(1, n)) * 0.9;
    final math.Random rnd = math.Random(42);
    for (int i = 0; i < n; i++) {
      final double ang = rnd.nextDouble() * 2 * math.pi;
      final double r = rnd.nextDouble() * _canvasSize * 0.3;
      nodes[i].x = _canvasSize / 2 + r * math.cos(ang);
      nodes[i].y = _canvasSize / 2 + r * math.sin(ang);
    }
    final int iters = n > 300 ? 140 : _iterations;
    for (int it = 0; it < iters; it++) {
      final double t = it / iters;
      // repulsion
      for (int i = 0; i < n; i++) {
        for (int j = i + 1; j < n; j++) {
          final _GNode a = nodes[i], b = nodes[j];
          double dx = a.x - b.x, dy = a.y - b.y;
          double d2 = dx * dx + dy * dy;
          if (d2 < 1) {
            dx = rnd.nextDouble() - 0.5;
            dy = rnd.nextDouble() - 0.5;
            d2 = 1;
          }
          final double f = (k * k) / d2 * 0.5;
          final double d = math.sqrt(d2);
          final double fx = dx / d * f, fy = dy / d * f;
          a.vx += fx;
          a.vy += fy;
          b.vx -= fx;
          b.vy -= fy;
        }
      }
      // edge attraction
      for (final _GEdge e in edges) {
        final double dx = e.b.x - e.a.x, dy = e.b.y - e.a.y;
        final double d = math.max(1.0, math.sqrt(dx * dx + dy * dy));
        final double f = (d - k * 1.6) * 0.012 * (1 - t * 0.6);
        final double fx = dx / d * f, fy = dy / d * f;
        e.a.vx += fx;
        e.a.vy += fy;
        e.b.vx -= fx;
        e.b.vy -= fy;
      }
      // gravity to center + cooling
      final double temp = k * (1 - t) * 0.08 + 0.5;
      for (final _GNode nd in nodes) {
        nd.vx += (_canvasSize / 2 - nd.x) * 0.002;
        nd.vy += (_canvasSize / 2 - nd.y) * 0.002;
        final double v = math.sqrt(nd.vx * nd.vx + nd.vy * nd.vy);
        if (v > temp) {
          nd.vx = nd.vx / v * temp;
          nd.vy = nd.vy / v * temp;
        }
        nd.x += nd.vx;
        nd.y += nd.vy;
        nd.vx *= 0.6;
        nd.vy *= 0.6;
      }
    }
  }

  /// Ids within two hops of the focused node (its relations and their relations); null focus means everything.
  Set<String>? get _localIds {
    if (_focusId == null) return null;
    final Set<String> ids = <String>{_focusId!};
    Set<String> frontier = <String>{_focusId!};
    for (int depth = 0; depth < 2 && frontier.isNotEmpty; depth++) {
      final Set<String> next = <String>{};
      for (final _GEdge e in _edges) {
        if (frontier.contains(e.a.id)) next.add(e.b.id);
        if (frontier.contains(e.b.id)) next.add(e.a.id);
      }
      next.removeAll(ids);
      ids.addAll(next);
      frontier = next;
    }
    return ids;
  }

  /// Nodes/edges of the local view when a node is focused, otherwise the whole graph.
  List<_GNode> get _visibleNodes {
    final Set<String>? ids = _localIds;
    if (ids == null) return _nodes;
    return _nodes.where((_GNode nd) => ids.contains(nd.id)).toList();
  }

  List<_GEdge> get _visibleEdges {
    final Set<String>? ids = _localIds;
    if (ids == null) return _edges;
    return _edges
        .where((_GEdge e) => ids.contains(e.a.id) && ids.contains(e.b.id))
        .toList();
  }

  _GNode? _hit(Offset local) {
    _GNode? best;
    double bestD = 28;
    for (final _GNode nd in _visibleNodes) {
      final double d = math.sqrt(
        (nd.x - local.dx) * (nd.x - local.dx) +
            (nd.y - local.dy) * (nd.y - local.dy),
      );
      if (d < bestD) {
        bestD = d;
        best = nd;
      }
    }
    return best;
  }

  void _enterFocus(_GNode nd) {
    _savedPos = <_GNode, (double, double)>{
      for (final _GNode n in _nodes) n: (n.x, n.y),
    };
    _focusId = nd.id;
    _layout(_visibleNodes, _visibleEdges);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _fitBounds(_visibleNodes),
    );
  }

  void _exitFocus() {
    final Map<_GNode, (double, double)>? saved = _savedPos;
    if (saved != null) {
      for (final MapEntry<_GNode, (double, double)> e in saved.entries) {
        e.key.x = e.value.$1;
        e.key.y = e.value.$2;
      }
    }
    _savedPos = null;
    _focusId = null;
    _hover = null;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _fitView());
  }

  void _fitBounds(List<_GNode> nodes) {
    final Size? vp = _viewport;
    if (vp == null || nodes.isEmpty) return;
    double minX = double.infinity,
        minY = double.infinity,
        maxX = double.negativeInfinity,
        maxY = double.negativeInfinity;
    for (final _GNode nd in nodes) {
      minX = math.min(minX, nd.x);
      minY = math.min(minY, nd.y);
      maxX = math.max(maxX, nd.x);
      maxY = math.max(maxY, nd.y);
    }
    const double pad = 80;
    final double bw = math.max(1, maxX - minX + pad * 2);
    final double bh = math.max(1, maxY - minY + pad * 2);
    final double scale = (math.min(vp.width / bw, vp.height / bh) * 0.9).clamp(
      0.15,
      4.0,
    );
    final double cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
    final double tx = vp.width / 2 - scale * cx;
    final double ty = vp.height / 2 - scale * cy;
    _tc.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
  }

  void _openNode(_GNode nd) async {
    await Navigator.of(context).maybePop();
    widget.onOpen(nd.id);
  }

  void _fitView() {
    final Size? vp = _viewport;
    if (vp == null) return;
    final double scale = math.min(vp.width, vp.height) / _canvasSize * 0.92;
    final double tx = vp.width / 2 - scale * _canvasSize / 2;
    final double ty = vp.height / 2 - scale * _canvasSize / 2;
    _tc.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
  }

  @override
  Widget build(BuildContext context) {
    final OdTokens od = context.od;
    return Scaffold(
      backgroundColor: od.bgCanvas,
      appBar: AppBar(
        backgroundColor: od.bgSurface,
        foregroundColor: od.textPrimary,
        title: Text(S.graph),
        centerTitle: false,
        titleSpacing: 0,
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Text(
                _focusId == null
                    ? S.graphStats(_nodes.length, _edges.length)
                    : S.graphLocalStats(_visibleNodes.length),
                style: TextStyle(fontSize: 12, color: od.textTertiary),
              ),
            ),
          ),
          IconButton(
            tooltip: S.fitWindow,
            icon: const Icon(Icons.fit_screen, size: 20),
            onPressed: _fitView,
          ),
          IconButton(
            tooltip: S.refresh,
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => setState(_load),
          ),
        ],
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : _nodes.isEmpty
          ? Center(
              child: Text(S.noNotes, style: TextStyle(color: od.textTertiary)),
            )
          : LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!_fitted) {
                    _fitted = true;
                    _fitView();
                  }
                });
                _viewport = Size(box.maxWidth, box.maxHeight);
                return Stack(
                  children: <Widget>[
                    MouseRegion(
                      onHover: (PointerHoverEvent e) =>
                          _updateHover(e.localPosition),
                      cursor: _hover == null
                          ? SystemMouseCursors.basic
                          : SystemMouseCursors.click,
                      child: InteractiveViewer(
                        transformationController: _tc,
                        constrained: false,
                        boundaryMargin: const EdgeInsets.all(double.infinity),
                        minScale: 0.15,
                        maxScale: 4,
                        child: SizedBox(
                          width: _canvasSize,
                          height: _canvasSize,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (TapUpDetails d) {
                              final _GNode? nd = _hit(d.localPosition);
                              if (nd == null) {
                                if (_focusId != null) _exitFocus();
                                return;
                              }
                              if (_focusId != null || nd.degree == 0) {
                                _openNode(nd);
                              } else {
                                _enterFocus(nd);
                              }
                            },
                            child: CustomPaint(
                              painter: _GraphPainter(
                                nodes: _visibleNodes,
                                edges: _visibleEdges,
                                hover: _hover,
                                tokens: od,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_focusId != null)
                      Positioned(
                        top: 12,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Material(
                            elevation: 2,
                            borderRadius: BorderRadius.circular(20),
                            color: od.bgSurface,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.center_focus_strong,
                                    size: 16,
                                    color: od.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    S.onlyLinked,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: od.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  TextButton(
                                    onPressed: _exitFocus,
                                    child: Text(S.showAll),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
    );
  }

  void _updateHover(Offset local) {
    // The transform is uniform scale + translate only (pan/zoom, no rotation): invert it manually.
    final Float64List m = _tc.value.storage;
    final double scale = m[0] == 0 ? 1 : m[0];
    final Offset p = Offset(
      (local.dx - m[12]) / scale,
      (local.dy - m[13]) / scale,
    );
    final _GNode? nd = _hit(p);
    final String? id = nd?.id;
    if (id != _hover) setState(() => _hover = id);
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter({
    required this.nodes,
    required this.edges,
    required this.hover,
    required this.tokens,
  });
  final List<_GNode> nodes;
  final List<_GEdge> edges;
  final String? hover;
  final OdTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint edge = Paint()
      ..color = tokens.borderSubtle
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    for (final _GEdge e in edges) {
      if (e.count > 1) {
        edge.color = tokens.accent.withValues(
          alpha: 0.35 + 0.1 * (e.count - 1).clamp(0, 4),
        );
        edge.strokeWidth = 1.2 + 0.8 * (e.count - 1).clamp(0, 4);
      } else {
        edge.color = tokens.borderSubtle;
        edge.strokeWidth = 1.2;
      }
      canvas.drawLine(Offset(e.a.x, e.a.y), Offset(e.b.x, e.b.y), edge);
    }

    final TextPainter tp = TextPainter(textDirection: TextDirection.ltr);
    for (final _GNode nd in nodes) {
      final bool hot = nd.id == hover;
      final double r = nd.pinned ? 13 : 10;
      canvas.drawCircle(
        Offset(nd.x, nd.y),
        r + (hot ? 4 : 0),
        Paint()..color = tokens.accent.withValues(alpha: hot ? 0.25 : 0.10),
      );
      canvas.drawCircle(
        Offset(nd.x, nd.y),
        r,
        Paint()
          ..color = nd.pinned
              ? tokens.accent
              : tokens.textSecondary.withValues(alpha: 0.75),
      );
      if (hot) {
        canvas.drawCircle(
          Offset(nd.x, nd.y),
          r + 3,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = tokens.accent,
        );
      }
      final String label = nd.title.isEmpty
          ? S.untitled
          : (nd.title.length > 12 ? '${nd.title.substring(0, 12)}…' : nd.title);
      tp.text = TextSpan(
        text: label,
        style: TextStyle(
          fontSize: 11,
          color: hot ? tokens.textPrimary : tokens.textTertiary,
        ),
      );
      tp.layout();
      tp.paint(canvas, Offset(nd.x - tp.width / 2, nd.y + r + 3));
    }
  }

  @override
  bool shouldRepaint(covariant _GraphPainter old) =>
      old.hover != hover ||
      old.nodes != nodes ||
      old.edges != edges ||
      old.tokens != tokens;
}
