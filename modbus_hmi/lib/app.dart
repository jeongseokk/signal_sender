import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';

part 'main_logic.dart';

// Shared app UI. Data structures and mock Modbus logic live in main_logic.dart.

class FlowApp extends StatelessWidget {
  const FlowApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Modbus Flow Editor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF6366F1),
      ),
      home: const FlowEditorPage(),
    );
  }
} //FlowApp() --> MaterialApp --> FlowEditorPage

// ========================= Data Model =========================
// ========================= Page =========================
class FlowEditorPage extends StatefulWidget {
  const FlowEditorPage({super.key});
  @override
  State<FlowEditorPage> createState() => _FlowEditorPageState();
}

class _FlowEditorPageState extends State<FlowEditorPage> {
  final Map<String, FlowNode> nodes = {};
  final Set<FlowEdge> edges = {};
  final GlobalKey _canvasKey = GlobalKey();
  final TransformationController _transformationController =
      TransformationController();
  bool _isDraggingNode = false;
  bool _didSetInitialMobileViewport = false;
  bool _isFlowRunning = false;
  bool _cancelFlowRequested = false;
  String _loopMode = 'count';
  int _loopCount = 3;
  Timer? _JointTimer;
  bool _JointReading = false;
  MockModbus? _JointClient;
  final Map<String, Socket> _socketConnections = {};

  @override
  void initState() {
    super.initState();
    _seedSample();
  }

  @override
  void dispose() {
    _stopJointPolling();
    _closeAllSockets();
    _transformationController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didSetInitialMobileViewport || !_isMobileLayout(context)) {
      return;
    }
    _didSetInitialMobileViewport = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _transformationController.value = Matrix4.identity()
        ..translateByDouble(-220.0, -40.0, 0.0, 1.0)
        ..scaleByDouble(1.15, 1.15, 1.0, 1.0);
    });
  }

  void _seedSample() {
    nodes['n0'] = FlowNode(
      id: 'n0',
      type: NodeType.start,
      pos: const Offset(320, 80),
    );
    nodes['n1'] = FlowNode(
      id: 'n1',
      type: NodeType.connect,
      pos: const Offset(560, 80),
      params: {'ip': '192.168.137.100', 'port': 502},
    );
    nodes['n2'] = FlowNode(
      id: 'n2',
      type: NodeType.readReg,
      pos: const Offset(820, 40),
      params: {'addr': 100, 'count': 2},
    );
    nodes['n3'] = FlowNode(
      id: 'n3',
      type: NodeType.writeReg,
      pos: const Offset(820, 180),
      params: {'addr': 200},
    );
    nodes['n4'] = FlowNode(
      id: 'n4',
      type: NodeType.end,
      pos: const Offset(1100, 110),
    );
    nodes['n5'] = FlowNode(
      id: 'n5',
      type: NodeType.socket,
      pos: const Offset(820, 40),
      params: {'ip': '192.168.137.100', 'port': 502},
    );

    edges.addAll({
      FlowEdge(fromId: 'n0', toId: 'n1'),
      FlowEdge(fromId: 'n1', toId: 'n2'),
      FlowEdge(fromId: 'n2', toId: 'n3'),
      FlowEdge(fromId: 'n3', toId: 'n4'),
      FlowEdge(fromId: 'n4', toId: 'n5'),
    });
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = _isMobileLayout(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Modbus Flow (Drag & Drop + Port-to-Port)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep),
            onPressed: () => setState(() => edges.clear()),
            tooltip: '모든 연결 삭제',
          ),
          TextButton.icon(
            onPressed: _showLoopSettingsDialog,
            icon: const Icon(Icons.repeat_rounded),
            label: Text(_loopMode == 'infinite' ? 'Inf' : 'x$_loopCount'),
          ),
          if (_isFlowRunning)
            IconButton(
              icon: const Icon(Icons.stop_circle_outlined),
              onPressed: _requestStopFlow,
              tooltip: '반복 실행 중지',
            ),
          IconButton(
            icon: const Icon(Icons.play_arrow),
            onPressed: _runFlow,
            tooltip: '실행',
          ),
        ],
      ),
      body: isMobile
          ? _buildCanvas()
          : Row(
              children: [
                _buildPalette(),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Stack(
                    children: [
                      _buildCanvas(),
                      Positioned(
                        right: 16,
                        bottom: 16,
                        child: Container(
                          width: 200,
                          height: 160,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade300),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black26,
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: CustomPaint(
                              painter: _MiniMapPainter(
                                nodes: nodes.values.toList(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
      floatingActionButton: isMobile
          ? FloatingActionButton.extended(
              onPressed: _showAddNodeSheet,
              icon: const Icon(Icons.add),
              label: const Text('노드 추가'),
            )
          : null,
    );
  }

  // ========================= Left Palette =========================
  Widget _buildPalette() {
    Widget item(NodeType t, IconData ic, String label, Color c) {
      print('[Palette] Creating draggable item: $label (type: $t)');
      return Draggable<NodeType>(
        data: t,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        onDragStarted: () {
          print('[Palette] Drag started for: $label');
        },
        onDraggableCanceled: (velocity, offset) {
          print(
            '[Palette] Drag canceled for: $label at offset: $offset, velocity: $velocity',
          );
        },
        onDragEnd: (details) {
          print(
            '[Palette] Drag ended for: $label at offset: ${details.offset}, wasAccepted: ${details.wasAccepted}',
          );
        },
        feedback: SizedBox(
          width: 196,
          child: Material(
            color: Colors.transparent,
            child: _paletteTile(ic, label, c, dragging: true),
          ),
        ),
        childWhenDragging: Opacity(
          opacity: 0.5,
          child: _paletteTile(ic, label, c),
        ),
        child: _paletteTile(ic, label, c),
      );
    }

    return Container(
      width: 220,
      color: const Color(0xFFF5F6FA),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: [
          const Text(
            '모듈 팔레트',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          ..._paletteEntries.map(
            (entry) => item(entry.type, entry.icon, entry.label, entry.color),
          ),
          const SizedBox(height: 20),
          const Text(
            '모듈을 드래그해서 캔버스에 놓으세요.',
            style: TextStyle(fontSize: 12, color: Colors.black54),
          ),
        ],
      ),
    );
  }

  Widget _paletteTile(
    IconData ic,
    String label,
    Color c, {
    bool dragging = false,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: dragging ? c.withOpacity(.15) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withOpacity(.45)),
        boxShadow: dragging
            ? null
            : const [
                BoxShadow(
                  blurRadius: 10,
                  spreadRadius: -8,
                  offset: Offset(0, 10),
                  color: Colors.black26,
                ),
              ],
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: c.withOpacity(.15),
            child: Icon(ic, color: c, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  // ========================= Canvas =========================
  Widget _buildCanvas() {
    return LayoutBuilder(
      builder: (context, constraints) {
        print('[Canvas] Building canvas with constraints: $constraints');
        return DragTarget<NodeType>(
          onWillAcceptWithDetails: (details) {
            print(
              '[Canvas] Will accept: ${details.data} at offset: ${details.offset}',
            );
            return true;
          },
          onAcceptWithDetails: (details) {
            print(
              '[Canvas] Accept triggered! Type: ${details.data}, offset: ${details.offset}',
            );

            WidgetsBinding.instance.addPostFrameCallback((_) {
              final box =
                  _canvasKey.currentContext?.findRenderObject() as RenderBox?;
              print('[Canvas] RenderBox found: ${box != null}');
              if (box != null && box.hasSize) {
                final local = box.globalToLocal(details.offset);
                print('[Canvas] Local position: $local');
                final id = 'n${DateTime.now().microsecondsSinceEpoch}';
                setState(() {
                  nodes[id] = FlowNode(
                    id: id,
                    type: details.data,
                    pos: local - const Offset(100, 50),
                  );
                });
                print(
                  '[Canvas] Created node: $id at position: ${nodes[id]?.pos}',
                );
              } else {
                print('[Canvas] RenderBox not ready, using fallback position');
                final id = 'n${DateTime.now().microsecondsSinceEpoch}';
                setState(() {
                  nodes[id] = FlowNode(
                    id: id,
                    type: details.data,
                    pos: const Offset(400, 300),
                  );
                });
              }
            });
          },
          onLeave: (data) {
            print('[Canvas] Drag left canvas area with data: $data');
          },
          builder: (context, candidateData, rejectedData) {
            if (candidateData.isNotEmpty) {
              print('[Canvas] Candidate data over canvas: $candidateData');
            }
            return SizedBox(
              width: constraints.maxWidth,
              height: constraints.maxHeight,
              child: Container(
                color: const Color(0xFFF7F7FB),
                child: InteractiveViewer(
                  transformationController: _transformationController,
                  minScale: 0.3,
                  maxScale: 3.0,
                  boundaryMargin: const EdgeInsets.all(5000),
                  constrained: false,
                  panEnabled: !_isDraggingNode,
                  scaleEnabled: true,
                  child: SizedBox(
                    width: 10000,
                    height: 8000,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.black, width: 2),
                      ),
                      child: Stack(
                        key: _canvasKey,
                        clipBehavior: Clip.none,
                        children: [
                          // Grid background
                          CustomPaint(
                            size: const Size(10000, 8000),
                            painter: _DotGridPainter(),
                          ),
                          // Connections
                          GestureDetector(
                            onTapDown: (details) =>
                                _onEdgeTap(details.localPosition),
                            child: CustomPaint(
                              size: const Size(10000, 8000),
                              painter: _EdgePainter(
                                nodes: nodes,
                                edges: edges.toList(),
                              ),
                            ),
                          ),
                          // Nodes
                          ...nodes.values.map((n) => _buildNode(n)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ========================= Node =========================
  Widget _buildNodeCard(FlowNode node, _NodeTheme theme, Size size) {
    final isMobile = _isMobileLayout(context);
    final headerHeight = isMobile ? 48.0 : 36.0;
    final titleSize = isMobile ? 15.0 : 14.0;
    final bodyTextSize = isMobile ? 14.0 : 13.0;
    return Container(
      width: size.width,
      height: size.height,
      decoration: BoxDecoration(
        color: theme.bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: node.statusColor ?? theme.border,
          width: node.statusColor != null ? 2 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            blurRadius: 18,
            spreadRadius: -10,
            offset: Offset(0, 16),
            color: Colors.black26,
          ),
        ],
      ),
      child: Column(
        children: [
          // header
          Container(
            height: headerHeight,
            decoration: BoxDecoration(
              color: theme.header,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(theme.icon, size: 18, color: theme.fgOnHeader),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _nodeTitle(node.type),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: titleSize,
                      fontWeight: FontWeight.w700,
                      color: theme.fgOnHeader,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: isMobile ? 36 : 28,
                    minHeight: isMobile ? 36 : 28,
                  ),
                  icon: Icon(
                    _isLoopEnabled(node)
                        ? Icons.repeat_on_rounded
                        : Icons.repeat_rounded,
                    size: isMobile ? 22 : 18,
                  ),
                  color: _isLoopEnabled(node)
                      ? const Color(0xFFEA580C)
                      : theme.fgOnHeader.withOpacity(0.7),
                  tooltip: _isLoopEnabled(node) ? '반복 구간에서 제외' : '반복 구간에 포함',
                  onPressed: node.type == NodeType.start
                      ? null
                      : () => _toggleLoopEnabled(node),
                ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: isMobile ? 36 : 28,
                    minHeight: isMobile ? 36 : 28,
                  ),
                  icon: Icon(Icons.play_circle_fill, size: isMobile ? 22 : 18),
                  color: theme.fgOnHeader,
                  tooltip: '이 모듈만 실행',
                  onPressed: () => _runSingleModule(node),
                ),
                if (isMobile)
                  PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    icon: Icon(
                      Icons.more_vert,
                      size: 22,
                      color: theme.fgOnHeader,
                    ),
                    onSelected: (value) {
                      switch (value) {
                        case 'disconnect':
                          _disconnectSocket(node);
                          break;
                        case 'delete':
                          _deleteNode(node);
                          break;
                      }
                    },
                    itemBuilder: (context) => [
                      if (node.type == NodeType.socket)
                        const PopupMenuItem<String>(
                          value: 'disconnect',
                          child: Text('소켓 연결 끊기'),
                        ),
                      const PopupMenuItem<String>(
                        value: 'delete',
                        child: Text('노드 삭제'),
                      ),
                    ],
                  ),
                if (!isMobile && node.type == NodeType.socket)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: BoxConstraints(
                      minWidth: isMobile ? 36 : 28,
                      minHeight: isMobile ? 36 : 28,
                    ),
                    icon: Icon(Icons.link_off, size: isMobile ? 22 : 18),
                    color: theme.fgOnHeader,
                    tooltip: '소켓 연결 끊기',
                    onPressed: () => _disconnectSocket(node),
                  ),
                if (!isMobile) _badge(theme.badgeText, theme.badgeColor),
              ],
            ),
          ),
          // body
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _paramSummary(node),
                      style: TextStyle(
                        fontSize: bodyTextSize,
                        color: Colors.black87,
                        height: 1.3,
                      ),
                    ),
                    if (node.status != null) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: (node.statusColor ?? Colors.grey).withOpacity(
                            0.15,
                          ),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          node.status!,
                          style: TextStyle(
                            fontSize: node.type == NodeType.Joint
                                ? (isMobile ? 16 : 15)
                                : bodyTextSize,
                            fontWeight: FontWeight.w700,
                            color: node.statusColor ?? Colors.grey,
                            height: node.type == NodeType.Joint ? 1.2 : 1.15,
                          ),
                          maxLines: node.type == NodeType.Joint ? 8 : 2,
                          overflow: node.type == NodeType.Joint
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                          softWrap: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNode(FlowNode node) {
    final theme = _nodeTheme(node.type);
    final isMobile = _isMobileLayout(context);
    final size = node.size;
    final portVisualSize = isMobile ? 30.0 : 16.0;
    final portHitArea = isMobile ? 52.0 : 16.0;
    final shellWidth = size.width + (portHitArea * 2);

    return Positioned(
      left: node.pos.dx - portHitArea,
      top: node.pos.dy,
      child: SizedBox(
        width: shellWidth,
        height: size.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: portHitArea,
              top: 0,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPressStart: isMobile
                    ? (details) => _showNodeActionsSheet(node)
                    : null,
                onPanStart: (details) {
                  print('[Node] Pan start: ${node.id} at pos=${node.pos}');
                  setState(() => _isDraggingNode = true);
                },
                onPanUpdate: (details) {
                  print(
                    '[Node] Pan update: ${node.id} delta=${details.delta}, current pos=${node.pos}',
                  );
                  setState(() {
                    node.pos = node.pos + details.delta;
                  });
                  print('[Node] New pos: ${node.pos}');
                },
                onPanEnd: (details) {
                  print('[Node] Pan end: ${node.id} final pos=${node.pos}');
                  setState(() => _isDraggingNode = false);
                },
                onPanCancel: () {
                  print('[Node] Pan cancel: ${node.id}');
                  setState(() => _isDraggingNode = false);
                },
                onTap: () {},
                onDoubleTap: () => _editNodeParams(node),
                onSecondaryTapDown: isMobile
                    ? null
                    : (details) =>
                          _showNodeMenu(context, node, details.globalPosition),
                child: MouseRegion(
                  cursor: SystemMouseCursors.move,
                  child: _buildNodeCard(node, theme, size),
                ),
              ),
            ),
            Positioned(
              left: portHitArea - (portVisualSize / 2),
              top: (size.height / 2) - (portHitArea / 2),
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: DragTarget<String>(
                  onWillAcceptWithDetails: (details) => details.data != node.id,
                  onAcceptWithDetails: (details) {
                    final fromId = details.data;
                    if (fromId != node.id) {
                      setState(() {
                        edges.add(FlowEdge(fromId: fromId, toId: node.id));
                      });
                    }
                  },
                  builder: (context, candidateData, rejectedData) {
                    final isHovering = candidateData.isNotEmpty;
                    return SizedBox(
                      width: portHitArea,
                      height: portHitArea,
                      child: Center(
                        child: Container(
                          width: portVisualSize,
                          height: portVisualSize,
                          decoration: BoxDecoration(
                            color: isHovering
                                ? const Color(0xFF22C55E).withOpacity(0.6)
                                : const Color(0xFF22C55E).withOpacity(0.2),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFF22C55E),
                              width: isHovering ? 3 : 2,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            Positioned(
              right: portHitArea - (portVisualSize / 2),
              top: (size.height / 2) - (portHitArea / 2),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Draggable<String>(
                  data: node.id,
                  dragAnchorStrategy: pointerDragAnchorStrategy,
                  feedback: SizedBox(
                    width: portHitArea,
                    height: portHitArea,
                    child: Center(
                      child: SizedBox(
                        width: portVisualSize,
                        height: portVisualSize,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xFF6366F1),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ),
                  childWhenDragging: SizedBox(
                    width: portHitArea,
                    height: portHitArea,
                    child: Center(
                      child: Container(
                        width: portVisualSize,
                        height: portVisualSize,
                        decoration: BoxDecoration(
                          color: const Color(0xFF6366F1).withOpacity(0.5),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFF6366F1),
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: _outPortVisual(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Port visual
  Widget _portCircle({required bool isInput}) {
    final isMobile = _isMobileLayout(context);
    final hitSize = isMobile ? 52.0 : 16.0;
    final visualSize = isMobile ? 30.0 : 16.0;
    return SizedBox(
      width: hitSize,
      height: hitSize,
      child: Center(
        child: Container(
          width: visualSize,
          height: visualSize,
          decoration: BoxDecoration(
            color: (isInput ? const Color(0xFF22C55E) : const Color(0xFF6366F1))
                .withOpacity(0.2),
            shape: BoxShape.circle,
            border: Border.all(
              color: isInput
                  ? const Color(0xFF22C55E)
                  : const Color(0xFF6366F1),
              width: isMobile ? 3 : 2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _outPortVisual() {
    return _portCircle(isInput: false);
  }

  // Remove a connection when the user taps near its line.
  void _onEdgeTap(Offset tapPos) {
    final threshold = _isMobileLayout(context) ? 24.0 : 10.0;
    FlowEdge? toRemove;

    for (final e in edges) {
      final a = nodes[e.fromId];
      final b = nodes[e.toId];
      if (a == null || b == null) continue;

      final p1 = a.pos + Offset(a.size.width, a.size.height / 2);
      final p2 = b.pos + Offset(0, b.size.height / 2);

      // Hit test against the rendered bezier segment with a relaxed threshold.
      if (_distanceToLineSegment(tapPos, p1, p2) < threshold) {
        toRemove = e;
        break;
      }
    }

    if (toRemove != null) {
      setState(() => edges.remove(toRemove));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('연결선이 삭제되었습니다.')));
    }
  }

  double _distanceToLineSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final ap = p - a;
    final proj =
        (ap.dx * ab.dx + ap.dy * ab.dy) / (ab.dx * ab.dx + ab.dy * ab.dy);
    final clamp = proj.clamp(0.0, 1.0);
    final closest = a + ab * clamp;
    return (p - closest).distance;
  }

  // ========================= Node Menu =========================
  Future<void> _showNodeMenu(
    BuildContext context,
    FlowNode node,
    Offset position,
  ) async {
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: [
        const PopupMenuItem(
          value: 'edit',
          child: Row(
            children: [
              Icon(Icons.edit, size: 18),
              SizedBox(width: 8),
              Text('매개변수 편집'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'disconnect',
          child: Row(
            children: [
              Icon(Icons.link_off, size: 18),
              SizedBox(width: 8),
              Text('모든 연결 해제'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'delete',
          child: Row(
            children: [
              Icon(Icons.delete, size: 18, color: Colors.red),
              SizedBox(width: 8),
              Text('노드 삭제', style: TextStyle(color: Colors.red)),
            ],
          ),
        ),
      ],
    );

    if (!mounted) return;

    switch (result) {
      case 'edit':
        _editNodeParams(node);
        break;
      case 'disconnect':
        setState(() {
          edges.removeWhere((e) => e.fromId == node.id || e.toId == node.id);
        });
        break;
      case 'delete':
        _deleteNode(node);
        break;
    }
  }

  Future<void> _showAddNodeSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              const Text(
                '추가할 노드를 선택하세요',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              ..._paletteEntries.map(
                (entry) => Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: entry.color.withOpacity(0.15),
                      child: Icon(entry.icon, color: entry.color),
                    ),
                    title: Text(entry.label),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _addNodeAtViewportCenter(entry.type);
                    },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showNodeActionsSheet(FlowNode node) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Wrap(
            children: [
              ListTile(
                leading: const Icon(Icons.edit),
                title: const Text('매개변수 편집'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _editNodeParams(node);
                },
              ),
              ListTile(
                leading: const Icon(Icons.link_off),
                title: const Text('모든 연결 해제'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  setState(() {
                    edges.removeWhere(
                      (e) => e.fromId == node.id || e.toId == node.id,
                    );
                  });
                },
              ),
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: const Text('노드 삭제', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _deleteNode(node);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  void _deleteNode(FlowNode node) {
    setState(() {
      edges.removeWhere((e) => e.fromId == node.id || e.toId == node.id);
      nodes.remove(node.id);
    });
  }

  void _addNodeAtViewportCenter(NodeType type) {
    final viewportSize = MediaQuery.sizeOf(context);
    final sceneCenter = _transformationController.toScene(
      Offset(viewportSize.width / 2, viewportSize.height / 2),
    );
    final id = 'n${DateTime.now().microsecondsSinceEpoch}';
    final size = _nodeBaseSize(type);
    setState(() {
      nodes[id] = FlowNode(
        id: id,
        type: type,
        pos: sceneCenter - Offset(size.width / 2, size.height / 2),
      );
    });
  }

  bool _isMobileLayout(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 900;

  Size _nodeBaseSize(NodeType type) {
    switch (type) {
      case NodeType.Joint:
        return const Size(380, 250);
      default:
        return const Size(260, 130);
    }
  }

  // ========================= Params Sheet =========================
  Future<void> _editNodeParams(FlowNode node) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ParamSheet(
        node: node,
        onSave: (m) => setState(() => node.params = m),
      ),
    );
  }

  void _requestStopFlow() {
    _cancelFlowRequested = true;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('현재 반복 중지 요청을 보냈습니다.')));
  }

  bool _isLoopEnabled(FlowNode node) => node.params['loopEnabled'] == true;

  void _toggleLoopEnabled(FlowNode node) {
    setState(() {
      node.params = {...node.params, 'loopEnabled': !_isLoopEnabled(node)};
    });
  }

  Future<void> _showLoopSettingsDialog() async {
    var draftMode = _loopMode;
    final countController = TextEditingController(text: '$_loopCount');
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setLocalState) {
            return AlertDialog(
              title: const Text('반복 설정'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: draftMode,
                    decoration: const InputDecoration(
                      labelText: 'Mode',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'count', child: Text('N회 반복')),
                      DropdownMenuItem(value: 'infinite', child: Text('무한 반복')),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setLocalState(() {
                        draftMode = value;
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: countController,
                    enabled: draftMode == 'count',
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Repeat Count',
                      hintText: '3',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('취소'),
                ),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _loopMode = draftMode;
                      _loopCount = max(
                        1,
                        int.tryParse(countController.text.trim()) ?? _loopCount,
                      );
                    });
                    Navigator.pop(dialogContext);
                  },
                  child: const Text('저장'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ========================= Run (Mock) =========================
  Future<void> _runFlow() async {
    if (_isFlowRunning) return;
    _stopJointPolling();
    _cancelFlowRequested = false;
    _isFlowRunning = true;

    for (final node in nodes.values) {
      node.status = null;
      node.statusColor = null;
    }
    setState(() {});

    final order = _topoOrder();
    final log = StringBuffer();
    final runState = _FlowRunState();
    var completedFlow = true;

    try {
      for (var index = 0; index < order.length;) {
        if (_cancelFlowRequested) {
          completedFlow = false;
          break;
        }

        if (_isLoopEnabled(order[index])) {
          final start = index;
          while (index < order.length && _isLoopEnabled(order[index])) {
            index++;
          }
          final segment = order.sublist(start, index);
          final interrupted = await _executeLoopSegment(
            segment: segment,
            runState: runState,
            log: log,
          );
          if (interrupted) {
            completedFlow = false;
            break;
          }
          continue;
        }

        final interrupted = await _executeFlowNode(
          node: order[index],
          runState: runState,
          log: log,
        );
        if (interrupted) {
          completedFlow = false;
          break;
        }
        index++;
      }
    } finally {
      runState.client?.close();
      _isFlowRunning = false;
      _cancelFlowRequested = false;
      if (mounted) {
        setState(() {});
      }
    }

    log.writeln(
      completedFlow ? '=== flow finished ===' : '=== flow stopped ===',
    );

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('실행 로그'),
        content: SingleChildScrollView(child: Text(log.toString())),
        actions: [
          TextButton(
            onPressed: () {
              for (final node in nodes.values) {
                node.status = null;
                node.statusColor = null;
              }
              setState(() {});
              Navigator.pop(context);
            },
            child: const Text('상태 초기화'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('확인'),
          ),
        ],
      ),
    );
  }

  Future<bool> _executeLoopSegment({
    required List<FlowNode> segment,
    required _FlowRunState runState,
    required StringBuffer log,
  }) async {
    final totalIterations = _loopMode == 'infinite' ? null : max(1, _loopCount);
    var iteration = 0;
    while (!_cancelFlowRequested &&
        (totalIterations == null || iteration < totalIterations)) {
      iteration++;
      log.writeln(
        '=== loop segment ${_nodeTitle(segment.first.type)} '
        '${totalIterations == null ? "(infinite:$iteration)" : "($iteration/$totalIterations)"} ===',
      );
      for (final node in segment) {
        final interrupted = await _executeFlowNode(
          node: node,
          runState: runState,
          log: log,
          loopIteration: iteration,
          loopTotal: totalIterations,
        );
        if (interrupted) {
          return true;
        }
      }
    }
    return _cancelFlowRequested;
  }

  Future<bool> _executeFlowNode({
    required FlowNode node,
    required _FlowRunState runState,
    required StringBuffer log,
    int? loopIteration,
    int? loopTotal,
  }) async {
    if (_cancelFlowRequested) return true;

    if (runState.pendingWaitMs.containsKey(node.id)) {
      final delayMs = runState.pendingWaitMs.remove(node.id)!;
      log.writeln('  - wait before ${_nodeTitle(node.type)}: ${delayMs}ms');
      setState(() {
        node.status = '대기 중... (${delayMs}ms)';
        node.statusColor = Colors.blue;
      });
      final interrupted = await _delayWithCancel(delayMs);
      if (interrupted) return true;
    }

    setState(() {
      node.status = loopIteration != null && _isLoopEnabled(node)
          ? (loopTotal == null
                ? '반복 실행 중 (${loopIteration}회차)'
                : '반복 실행 중 ($loopIteration/$loopTotal)')
          : '실행 중...';
      node.statusColor = Colors.blue;
    });

    log.writeln('> ${_nodeTitle(node.type)}  params=${node.params}');
    final interrupted = await _delayWithCancel(300);
    if (interrupted) return true;

    try {
      switch (node.type) {
        case NodeType.start:
          setState(() {
            node.status = '시작됨';
            node.statusColor = Colors.green;
          });
          break;
        case NodeType.wait:
          final durationMs =
              (node.params['ms'] ?? node.params['duration'] ?? 1000);
          final parsed = durationMs is int
              ? durationMs
              : int.tryParse(durationMs.toString()) ?? 0;
          final clamped = parsed < 0 ? 0 : parsed;
          log.writeln('  - wait ${clamped}ms (will apply to outgoing nodes)');
          final targets = edges
              .where((e) => e.fromId == node.id)
              .map((e) => e.toId)
              .toSet();
          for (final target in targets) {
            runState.pendingWaitMs[target] = clamped;
          }
          setState(() {
            node.status = '대기 설정: ${clamped}ms';
            node.statusColor = Colors.green;
          });
          break;
        case NodeType.whileLoop:
          setState(() {
            node.status = '구형 While 노드 (미사용)';
            node.statusColor = Colors.orange;
          });
          break;
        case NodeType.Joint:
          if (runState.client == null) {
            log.writeln('  ! not connected');
            setState(() {
              node.status = '오류: 연결 안 됨';
              node.statusColor = Colors.red;
            });
            break;
          }
          _startJointPolling(runState.client!, node, log, runState.ctx);
          break;
        case NodeType.connect:
          _stopJointPolling();
          runState.client?.close();
          final ip = node.params['ip'] ?? '127.0.0.1';
          final port = node.params['port'] ?? 502;
          runState.client = MockModbus(ip, port);
          await runState.client!.connect();
          log.writeln('  - connected to $ip:$port');
          setState(() {
            node.status = '연결 성공: $ip:$port';
            node.statusColor = Colors.green;
          });
          break;
        case NodeType.socket:
          final ip = node.params['ip'] ?? '127.0.0.1';
          final port = _asInt(node.params['port'] ?? 502, 502);
          final rawMsg = node.params['message'];
          final msg = rawMsg == null
              ? ''
              : (rawMsg is String ? rawMsg : rawMsg.toString());
          final trimmedMsg = msg.trim();
          final lower = trimmedMsg.toLowerCase();
          if (trimmedMsg.isEmpty ||
              lower == 'none' ||
              lower == 'null' ||
              lower == 'nil') {
            log.writeln('  - socket send skipped (message empty/none)');
            setState(() {
              node.status = '전송 생략 (메시지 없음)';
              node.statusColor = Colors.orange;
            });
            break;
          }
          try {
            var sock = _socketConnections[node.id];
            if (sock == null) {
              sock = await Socket.connect(
                ip,
                port,
                timeout: const Duration(seconds: 5),
              );
              _socketConnections[node.id] = sock;
            }
            try {
              sock.add(utf8.encode(trimmedMsg));
              await sock.flush();
            } catch (_) {
              _socketConnections.remove(node.id);
              sock.destroy();
              sock = await Socket.connect(
                ip,
                port,
                timeout: const Duration(seconds: 5),
              );
              _socketConnections[node.id] = sock;
              sock.add(utf8.encode(trimmedMsg));
              await sock.flush();
            }
            log.writeln('  - socket send to $ip:$port => "$trimmedMsg"');
            setState(() {
              node.status = 'Socket 전송 완료 (연결 유지)';
              node.statusColor = Colors.green;
            });
          } catch (e) {
            log.writeln('  ! socket error: $e');
            _socketConnections.remove(node.id);
            setState(() {
              node.status = 'Socket 오류: $e';
              node.statusColor = Colors.red;
            });
          }
          break;
        case NodeType.socketRead:
          final ip = node.params['ip'] ?? '127.0.0.1';
          final port = _asInt(node.params['port'] ?? 502, 502);
          const maxBytes = 256;
          const timeoutMs = 2000;
          const saveAs = 'socketData';
          try {
            final sock = await Socket.connect(
              ip,
              port,
              timeout: const Duration(seconds: 5),
            );
            final buffer = BytesBuilder();
            final completer = Completer<Uint8List>();
            late StreamSubscription sub;
            Timer? timer;

            void done([Uint8List? data, Object? error]) {
              if (timer?.isActive ?? false) timer?.cancel();
              sub.cancel();
              if (error != null && !completer.isCompleted) {
                completer.completeError(error);
                return;
              }
              if (!completer.isCompleted) {
                completer.complete(data ?? buffer.toBytes());
              }
            }

            sub = sock.listen(
              (data) {
                buffer.add(data);
                if (buffer.length >= maxBytes) {
                  done(buffer.takeBytes().sublist(0, maxBytes));
                }
              },
              onError: (e) => done(null, e),
              onDone: () => done(),
            );

            timer = Timer(const Duration(milliseconds: timeoutMs), () {
              done(null, TimeoutException('socket read timeout'));
            });

            final data = await completer.future;
            await sock.close();

            runState.ctx[saveAs] = data;
            log.writeln(
              '  - socket read from $ip:$port (${data.length} bytes) saved as $saveAs',
            );
            setState(() {
              node.status = 'Socket 읽기 완료: ${data.length} bytes';
              node.statusColor = Colors.green;
            });
          } catch (e) {
            log.writeln('  ! socket read error: $e');
            setState(() {
              node.status = 'Socket 읽기 오류: $e';
              node.statusColor = Colors.red;
            });
          }
          break;
        case NodeType.socketServer:
          final port = _asInt(node.params['port'] ?? 502, 502);
          final response = (node.params['response'] ?? '').toString();
          const saveAs = 'socketServerData';
          try {
            final server = await ServerSocket.bind(
              InternetAddress.anyIPv4,
              port,
            );
            log.writeln('  - socket server listening on *:$port');
            setState(() {
              node.status = '대기 중... (*:$port)';
              node.statusColor = Colors.blue;
            });

            final client = await server.first.timeout(
              const Duration(seconds: 10),
            );
            final buffer = BytesBuilder();
            final completer = Completer<Uint8List>();
            late StreamSubscription sub;
            Timer? timer;

            void done([Uint8List? data, Object? error]) async {
              if (timer?.isActive ?? false) timer?.cancel();
              await sub.cancel();
              if (error != null && !completer.isCompleted) {
                completer.completeError(error);
                return;
              }
              if (!completer.isCompleted) {
                completer.complete(data ?? buffer.toBytes());
              }
            }

            sub = client.listen(
              (data) {
                buffer.add(data);
              },
              onError: (e) => done(null, e),
              onDone: () => done(),
            );

            timer = Timer(const Duration(seconds: 10), () {
              done(null, TimeoutException('socket server read timeout'));
            });

            final data = await completer.future;

            if (response.isNotEmpty) {
              client.add(utf8.encode(response));
              await client.flush();
            }
            await client.close();
            await server.close();

            runState.ctx[saveAs] = data;
            log.writeln(
              '  - socket server received ${data.length} bytes, saved as $saveAs',
            );
            setState(() {
              node.status = '서버 수신 완료: ${data.length} bytes';
              node.statusColor = Colors.green;
            });
          } catch (e) {
            log.writeln('  ! socket server error: $e');
            setState(() {
              node.status = 'Socket 서버 오류: $e';
              node.statusColor = Colors.red;
            });
          }
          break;
        case NodeType.readReg:
          if (runState.client == null) {
            log.writeln('  ! not connected');
            setState(() {
              node.status = '오류: 연결 안 됨';
              node.statusColor = Colors.red;
            });
            break;
          }
          final addr = (node.params['addr'] ?? 0) as int;
          final count = (node.params['count'] ?? 1) as int;
          final saveAs = (node.params['saveAs'] ?? 'v') as String;
          final data = await runState.client!.readHoldingRegisters(addr, count);
          runState.ctx[saveAs] = data;
          log.writeln('  - read[$addr,$count] => $data saved as $saveAs');
          setState(() {
            node.status = '읽기 성공: $data';
            node.statusColor = Colors.green;
          });
          break;
        case NodeType.writeReg:
          if (runState.client == null) {
            log.writeln('  ! not connected');
            setState(() {
              node.status = '오류: 연결 안 됨';
              node.statusColor = Colors.red;
            });
            break;
          }
          final addr = (node.params['addr'] ?? 0) as int;
          final valueParam = node.params['value'];
          log.writeln(
            '  - valueParam type: ${valueParam.runtimeType}, value: "$valueParam"',
          );
          log.writeln('  - ctx: ${runState.ctx}');
          final value = _resolveValue(valueParam, runState.ctx);
          log.writeln('  - resolved value: $value');
          await runState.client!.writeSingleRegister(addr, value);
          log.writeln('  - write[$addr] <= $value');
          setState(() {
            node.status = '쓰기 성공: $value';
            node.statusColor = Colors.green;
          });
          break;
        case NodeType.end:
          if (_JointTimer == null) {
            runState.client?.close();
            runState.client = null;
            log.writeln('  - done (connection closed)');
          } else {
            log.writeln('  - done (Joint polling continues)');
          }
          setState(() {
            node.status = '완료';
            node.statusColor = Colors.green;
          });
          break;
      }
    } catch (e) {
      log.writeln('  ! error: $e');
      setState(() {
        node.status = '오류: $e';
        node.statusColor = Colors.red;
      });
    }

    return _cancelFlowRequested;
  }

  Future<bool> _delayWithCancel(int milliseconds) async {
    if (milliseconds <= 0) {
      return _cancelFlowRequested;
    }
    const chunkMs = 100;
    var elapsed = 0;
    while (elapsed < milliseconds) {
      if (_cancelFlowRequested) return true;
      final remaining = milliseconds - elapsed;
      final step = remaining < chunkMs ? remaining : chunkMs;
      await Future.delayed(Duration(milliseconds: step));
      elapsed += step;
    }
    return _cancelFlowRequested;
  }

  void _startJointPolling(
    MockModbus client,
    FlowNode node,
    StringBuffer log,
    Map<String, dynamic> ctx,
  ) {
    const addr = 270; // 270: Joint1, 271: Joint2
    const int _jointScale = 10; // 0.1 degree units
    _stopJointPolling(); // Clear any previous polling state first.
    _JointClient = client;

    Future<void> readOnce() async {
      if (_JointReading) return;
      _JointReading = true;
      try {
        // 270 ~275
        final data = await _JointClient?.readHoldingRegisters(addr, 6);
        final raw1 = (data != null && data.isNotEmpty)
            ? data[0]
            : null; // Joint1
        final raw2 = (data != null && data.length > 1)
            ? data[1]
            : null; // Joint2
        final raw3 = (data != null && data.length > 1)
            ? data[2]
            : null; // Joint3
        final raw4 = (data != null && data.length > 1)
            ? data[3]
            : null; // Joint4
        final raw5 = (data != null && data.length > 1)
            ? data[4]
            : null; // Joint5
        final raw6 = (data != null && data.length > 1)
            ? data[5]
            : null; // Joint6

        final signed1 = raw1 != null ? _toInt16(raw1) : null;
        final signed2 = raw2 != null ? _toInt16(raw2) : null;
        final signed3 = raw3 != null ? _toInt16(raw3) : null;
        final signed4 = raw4 != null ? _toInt16(raw4) : null;
        final signed5 = raw5 != null ? _toInt16(raw5) : null;
        final signed6 = raw6 != null ? _toInt16(raw6) : null;

        final deg1 = signed1 != null
            ? signed1 / _jointScale
            : null; // 0.1 degree
        final deg2 = signed2 != null
            ? signed2 / _jointScale
            : null; // 0.1 degree
        final deg3 = signed3 != null ? signed3 / _jointScale : null;
        final deg4 = signed4 != null ? signed4 / _jointScale : null;
        final deg5 = signed5 != null ? signed5 / _jointScale : null;
        final deg6 = signed6 != null ? signed6 / _jointScale : null;

        if (signed1 != null) {
          ctx['Joint270'] = signed1;
          ctx['Joint270_deg'] = deg1;
          ctx['Joint270_raw'] = raw1;
        }
        if (signed2 != null) {
          ctx['Joint271'] = signed2;
          ctx['Joint271_deg'] = deg2;
          ctx['Joint271_raw'] = raw2;
        }
        if (signed3 != null) {
          ctx['Joint 272'] = signed3;
          ctx['Joint 272_deg'] = deg3;
          ctx['joint 272_raw'] = raw3;
        }
        if (signed4 != null) {
          ctx['Joint 273'] = signed4;
          ctx['Joint 273_deg'] = deg4;
          ctx['Joint 273_raw'] = raw4;
        }
        if (signed5 != null) {
          ctx['Joint 274'] = signed5;
          ctx['Joint 274_deg'] = deg5;
          ctx['Joint 274_raw'] = raw5;
        }
        if (signed6 != null) {
          ctx['Joint 275'] = signed6;
          ctx['Joint 275_deg'] = deg6;
          ctx['Joint 275_raw'] = raw6;
        }

        String _fmt(String label, int? signed) {
          if (signed == null) return '$label: ${'-'.padLeft(8)}deg';
          final absVal = signed.abs();
          final sign = signed < 0 ? '-' : '';
          final whole = absVal ~/ 10; // 0.1 degree
          final frac = absVal % 10;
          final s = '$sign$whole.${frac.toString().padLeft(1, '0')}';
          return '$label: ${s.padLeft(8)}deg';
        }

        final statusText = [
          _fmt('J1', signed1),
          _fmt('J2', signed2),
          _fmt('J3', signed3),
          _fmt('J4', signed4),
          _fmt('J5', signed5),
          _fmt('J6', signed6),
        ].join('\n');

        if (!mounted) return;
        setState(() {
          node.status = statusText;
          node.statusColor =
              (deg1 ?? deg2 ?? deg3 ?? deg4 ?? deg5 ?? deg6) == null
              ? Colors.red
              : Colors.green;
        });
      } catch (e) {
        _JointTimer?.cancel();
        if (!mounted) return;
        setState(() {
          node.status = 'Joint 오류: $e';
          node.statusColor = Colors.red;
        });
      } finally {
        _JointReading = false;
      }
    }

    // Read immediately once.
    readOnce();
    // Continue polling every second.
    _JointTimer = Timer.periodic(const Duration(seconds: 1), (_) => readOnce());
    log.writeln('  - Joint polling started');
    setState(() {
      node.status = 'Joint polling 시작';
      node.statusColor = Colors.blue;
    });
  }

  void _stopJointPolling() {
    _JointTimer?.cancel();
    _JointTimer = null;
    _JointReading = false;
    _JointClient?.close();
    _JointClient = null;
  }

  void _disconnectSocket(FlowNode node) {
    final sock = _socketConnections.remove(node.id);
    sock?.destroy();
    setState(() {
      node.status = '소켓 연결 종료';
      node.statusColor = Colors.orange;
    });
  }

  void _closeAllSockets() {
    for (final s in _socketConnections.values) {
      s.destroy();
    }
    _socketConnections.clear();
  }

  /// Run a single node from the node header play button.
  Future<void> _runSingleModule(FlowNode node) async {
    // Wait applies to downstream nodes, so it is only informational here.
    if (node.type == NodeType.wait) {
      setState(() {
        node.status = '단일 실행: 대기는 다음 노드에만 적용됩니다.';
        node.statusColor = Colors.orange;
      });
      return;
    }

    // Read/write nodes need an upstream Connect node for a temporary session.
    if (node.type == NodeType.readReg || node.type == NodeType.writeReg) {
      final connNode = _findUpstreamConnect(node);
      if (connNode == null) {
        setState(() {
          node.status = '실행 실패: 연결 노드가 필요합니다.';
          node.statusColor = Colors.red;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Connect 노드가 연결되어 있어야 합니다.')),
          );
        }
        return;
      }

      final ip = connNode.params['ip'] ?? '127.0.0.1';
      final port = (connNode.params['port'] ?? 502) as int;

      setState(() {
        node.status = '실행 중...';
        node.statusColor = Colors.blue;
      });

      final client = MockModbus(ip, port);
      try {
        await client.connect();
        if (node.type == NodeType.readReg) {
          final addr = (node.params['addr'] ?? 0) as int;
          final count = (node.params['count'] ?? 1) as int;
          final data = await client.readHoldingRegisters(addr, count);
          setState(() {
            node.status = '읽기 성공: $data';
            node.statusColor = Colors.green;
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Read 성공 ($ip:$port) -> $data')),
            );
          }
        } else {
          final addr = (node.params['addr'] ?? 0) as int;
          final value = _resolveValue(node.params['value'], const {});
          await client.writeSingleRegister(addr, value);
          setState(() {
            node.status = '쓰기 성공: $value';
            node.statusColor = Colors.green;
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Write 성공 ($ip:$port) [$addr] <= $value')),
            );
          }
        }
      } catch (e) {
        setState(() {
          node.status = '오류: $e';
          node.statusColor = Colors.red;
        });
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('오류: $e')));
        }
      } finally {
        client.close();
      }
      return;
    }

    // Single-run support for socket nodes.
    if (node.type == NodeType.socket || node.type == NodeType.socketRead) {
      final ip = node.params['ip'] ?? '127.0.0.1';
      final port = _asInt(node.params['port'] ?? 502, 502);

      setState(() {
        node.status = '실행 중...';
        node.statusColor = Colors.blue;
      });

      if (node.type == NodeType.socket) {
        final rawMsg = node.params['message'];
        final msg = rawMsg == null
            ? ''
            : (rawMsg is String ? rawMsg : rawMsg.toString());
        final trimmedMsg = msg.trim();
        final lower = trimmedMsg.toLowerCase();
        if (trimmedMsg.isEmpty ||
            lower == 'none' ||
            lower == 'null' ||
            lower == 'nil') {
          setState(() {
            node.status = '전송 생략 (메시지 없음)';
            node.statusColor = Colors.orange;
          });
          return;
        }
        try {
          // Reuse an existing socket connection when possible.
          var sock = _socketConnections[node.id];
          if (sock == null) {
            sock = await Socket.connect(
              ip,
              port,
              timeout: const Duration(seconds: 5),
            );
            _socketConnections[node.id] = sock;
          }
          try {
            sock.add(utf8.encode(trimmedMsg));
            await sock.flush();
          } catch (_) {
            // Reconnect once if the previous socket write failed.
            _socketConnections.remove(node.id);
            sock.destroy();
            sock = await Socket.connect(
              ip,
              port,
              timeout: const Duration(seconds: 5),
            );
            _socketConnections[node.id] = sock;
            sock.add(utf8.encode(trimmedMsg));
            await sock.flush();
          }
          setState(() {
            node.status = 'Socket 전송 완료 (연결 유지)';
            node.statusColor = Colors.green;
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Socket Write 성공 ($ip:$port) => "$trimmedMsg"'),
              ),
            );
          }
        } catch (e) {
          _socketConnections.remove(node.id);
          setState(() {
            node.status = '오류: $e';
            node.statusColor = Colors.red;
          });
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('오류: $e')));
          }
        }
        return;
      } else {
        const maxBytes = 256;
        const timeoutMs = 2000;
        try {
          final sock = await Socket.connect(
            ip,
            port,
            timeout: const Duration(seconds: 5),
          );
          final buffer = BytesBuilder();
          final completer = Completer<Uint8List>();
          late StreamSubscription sub;
          Timer? timer;

          void done([Uint8List? data, Object? error]) {
            if (timer?.isActive ?? false) timer?.cancel();
            sub.cancel();
            if (error != null && !completer.isCompleted) {
              completer.completeError(error);
              return;
            }
            if (!completer.isCompleted) {
              completer.complete(data ?? buffer.toBytes());
            }
          }

          sub = sock.listen(
            (data) {
              buffer.add(data);
              if (buffer.length >= maxBytes) {
                done(buffer.takeBytes().sublist(0, maxBytes));
              }
            },
            onError: (e) => done(null, e),
            onDone: () => done(),
          );

          timer = Timer(Duration(milliseconds: timeoutMs), () {
            done(null, TimeoutException('socket read timeout'));
          });

          final data = await completer.future;
          await sock.close();

          setState(() {
            node.status = 'Socket 읽기 완료: ${data.length} bytes';
            node.statusColor = Colors.green;
          });
          if (mounted) {
            final preview = utf8.decode(data, allowMalformed: true);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Socket Read 성공 ($ip:$port) bytes=${data.length} / "$preview"',
                ),
              ),
            );
          }
        } catch (e) {
          setState(() {
            node.status = '오류: $e';
            node.statusColor = Colors.red;
          });
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text('오류: $e')));
          }
        }
        return;
      }
    }

    // Fallback for node types that do not support single-run execution.
    setState(() {
      node.status = '단일 실행 미지원 타입';
      node.statusColor = Colors.orange;
    });
  }

  FlowNode? _findUpstreamConnect(FlowNode node) {
    final revAdj = <String, List<String>>{};
    for (final e in edges) {
      revAdj.putIfAbsent(e.toId, () => []).add(e.fromId);
    }
    final visited = <String>{};
    final q = <String>[node.id];
    while (q.isNotEmpty) {
      final u = q.removeAt(0);
      if (!visited.add(u)) continue;
      final parents = revAdj[u] ?? const [];
      for (final p in parents) {
        final pn = nodes[p];
        if (pn == null) continue;
        if (pn.type == NodeType.connect) return pn;
        q.add(p);
      }
    }
    return null;
  }

  int _toInt16(int value) => value > 0x7FFF ? value - 0x10000 : value;

  int _resolveValue(dynamic v, Map<String, dynamic> ctx) {
    // 1. List element reference, e.g. r100[0]
    if (v is String && v.contains('[') && v.contains(']')) {
      final name = v.split('[').first;
      final idx =
          int.tryParse(v.substring(v.indexOf('[') + 1, v.indexOf(']'))) ?? 0;
      final arr = ctx[name];
      if (arr is List<int> && idx >= 0 && idx < arr.length) return arr[idx];
    }

    // 2. Variable reference, e.g. r100
    if (v is String && ctx.containsKey(v)) {
      final val = ctx[v];
      if (val is int) return val;
      if (val is List<int> && val.isNotEmpty) return val.first;
    }

    // 3. Integer literal
    if (v is int) return v;

    // 4. Numeric string, e.g. "123"
    if (v is String) {
      final parsed = int.tryParse(v.trim());
      if (parsed != null) return parsed;
    }

    // 5. Default fallback
    return 0;
  }

  int _asInt(dynamic v, int fallback) {
    if (v is int) return v;
    final parsed = int.tryParse(v.toString());
    return parsed ?? fallback;
  }

  List<FlowNode> _topoOrder() {
    // 1) Keep only nodes reachable from a Start node.
    final adj = <String, List<String>>{};
    for (final e in edges) {
      adj.putIfAbsent(e.fromId, () => []).add(e.toId);
    }
    final startIds = nodes.values
        .where((n) => n.type == NodeType.start)
        .map((n) => n.id)
        .toList();
    if (startIds.isEmpty)
      return const <FlowNode>[]; // No Start node means nothing runs.

    final reachable = <String>{};
    final bfs = List<String>.from(startIds);
    while (bfs.isNotEmpty) {
      final u = bfs.removeAt(0);
      if (!reachable.add(u)) continue;
      for (final v in adj[u] ?? const []) {
        bfs.add(v);
      }
    }

    // 2) Topologically sort only the reachable nodes.
    final indeg = {for (final id in reachable) id: 0};
    for (final e in edges) {
      if (reachable.contains(e.fromId) && reachable.contains(e.toId)) {
        indeg[e.toId] = (indeg[e.toId] ?? 0) + 1;
      }
    }

    final q = <String>[
      ...indeg.entries.where((e) => e.value == 0).map((e) => e.key),
    ];
    final out = <FlowNode>[];
    while (q.isNotEmpty) {
      final u = q.removeAt(0);
      out.add(nodes[u]!);
      for (final v in adj[u] ?? const []) {
        if (!reachable.contains(v)) continue;
        indeg[v] = (indeg[v] ?? 0) - 1;
        if (indeg[v] == 0) q.add(v);
      }
    }

    if (out.length != reachable.length) {
      // Fall back to reachable order if a cycle breaks the topo sort.
      out
        ..clear()
        ..addAll(reachable.map((id) => nodes[id]!).whereType<FlowNode>());
    }
    return out;
  }

  // ========================= Helpers =========================

  _NodeTheme _nodeTheme(NodeType t) {
    switch (t) {
      case NodeType.start:
        return _NodeTheme(
          header: const Color(0xFFDCFCE7),
          bg: Colors.white,
          border: const Color(0xFF22C55E),
          fgOnHeader: const Color(0xFF14532D),
          icon: Icons.play_arrow_rounded,
          badgeText: 'start',
          badgeColor: const Color(0xFF22C55E),
        );
      case NodeType.connect:
        return _NodeTheme(
          header: const Color(0xFFE0E7FF),
          bg: Colors.white,
          border: const Color(0xFF6366F1),
          fgOnHeader: const Color(0xFF1E1B4B),
          icon: Icons.link_rounded,
          badgeText: 'conn',
          badgeColor: const Color(0xFF6366F1),
        );
      case NodeType.readReg:
        return _NodeTheme(
          header: const Color(0xFFDBEAFE),
          bg: Colors.white,
          border: const Color(0xFF3B82F6),
          fgOnHeader: const Color(0xFF0C4A6E),
          icon: Icons.download_rounded,
          badgeText: 'read',
          badgeColor: const Color(0xFF3B82F6),
        );
      case NodeType.writeReg:
        return _NodeTheme(
          header: const Color(0xFFFEE2E2),
          bg: Colors.white,
          border: const Color(0xFFEF4444),
          fgOnHeader: const Color(0xFF7F1D1D),
          icon: Icons.upload_rounded,
          badgeText: 'write',
          badgeColor: const Color(0xFFEF4444),
        );
      case NodeType.wait:
        return _NodeTheme(
          header: const Color(0xFFCCFBF1),
          bg: Colors.white,
          border: const Color(0xFF14B8A6),
          fgOnHeader: const Color(0xFF115E59),
          icon: Icons.hourglass_bottom_rounded,
          badgeText: 'wait',
          badgeColor: const Color(0xFF14B8A6),
        );
      case NodeType.whileLoop:
        return _NodeTheme(
          header: const Color(0xFFFFEDD5),
          bg: Colors.white,
          border: const Color(0xFFEA580C),
          fgOnHeader: const Color(0xFF9A3412),
          icon: Icons.repeat_rounded,
          badgeText: 'while',
          badgeColor: const Color(0xFFEA580C),
        );
      case NodeType.end:
        return _NodeTheme(
          header: const Color(0xFFFDE68A),
          bg: Colors.white,
          border: const Color(0xFFF59E0B),
          fgOnHeader: const Color(0xFF78350F),
          icon: Icons.stop_rounded,
          badgeText: 'end',
          badgeColor: const Color(0xFFF59E0B),
        );
      case NodeType.Joint:
        return _NodeTheme(
          header: const Color(0xFFFFE4E6),
          bg: Colors.white,
          border: const Color(0xFFE11D48),
          fgOnHeader: const Color(0xFF881337),
          icon: Icons.find_replace_outlined,
          badgeText: 'Joint',
          badgeColor: const Color(0xFFE11D48),
        );
      case NodeType.socket:
        return _NodeTheme(
          header: const Color(0xFFE0F2FE),
          bg: Colors.white,
          border: const Color(0xFF0284C7),
          fgOnHeader: const Color(0xFF0B3B63),
          icon: Icons.cast_rounded,
          badgeText: 'socket',
          badgeColor: const Color(0xFF0284C7),
        );
      case NodeType.socketRead:
        return _NodeTheme(
          header: const Color(0xFFE0F2FE),
          bg: Colors.white,
          border: const Color(0xFF0EA5E9),
          fgOnHeader: const Color(0xFF0B3B63),
          icon: Icons.cloud_download_rounded,
          badgeText: 'socket read',
          badgeColor: const Color(0xFF0EA5E9),
        );
      case NodeType.socketServer:
        return _NodeTheme(
          header: const Color(0xFFEDE9FE),
          bg: Colors.white,
          border: const Color(0xFF8B5CF6),
          fgOnHeader: const Color(0xFF4C1D95),
          icon: Icons.cloud_upload_rounded,
          badgeText: 'socket srv',
          badgeColor: const Color(0xFF8B5CF6),
        );
    }
  }

  String _nodeTitle(NodeType t) => switch (t) {
    NodeType.start => 'Start',
    NodeType.connect => 'Connect (Modbus)',
    NodeType.Joint => "Joint",
    NodeType.socket => 'Socket',
    NodeType.socketRead => 'Socket Read',
    NodeType.socketServer => 'Socket Server',
    NodeType.readReg => 'Read',
    NodeType.writeReg => 'Write Holding',
    NodeType.wait => 'Wait',
    NodeType.whileLoop => 'While',
    NodeType.end => 'End',
  };

  String _paramSummary(FlowNode n) => switch (n.type) {
    NodeType.connect =>
      'IP: ${n.params['ip'] ?? '-'}\nPort: ${n.params['port'] ?? '-'}',
    NodeType.readReg =>
      'Addr: ${n.params['addr'] ?? 0}\nCount: ${n.params['count'] ?? 1}',
    NodeType.writeReg =>
      'Addr: ${n.params['addr'] ?? 0}\nValue: ${n.params['value'] ?? 0}',
    NodeType.wait =>
      'Delay: ${n.params['ms'] ?? n.params['duration'] ?? 1000} ms',
    NodeType.whileLoop =>
      'Mode: ${n.params['mode'] ?? 'count'}\nCount: ${n.params['count'] ?? 1}',
    NodeType.Joint => '',
    NodeType.socket =>
      'IP: ${n.params['ip'] ?? '-'}\nPort: ${n.params['port'] ?? '-'}\nMsg: ${n.params['message'] ?? ''}',
    NodeType.socketRead =>
      'IP: ${n.params['ip'] ?? '-'}\nPort: ${n.params['port'] ?? '-'}',
    NodeType.socketServer =>
      'Port: ${n.params['port'] ?? '-'}\nResp: ${n.params['response'] ?? ''}',
    _ => '-',
  };

  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withOpacity(.15),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: color.withOpacity(.4)),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
    ),
  );
}

// ========================= Painters =========================
class _EdgePainter extends CustomPainter {
  _EdgePainter({required this.nodes, required this.edges});
  final Map<String, FlowNode> nodes;
  final List<FlowEdge> edges;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = const Color(0xFF374151);

    // Draw connections.
    for (final e in edges) {
      final a = nodes[e.fromId];
      final b = nodes[e.toId];
      if (a == null || b == null) continue;
      final p1 = a.pos + Offset(a.size.width, a.size.height / 2);
      final p2 = b.pos + Offset(0, b.size.height / 2);
      _bezier(canvas, p1, p2, line);
    }
  }

  void _bezier(Canvas canvas, Offset p1, Offset p2, Paint paint) {
    final dx = max(80, (p2.dx - p1.dx).abs() * 0.5);
    final c1 = Offset(p1.dx + dx, p1.dy);
    final c2 = Offset(p2.dx - dx, p2.dy);
    final path = Path()
      ..moveTo(p1.dx, p1.dy)
      ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    canvas.drawPath(path, paint);
    _arrow(canvas, p2, c2 - p2, paint.color);
  }

  void _arrow(Canvas canvas, Offset tip, Offset backVec, Color c) {
    final dir = backVec.direction;
    const len = 12.0, spread = 0.45;
    final p2 = tip + Offset.fromDirection(dir + spread, len);
    final p3 = tip + Offset.fromDirection(dir - spread, len);
    final tri = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(p2.dx, p2.dy)
      ..lineTo(p3.dx, p3.dy)
      ..close();
    canvas.drawPath(
      tri,
      Paint()
        ..style = PaintingStyle.fill
        ..color = c,
    );
  }

  @override
  bool shouldRepaint(covariant _EdgePainter old) =>
      old.nodes != nodes || old.edges != edges;
}

class _DotGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFFE5E7EB);
    const step = 24.0;
    for (double y = 0; y < size.height; y += step) {
      for (double x = 0; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), 1.0, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _MiniMapPainter extends CustomPainter {
  _MiniMapPainter({required this.nodes});
  final List<FlowNode> nodes;

  @override
  void paint(Canvas canvas, Size size) {
    if (nodes.isEmpty) return;

    // Compute the full node bounds.
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final node in nodes) {
      minX = min(minX, node.pos.dx);
      minY = min(minY, node.pos.dy);
      maxX = max(maxX, node.pos.dx + node.size.width);
      maxY = max(maxY, node.pos.dy + node.size.height);
    }

    final contentWidth = maxX - minX;
    final contentHeight = maxY - minY;

    if (contentWidth <= 0 || contentHeight <= 0) return;

    // Add a small margin around the fitted content.
    const margin = 10.0;
    final scaleX = (size.width - margin * 2) / contentWidth;
    final scaleY = (size.height - margin * 2) / contentHeight;
    final scale = min(scaleX, scaleY);

    // Center the scaled content in the minimap.
    final offsetX = (size.width - contentWidth * scale) / 2 - minX * scale;
    final offsetY = (size.height - contentHeight * scale) / 2 - minY * scale;

    // Draw node rectangles.
    final nodePaint = Paint()..color = const Color(0xFF6366F1);
    for (final node in nodes) {
      final x = node.pos.dx * scale + offsetX;
      final y = node.pos.dy * scale + offsetY;
      final w = node.size.width * scale;
      final h = node.size.height * scale;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          const Radius.circular(2),
        ),
        nodePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter old) => old.nodes != nodes;
}

// ========================= Param Bottom Sheet =========================
class _ParamSheet extends StatefulWidget {
  const _ParamSheet({required this.node, required this.onSave});
  final FlowNode node;
  final ValueChanged<Map<String, dynamic>> onSave;

  @override
  State<_ParamSheet> createState() => _ParamSheetState();
}

class _ParamSheetState extends State<_ParamSheet> {
  late Map<String, dynamic> m;
  @override
  void initState() {
    super.initState();
    m = {...widget.node.params};
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _title(widget.node.type),
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              ..._fields(widget.node.type),
              const SizedBox(height: 12),
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () {
                      widget.onSave(m);
                      Navigator.pop(context);
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _title(NodeType t) => switch (t) {
    NodeType.connect => 'Connect Params',
    NodeType.readReg => 'Read Register Params',
    NodeType.writeReg => 'Write Register Params',
    NodeType.wait => 'Wait Params',
    NodeType.whileLoop => 'While Params',
    NodeType.socket => 'Socket Params',
    NodeType.socketRead => 'Socket Read Params',
    NodeType.socketServer => 'Socket Server Params',
    _ => 'Params',
  };

  List<Widget> _fields(NodeType t) => switch (t) {
    NodeType.connect => [
      _tf('IP', 'ip', '192.168.0.10'),
      _tf('Port', 'port', '502', number: true),
    ],
    NodeType.readReg => [
      _tf('Address', 'addr', '100', number: true),
      _tf('Count', 'count', '1', number: true),
    ],
    NodeType.writeReg => [
      _tf('Address', 'addr', '200', number: true),
      _tf('Value(Int or Var e.g. r100[0])', 'value', '123'),
    ],
    NodeType.wait => [_tf('Delay (ms)', 'ms', '1000', number: true)],
    NodeType.whileLoop => [
      _dropdown(
        label: 'Mode',
        key: 'mode',
        value: (m['mode'] ?? 'count').toString(),
        items: const {'count': 'Count', 'infinite': 'Infinite'},
      ),
      _tf('Repeat Count', 'count', '3', number: true),
    ],
    NodeType.socket => [
      _tf('Socket IP', 'ip', '192.168.0.10'),
      _tf('Socket Port', 'port', '12345', number: true),
      _tf('Message to send', 'message', 'hello'),
    ],
    NodeType.socketRead => [
      _tf('Socket IP', 'ip', '192.168.0.10'),
      _tf('Socket Port', 'port', '12345', number: true),
    ],
    NodeType.socketServer => [
      _tf('Listen Port', 'port', '12345', number: true),
      _tf('Response message (optional)', 'response', 'ok'),
    ],
    _ => [const Text('No parameters')],
  };

  Widget _tf(String label, String key, String hint, {bool number = false}) {
    final ctl = TextEditingController(text: '${m[key] ?? ''}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctl,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
        ),
        onChanged: (v) => m[key] = number ? int.tryParse(v) ?? 0 : v,
      ),
    );
  }

  Widget _dropdown({
    required String label,
    required String key,
    required String value,
    required Map<String, String> items,
  }) {
    final currentValue = items.containsKey(value) ? value : items.keys.first;
    m[key] = currentValue;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: currentValue,
            isExpanded: true,
            items: items.entries
                .map(
                  (entry) => DropdownMenuItem<String>(
                    value: entry.key,
                    child: Text(entry.value),
                  ),
                )
                .toList(),
            onChanged: (next) {
              if (next == null) return;
              setState(() {
                m[key] = next;
              });
            },
          ),
        ),
      ),
    );
  }
}

// ========================= Theme Helper =========================
class _NodeTheme {
  _NodeTheme({
    required this.header,
    required this.bg,
    required this.border,
    required this.fgOnHeader,
    required this.icon,
    required this.badgeText,
    required this.badgeColor,
  });
  final Color header, bg, border, fgOnHeader, badgeColor;
  final IconData icon;
  final String badgeText;
}

const List<_PaletteEntry> _paletteEntries = [
  _PaletteEntry(
    NodeType.start,
    Icons.play_arrow_rounded,
    'Start',
    Color(0xFF22C55E),
  ),
  _PaletteEntry(
    NodeType.connect,
    Icons.link_rounded,
    'Connect (Modbus)',
    Color(0xFF6366F1),
  ),
  _PaletteEntry(
    NodeType.readReg,
    Icons.download_rounded,
    'Read',
    Color(0xFF3B82F6),
  ),
  _PaletteEntry(
    NodeType.writeReg,
    Icons.upload_rounded,
    'Write Holding',
    Color(0xFFEF4444),
  ),
  _PaletteEntry(
    NodeType.wait,
    Icons.hourglass_bottom_rounded,
    'Wait',
    Color(0xFF14B8A6),
  ),
  _PaletteEntry(
    NodeType.Joint,
    Icons.find_replace_outlined,
    'Joint',
    Color(0xFFEA2643),
  ),
  _PaletteEntry(NodeType.end, Icons.stop_rounded, 'End', Color(0xFFF59E0B)),
  _PaletteEntry(
    NodeType.socket,
    Icons.cast_rounded,
    'Socket',
    Color(0xA2ACFCFC),
  ),
  _PaletteEntry(
    NodeType.socketRead,
    Icons.cloud_download_rounded,
    'Socket Read',
    Color(0xFF0EA5E9),
  ),
  _PaletteEntry(
    NodeType.socketServer,
    Icons.cloud_upload_rounded,
    'Socket Server',
    Color(0xFF8B5CF6),
  ),
];

class _PaletteEntry {
  const _PaletteEntry(this.type, this.icon, this.label, this.color);

  final NodeType type;
  final IconData icon;
  final String label;
  final Color color;
}

class _FlowRunState {
  MockModbus? client;
  final Map<String, dynamic> ctx = {};
  final Map<String, int> pendingWaitMs = {};
}
