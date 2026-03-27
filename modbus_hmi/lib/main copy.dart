import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';


void main() => runApp(const FlowApp());

class FlowApp extends StatelessWidget {
  const FlowApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Modbus Flow Editor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF6366F1)),
      home: const FlowEditorPage(),
    );
  }
}

// ========================= Data Model =========================
enum NodeType { start, connect, readReg, writeReg, end, Joint, socket,}

class FlowNode {
  FlowNode({
    required this.id,
    required this.type,
    required this.pos,
    this.params = const {},
  });

  final String id;
  final NodeType type;
  Offset pos;                        // top-left in canvas coords
  Map<String, dynamic> params;
  String? status;                    // 실행 상태 메시지
  Color? statusColor;                // 상태 색상
  // 노드별 카드 크기 (Joint는 상태가 길어 조금 더 크게)
  Size get size {
    switch (type) {
      case NodeType.Joint:
          return const Size(360, 230);
        default:
          return const Size(240, 120);
      }
    }
  }

  class FlowEdge {
    FlowEdge({required this.fromId, required this.toId});
    final String fromId;
    final String toId;

    @override
    bool operator ==(Object other) =>
        other is FlowEdge && other.fromId == fromId && other.toId == toId;
    @override
    int get hashCode => Object.hash(fromId, toId);
  }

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
    final TransformationController _transformationController = TransformationController();
    bool _isDraggingNode = false;
    Timer? _JointTimer;
    bool _JointReading = false;
    MockModbus? _JointClient;

    @override
    void initState() {
      super.initState();
      _seedSample();
    }

    @override
    void dispose() {
      _stopJointPolling();
      _transformationController.dispose();
      super.dispose();
    }

    void _seedSample() {
      nodes['n0'] = FlowNode(id: 'n0', type: NodeType.start, pos: const Offset(320, 80));
      nodes['n1'] = FlowNode(id: 'n1', type: NodeType.connect, pos: const Offset(560, 80), params: {
        'ip': '192.168.137.100', 'port': 502,
      });
      nodes['n2'] = FlowNode(id: 'n2', type: NodeType.readReg, pos: const Offset(820, 40), params: {
        'addr': 100, 'count': 2,
      });
      nodes['n3'] = FlowNode(id: 'n3', type: NodeType.writeReg, pos: const Offset(820, 180), params: {
        'addr': 200,
      });
      nodes['n4'] = FlowNode(id: 'n4', type: NodeType.end, pos: const Offset(1100, 110));
      nodes['n5'] = FlowNode(id: 'n5', type: NodeType.socket, pos: const Offset(820, 40), params: {
        'ip' : '192.168.137.100', 'port' : 502
      });

      edges.addAll({
        FlowEdge(fromId: 'n0', toId: 'n1'),
        FlowEdge(fromId: 'n1', toId: 'n2'),
        FlowEdge(fromId: 'n2', toId: 'n3'),
        FlowEdge(fromId: 'n3', toId: 'n4'),
        FlowEdge(fromId: 'n4', toId: 'n5')
      });
    }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Modbus Flow (Drag & Drop + Port-to-Port)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep),
            onPressed: () => setState(() => edges.clear()),
            tooltip: '모든 연결 삭제',
          ),
          IconButton(icon: const Icon(Icons.play_arrow), onPressed: _runFlow, tooltip: '실행'),
        ],
      ),
      body: Row(
        children: [
          _buildPalette(),                               // 왼쪽 팔레트
          const VerticalDivider(width: 1),
          Expanded(
            child: Stack(
              children: [
                _buildCanvas(),                          // 오른쪽 캔버스
                // 미니맵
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
                        painter: _MiniMapPainter(nodes: nodes.values.toList()),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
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
          print('[Palette] Drag canceled for: $label at offset: $offset, velocity: $velocity');
        },
        onDragEnd: (details) {
          print('[Palette] Drag ended for: $label at offset: ${details.offset}, wasAccepted: ${details.wasAccepted}');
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
          const Text('모듈 팔레트', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          item(NodeType.start, Icons.play_arrow_rounded, 'Start', const Color(0xFF22C55E)),
          item(NodeType.connect, Icons.link_rounded, 'Connect (Modbus)', const Color(0xFF6366F1)),
          item(NodeType.readReg, Icons.download_rounded, 'Read Holding', const Color(0xFF3B82F6)),
          item(NodeType.writeReg, Icons.upload_rounded, 'Write Holding', const Color(0xFFEF4444)),
          item(NodeType.Joint, Icons.find_replace_outlined, 'Joint', const Color(0xFFEA2643)),
          item(NodeType.end, Icons.stop_rounded, 'End', const Color(0xFFF59E0B)),
          item(NodeType.socket, Icons.cast_rounded, 'Socket', const Color(0xA2ACFCFC)),
          const SizedBox(height: 20),
          const Text('팁: 끌어서\n우측 캔버스에 놓으세요.', style: TextStyle(fontSize: 12, color: Colors.black54)),
        ],
      ),
    );
  }

  Widget _paletteTile(IconData ic, String label, Color c, {bool dragging = false}) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: dragging ? c.withOpacity(.15) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withOpacity(.45)),
        boxShadow: dragging ? null : const [BoxShadow(blurRadius: 10, spreadRadius: -8, offset: Offset(0, 10), color: Colors.black26)],
      ),
      child: Row(
        children: [
          CircleAvatar(backgroundColor: c.withOpacity(.15), child: Icon(ic, color: c, size: 18)),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }

  // ========================= Canvas =========================
  Widget _buildCanvas() {
    return LayoutBuilder(builder: (context, constraints) {
      print('[Canvas] Building canvas with constraints: $constraints');
      return DragTarget<NodeType>(
        onWillAcceptWithDetails: (details) {
          print('[Canvas] Will accept: ${details.data} at offset: ${details.offset}');
          return true;
        },
        onAcceptWithDetails: (details) {
          print('[Canvas] Accept triggered! Type: ${details.data}, offset: ${details.offset}');

          WidgetsBinding.instance.addPostFrameCallback((_) {
            final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
            print('[Canvas] RenderBox found: ${box != null}');
            if (box != null && box.hasSize) {
              final local = box.globalToLocal(details.offset);
              print('[Canvas] Local position: $local');
              final id = 'n${DateTime.now().microsecondsSinceEpoch}';
              setState(() {
                nodes[id] = FlowNode(id: id, type: details.data, pos: local - const Offset(100, 50)); // 중심 정렬
              });
              print('[Canvas] Created node: $id at position: ${nodes[id]?.pos}');
            } else {
              print('[Canvas] RenderBox not ready, using fallback position');
              final id = 'n${DateTime.now().microsecondsSinceEpoch}';
              setState(() {
                nodes[id] = FlowNode(id: id, type: details.data, pos: const Offset(400, 300));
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
                child: Stack(
                  key: _canvasKey,
                  clipBehavior: Clip.none,
                  children: [
                    // 배경 그리드
                    CustomPaint(size: const Size(10000, 8000), painter: _DotGridPainter()),
                    // 간선
                    GestureDetector(
                      onTapDown: (details) => _onEdgeTap(details.localPosition),
                      child: CustomPaint(
                        size: const Size(10000, 8000),
                        painter: _EdgePainter(
                          nodes: nodes,
                          edges: edges.toList(),
                        ),
                      ),
                    ),
                    // 노드
                    ...nodes.values.map((n) => _buildNode(n)),
                  ],
                ),
              ),
            ),
            ),
          );
        },
      );
    });
  }

  // ========================= Node =========================
  Widget _buildNodeCard(FlowNode node, _NodeTheme theme, Size size) {
    return Container(
      width: size.width,
      height: size.height,
      decoration: BoxDecoration(
        color: theme.bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: node.statusColor ?? theme.border, width: node.statusColor != null ? 2 : 1),
        boxShadow: const [BoxShadow(blurRadius: 18, spreadRadius: -10, offset: Offset(0, 16), color: Colors.black26)],
      ),
      child: Column(
        children: [
          // header
          Container(
            height: 36,
            decoration: BoxDecoration(
              color: theme.header,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(theme.icon, size: 18, color: theme.fgOnHeader),
                const SizedBox(width: 8),
                Text(_nodeTitle(node.type),
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: theme.fgOnHeader)),
                const Spacer(),
                _badge(theme.badgeText, theme.badgeColor),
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
                    Text(_paramSummary(node),
                        style: const TextStyle(fontSize: 12, color: Colors.black87, height: 1.25)),
                    if (node.status != null) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: (node.statusColor ?? Colors.grey).withOpacity(0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          node.status!,
                          style: TextStyle(
                            fontSize: node.type == NodeType.Joint ? 14 : 12,
                            fontWeight: FontWeight.w700,
                            color: node.statusColor ?? Colors.grey,
                            height: node.type == NodeType.Joint ? 1.2 : 1.1,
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
    final size = node.size;

    // 포트 좌표(캔버스 기준) 계산 함수
    Offset outPortCenter() => node.pos + Offset(size.width, size.height / 2);
    Offset inPortCenter() => node.pos + Offset(0, size.height / 2);

    return Positioned(
      left: node.pos.dx,
      top: node.pos.dy,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (details) {
          print('[Node] Pan start: ${node.id} at pos=${node.pos}');
          // InteractiveViewer 패닝 비활성화
          setState(() => _isDraggingNode = true);
        },
        onPanUpdate: (details) {
          print('[Node] Pan update: ${node.id} delta=${details.delta}, current pos=${node.pos}');
          // delta를 직접 노드 위치에 더하기
          setState(() {
            node.pos = node.pos + details.delta;
          });
          print('[Node] New pos: ${node.pos}');
        },
        onPanEnd: (details) {
          print('[Node] Pan end: ${node.id} final pos=${node.pos}');
          // InteractiveViewer 패닝 재활성화
          setState(() => _isDraggingNode = false);
        },
        onPanCancel: () {
          print('[Node] Pan cancel: ${node.id}');
          // InteractiveViewer 패닝 재활성화
          setState(() => _isDraggingNode = false);
        },
        onTap: () {
          // 단일 클릭 - 선택 효과
        },
        onDoubleTap: () => _editNodeParams(node),
        onSecondaryTapDown: (details) => _showNodeMenu(context, node, details.globalPosition),
        child: MouseRegion(
          cursor: SystemMouseCursors.move,
          child: Stack(
          clipBehavior: Clip.none,
          children: [
            // 카드
            _buildNodeCard(node, theme, size),

            // 입력 포트(왼쪽) - 드롭 타겟
            Positioned(
              left: -8,
              top: size.height / 2 - 8,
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
                    return Container(
                      width: 16,
                      height: 16,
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
                    );
                  },
                ),
              ),
            ),

            // 출력 포트(오른쪽) - 드래그 시작
            Positioned(
              right: -8,
              top: size.height / 2 - 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Draggable<String>(
                  data: node.id,
                  dragAnchorStrategy: pointerDragAnchorStrategy,
                  feedback: Container(
                    width: 16,
                    height: 16,
                    decoration: const BoxDecoration(
                      color: Color(0xFF6366F1),
                      shape: BoxShape.circle,
                    ),
                  ),
                  childWhenDragging: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: const Color(0xFF6366F1).withOpacity(0.5),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFF6366F1), width: 2),
                    ),
                  ),
                  child: _outPortVisual(),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  // 포트 (입력/출력)
  Widget _portCircle({required bool isInput}) {
    return Container(
      width: 16, height: 16,
      decoration: BoxDecoration(
        color: (isInput ? const Color(0xFF22C55E) : const Color(0xFF6366F1)).withOpacity(0.2),
        shape: BoxShape.circle,
        border: Border.all(
          color: isInput ? const Color(0xFF22C55E) : const Color(0xFF6366F1),
          width: 2
        ),
      ),
    );
  }

  // 출력 포트 비주얼
  Widget _outPortVisual() {
    return _portCircle(isInput: false);
  }

  // 간선 클릭 시 삭제
  void _onEdgeTap(Offset tapPos) {
    const threshold = 10.0;
    FlowEdge? toRemove;

    for (final e in edges) {
      final a = nodes[e.fromId];
      final b = nodes[e.toId];
      if (a == null || b == null) continue;

      final p1 = a.pos + Offset(a.size.width, a.size.height / 2);
      final p2 = b.pos + Offset(0, b.size.height / 2);

      // 베지어 곡선 근처인지 체크 (간단히 선분 거리로 근사)
      if (_distanceToLineSegment(tapPos, p1, p2) < threshold) {
        toRemove = e;
        break;
      }
    }

    if (toRemove != null) {
      setState(() => edges.remove(toRemove));
    }
  }

  double _distanceToLineSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final ap = p - a;
    final proj = (ap.dx * ab.dx + ap.dy * ab.dy) / (ab.dx * ab.dx + ab.dy * ab.dy);
    final clamp = proj.clamp(0.0, 1.0);
    final closest = a + ab * clamp;
    return (p - closest).distance;
  }

  // ========================= Node Menu =========================
  Future<void> _showNodeMenu(BuildContext context, FlowNode node, Offset position) async {
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx, position.dy),
      items: [
        const PopupMenuItem(value: 'edit', child: Row(children: [Icon(Icons.edit, size: 18), SizedBox(width: 8), Text('매개변수 편집')])),
        const PopupMenuItem(value: 'disconnect', child: Row(children: [Icon(Icons.link_off, size: 18), SizedBox(width: 8), Text('모든 연결 해제')])),
        const PopupMenuItem(value: 'delete', child: Row(children: [Icon(Icons.delete, size: 18, color: Colors.red), SizedBox(width: 8), Text('노드 삭제', style: TextStyle(color: Colors.red))])),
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
        setState(() {
          edges.removeWhere((e) => e.fromId == node.id || e.toId == node.id);
          nodes.remove(node.id);
        });
        break;
    }
  }

  // ========================= Params Sheet =========================
  Future<void> _editNodeParams(FlowNode node) async {
    await showModalBottomSheet(
      context: context, isScrollControlled: true,
      builder: (_) => _ParamSheet(node: node, onSave: (m) => setState(() => node.params = m)),
    );
  }

  // ========================= Run (Mock) =========================
  Future<void> _runFlow() async {
    _stopJointPolling(); // 새 실행 전에 폴링 정리
    // 모든 노드 상태 초기화
    for (final node in nodes.values) {
      node.status = null;
      node.statusColor = null;
    }
    setState(() {});

    final order = _topoOrder();
    final log = StringBuffer();
    final ctx = <String, dynamic>{};
    MockModbus? client;

    for (final node in order) {
      // 실행 중 표시
      setState(() {
        node.status = '실행 중...';
        node.statusColor = Colors.blue;
      });

      log.writeln('> ${_nodeTitle(node.type)}  params=${node.params}');
      await Future.delayed(const Duration(milliseconds: 300));

      try {
        switch (node.type) {
          case NodeType.start:
            setState(() {
              node.status = '시작됨';
              node.statusColor = Colors.green;
            });
            break;
          case NodeType.Joint:
            if (client == null) {
              log.writeln('  ! not connected');
              setState(() {
                node.status = '오류: 연결 안됨';
                node.statusColor = Colors.red;
              });
              break;
            }
            _startJointPolling(client, node, log, ctx);
            break;
          case NodeType.connect:
            _stopJointPolling();
            client?.close();
            final ip = node.params['ip'] ?? '127.0.0.1';
            final port = node.params['port'] ?? 502;
            client = MockModbus(ip, port);
            await client.connect();
            log.writeln('  - connected to $ip:$port');
            setState(() {
              node.status = '연결 성공: $ip:$port';
              node.statusColor = Colors.green;
            });
            break;
          case NodeType.socket:
            final ip = node.params['ip'] ?? '127.0.0.1';
            final port = (node.params['port'] ?? 502) as int;
            final msg = (node.params['message'] ?? '').toString();
            try {
              final sock = await Socket.connect(ip, port, timeout: const Duration(seconds: 5));
              sock.add(utf8.encode(msg));
              await sock.flush();
              await sock.close();
              log.writeln('  - socket send to $ip:$port => "$msg"');
              setState(() {
                node.status = 'Socket 전송 완료';
                node.statusColor = Colors.green;
              });
            } catch (e) {
              log.writeln('  ! socket error: $e');
              setState(() {
                node.status = 'Socket 오류: $e';
                node.statusColor = Colors.red;
              });
            }
            break;
          case NodeType.readReg:
            if (client == null) {
              log.writeln('  ! not connected');
              setState(() {
                node.status = '오류: 연결 안됨';
                node.statusColor = Colors.red;
              });
              break;
            }
            final addr = (node.params['addr'] ?? 0) as int;
            final count = (node.params['count'] ?? 1) as int;
            final saveAs = (node.params['saveAs'] ?? 'v') as String;
            final data = await client.readHoldingRegisters(addr, count);
            ctx[saveAs] = data;
            log.writeln('  - read[$addr,$count] => $data saved as $saveAs');
            setState(() {
              node.status = '읽기 성공: $data';
              node.statusColor = Colors.green;
            });
            break;
          case NodeType.writeReg:
            if (client == null) {
              log.writeln('  ! not connected');
              setState(() {
                node.status = '오류: 연결 안됨';
                node.statusColor = Colors.red;
              });
              break;
            }
            final addr = (node.params['addr'] ?? 0) as int;
            final valueParam = node.params['value'];
            log.writeln('  - valueParam type: ${valueParam.runtimeType}, value: "$valueParam"');
            log.writeln('  - ctx: $ctx');
            final value = _resolveValue(valueParam, ctx);
            log.writeln('  - resolved value: $value');
            await client.writeSingleRegister(addr, value);
            log.writeln('  - write[$addr] <= $value');
            setState(() {
              node.status = '쓰기 성공: $value';
              node.statusColor = Colors.green;
            });
            break;
          case NodeType.end:
            if (_JointTimer == null) {
              client?.close();
              log.writeln('  - done (connection closed)');
            } else {
              log.writeln('  - done (Joint polling 계속 진행 중)');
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
    }

    if (!mounted) return;
    showDialog(context: context, builder: (_) => AlertDialog(
      title: const Text('실행 로그'),
      content: SingleChildScrollView(child: Text(log.toString())),
      actions: [
        TextButton(
          onPressed: () {
            // 모든 상태 초기화
            for (final node in nodes.values) {
              node.status = null;
              node.statusColor = null;
            }
            setState(() {});
            Navigator.pop(context);
          },
          child: const Text('상태 초기화'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('확인')),
      ],
    ));
  }

  void _startJointPolling(MockModbus client, FlowNode node, StringBuffer log, Map<String, dynamic> ctx) {
    const addr = 270; // 270: Joint1, 271: Joint2
    const int _jointScale = 100; // 0.01deg ?? -> ? // 0.1deg ?? ? ? ? ??? ?? // 모드버스 joint 값은 0.1도 단위 그대로 전달됨
    _stopJointPolling(); // 기존 폴링 정리
    _JointClient = client;

    Future<void> readOnce() async {
      if (_JointReading) return;
      _JointReading = true;
      try {
        // 270 ~275
        final data = await _JointClient?.readHoldingRegisters(addr, 6);
        final raw1 = (data != null && data.isNotEmpty) ? data[0] : null;           // Joint1
        final raw2 = (data != null && data.length > 1) ? data[1] : null;           // Joint2
        final raw3 = (data != null && data.length > 1) ? data[2] : null;           // Joint3
        final raw4 = (data != null && data.length > 1) ? data[3] : null;           // Joint4
        final raw5 = (data != null && data.length > 1) ? data[4] : null;           // Joint5
        final raw6 = (data != null && data.length > 1) ? data[5] : null;           // Joint6

        final signed1 = raw1 != null ? _toInt16(raw1) : null;
        final signed2 = raw2 != null ? _toInt16(raw2) : null;
        final signed3 = raw3 != null ? _toInt16(raw3) : null;
        final signed4 = raw4 != null ? _toInt16(raw4) : null;
        final signed5 = raw5 != null ? _toInt16(raw5) : null;
        final signed6 = raw6 != null ? _toInt16(raw6) : null;

        final deg1 = signed1 != null ? signed1 / _jointScale : null; // 0.1 → 도
        final deg2 = signed2 != null ? signed2 / _jointScale : null; // 0.1 → 도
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
        if  (signed3 != null) {
          ctx['Joint 272'] = signed3;
          ctx['Joint 272_deg'] = deg3;
          ctx['joint 272_raw'] = raw3;
        }
        if  (signed4 != null) {
          ctx['Joint 273'] = signed4;
          ctx['Joint 273_deg'] = deg4;
          ctx['Joint 273_raw'] = raw4;
        } 
        if  (signed5 != null) {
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
          final whole = absVal ~/ 100;
          final frac = absVal % 100;
          final s = '$sign$whole.${frac.toString().padLeft(2, '0')}';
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
          node.statusColor = (deg1 ?? deg2 ?? deg3 ?? deg4 ?? deg5 ?? deg6) == null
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

    // 첫 즉시 읽기
    readOnce();
    // 주기적 읽기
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

  int _toInt16(int value) => value > 0x7FFF ? value - 0x10000 : value;

  int _resolveValue(dynamic v, Map<String, dynamic> ctx) {
    // 1. 배열 참조 (예: r100[0])
    if (v is String && v.contains('[') && v.contains(']')) {
      final name = v.split('[').first;
      final idx = int.tryParse(v.substring(v.indexOf('[') + 1, v.indexOf(']'))) ?? 0;
      final arr = ctx[name];
      if (arr is List<int> && idx >= 0 && idx < arr.length) return arr[idx];
    }

    // 2. 변수 참조 (예: r100)
    if (v is String && ctx.containsKey(v)) {
      final val = ctx[v];
      if (val is int) return val;
      if (val is List<int> && val.isNotEmpty) return val.first;
    }
  
    // 3. 정수 타입
    if (v is int) return v;

    // 4. 숫자 문자열 파싱 (예: "123")
    if (v is String) {
      final parsed = int.tryParse(v.trim());
      if (parsed != null) return parsed;
    }

    // 5. 기본값
    return 0;
  }

  List<FlowNode> _topoOrder() {
    final indeg = {for (final id in nodes.keys) id: 0};
    for (final e in edges) {
      indeg[e.toId] = (indeg[e.toId] ?? 0) + 1;
    }
    final q = <String>[...indeg.entries.where((e) => e.value == 0).map((e) => e.key)];
    final out = <FlowNode>[];
    final adj = <String, List<String>>{};
    for (final e in edges) {
      adj.putIfAbsent(e.fromId, () => []).add(e.toId);
    }
    while (q.isNotEmpty) {
      final u = q.removeAt(0);
      out.add(nodes[u]!);
      for (final v in adj[u] ?? const []) {
        indeg[v] = (indeg[v] ?? 0) - 1;
        if (indeg[v] == 0) q.add(v);
      }
    }
    if (out.length != nodes.length) { // fallback
      out.clear(); out.addAll(nodes.values);
    }
    return out;
  }

  // ========================= Helpers =========================

  _NodeTheme _nodeTheme(NodeType t) {
    switch (t) {
      case NodeType.start:
        return _NodeTheme(header: const Color(0xFFDCFCE7), bg: Colors.white, border: const Color(0xFF22C55E),
          fgOnHeader: const Color(0xFF14532D), icon: Icons.play_arrow_rounded, badgeText: 'start', badgeColor: const Color(0xFF22C55E));
      case NodeType.connect:
        return _NodeTheme(header: const Color(0xFFE0E7FF), bg: Colors.white, border: const Color(0xFF6366F1),
          fgOnHeader: const Color(0xFF1E1B4B), icon: Icons.link_rounded, badgeText: 'conn', badgeColor: const Color(0xFF6366F1));
      case NodeType.readReg:
        return _NodeTheme(header: const Color(0xFFDBEAFE), bg: Colors.white, border: const Color(0xFF3B82F6),
          fgOnHeader: const Color(0xFF0C4A6E), icon: Icons.download_rounded, badgeText: 'read', badgeColor: const Color(0xFF3B82F6));
      case NodeType.writeReg:
        return _NodeTheme(header: const Color(0xFFFEE2E2), bg: Colors.white, border: const Color(0xFFEF4444),
          fgOnHeader: const Color(0xFF7F1D1D), icon: Icons.upload_rounded, badgeText: 'write', badgeColor: const Color(0xFFEF4444));
      case NodeType.end:
        return _NodeTheme(header: const Color(0xFFFDE68A), bg: Colors.white, border: const Color(0xFFF59E0B),
          fgOnHeader: const Color(0xFF78350F), icon: Icons.stop_rounded, badgeText: 'end', badgeColor: const Color(0xFFF59E0B));
      case NodeType.Joint:
        return _NodeTheme(header: const Color(0xFFFFE4E6), bg: Colors.white, border: const Color(0xFFE11D48),
          fgOnHeader: const Color(0xFF881337), icon: Icons.find_replace_outlined, badgeText: 'Joint', badgeColor: const Color(0xFFE11D48));
      case NodeType.socket:
        return _NodeTheme(header: const Color(0xFFE0F2FE), bg: Colors.white, border: const Color(0xFF0284C7),
          fgOnHeader: const Color(0xFF0B3B63), icon: Icons.cast_rounded, badgeText: 'socket', badgeColor: const Color(0xFF0284C7));
    }
  }

  String _nodeTitle(NodeType t) => switch 
  
  (t) {
    NodeType.start => 'Start',
    NodeType.connect => 'Connect (Modbus)',
    NodeType.Joint => "Joint",
    NodeType.socket => 'Socket',
    NodeType.readReg => 'Read Holding',
    NodeType.writeReg => 'Write Holding',
    NodeType.end => 'End',
  };

  String _paramSummary(FlowNode n) => switch (n.type) {
    NodeType.connect => 'IP: ${n.params['ip'] ?? '-'}\nPort: ${n.params['port'] ?? '-'}',
    NodeType.readReg => 'Addr: ${n.params['addr'] ?? 0}\nCount: ${n.params['count'] ?? 1}\nSave: ${n.params['saveAs'] ?? 'v'}',
    NodeType.writeReg => 'Addr: ${n.params['addr'] ?? 0}\nValue: ${n.params['value'] ?? 0}',
    NodeType.Joint => '',
    NodeType.socket => 'IP: ${n.params['ip'] ?? '-'}\nPort: ${n.params['port'] ?? '-'}\nMsg: ${n.params['message'] ?? ''}',
    _ => '—',
  };


  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withOpacity(.15),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: color.withOpacity(.4)),
    ),
    child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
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

    // 간선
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
    final tri = Path()..moveTo(tip.dx, tip.dy)..lineTo(p2.dx, p2.dy)..lineTo(p3.dx, p3.dy)..close();
    canvas.drawPath(tri, Paint()..style = PaintingStyle.fill..color = c);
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

    // 전체 노드의 범위 계산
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

    // 스케일 계산 (여백 포함)
    const margin = 10.0;
    final scaleX = (size.width - margin * 2) / contentWidth;
    final scaleY = (size.height - margin * 2) / contentHeight;
    final scale = min(scaleX, scaleY);

    // 중앙 정렬을 위한 오프셋
    final offsetX = (size.width - contentWidth * scale) / 2 - minX * scale;
    final offsetY = (size.height - contentHeight * scale) / 2 - minY * scale;

    // 노드 그리기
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
  void initState() { super.initState(); m = {...widget.node.params}; }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_title(widget.node.type), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ..._fields(widget.node.type),
            const SizedBox(height: 12),
            Row(children: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              const Spacer(),
              FilledButton(onPressed: () { widget.onSave(m); Navigator.pop(context); }, child: const Text('Save')),
            ])
          ]),
        ),
      ),
    );
  }

  String _title(NodeType t) => switch (t) {
    NodeType.connect => 'Connect Params',
    NodeType.readReg => 'Read Register Params',
    NodeType.writeReg => 'Write Register Params',
    NodeType.socket => 'Socket Params',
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
      _tf('Value(Int', 'value', '123'),
    ],
    NodeType.socket => [
      _tf('Socket IP', 'ip', '192.168.0.10'),
      _tf('Socket Port', 'port', '12345', number: true),
      _tf('Message to send', 'message', 'hello'),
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
        decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()),
        onChanged: (v) => m[key] = number ? int.tryParse(v) ?? 0 : v,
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

// ========================= Modbus TCP Client =========================
class MockModbus {
  MockModbus(this.ip, this.port);
  final String ip;
  final int port;
  Socket? _socket;
  int _transactionId = 0;
  final List<int> _buffer = [];

  Future<void> connect() async {
    try {
      _socket = await Socket.connect(ip, port, timeout: const Duration(seconds: 5));
      // 소켓 데이터를 버퍼에 계속 저장
      _socket!.listen((data) {
        _buffer.addAll(data);
      });
    } catch (e) {
      throw Exception('연결 실패: $e');
    }
  }

  void close() {
    _socket?.close();
    _socket = null;
    _buffer.clear();
  }

  // 버퍼에서 응답 읽기
  Future<Uint8List> _readResponse(int expectedLength) async {
    final startTime = DateTime.now();
    while (_buffer.length < expectedLength) {
      await Future.delayed(const Duration(milliseconds: 10));
      if (DateTime.now().difference(startTime).inSeconds > 3) {
        throw Exception('응답 시간 초과');
      }
    }
    final response = Uint8List.fromList(_buffer.sublist(0, expectedLength));
    _buffer.removeRange(0, expectedLength);
    return response;
  }

  // Modbus TCP 프레임 생성
  Uint8List _buildModbusFrame(int functionCode, Uint8List data) {
    _transactionId = (_transactionId + 1) % 65536;
    final frame = BytesBuilder();

    // MBAP Header
    frame.add(_uint16ToBytes(_transactionId)); // Transaction ID
    frame.add([0x00, 0x00]);                    // Protocol ID (0 = Modbus)
    frame.add(_uint16ToBytes(data.length + 2)); // Length
    frame.addByte(0x01);                        // Unit ID
    frame.addByte(functionCode);                // Function Code
    frame.add(data);                            // Data

    return frame.toBytes();
  }

  Uint8List _uint16ToBytes(int value) {
    return Uint8List.fromList([
      (value >> 8) & 0xFF,  // High byte
      value & 0xFF,         // Low byte
    ]);
  }

  int _bytesToUint16(int high, int low) {
    return (high << 8) | low;
  }

  // 0x03 READ_HOLDING_REGISTERS
  Future<List<int>> readHoldingRegisters(int startAddr, int count) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(startAddr)); // Starting Address
    data.add(_uint16ToBytes(count));     // Quantity of Registers

    final frame = _buildModbusFrame(0x03, data.toBytes());
    _socket!.add(frame);

    // 최소 응답 헤더 읽기 (MBAP 7바이트 + Function Code 1바이트 + Byte Count 1바이트)
    final header = await _readResponse(9);

    // MBAP Header 검증
    final responseTransId = _bytesToUint16(header[0], header[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = header[7];

    // 에러 체크 (Function Code에 0x80 비트가 설정되어 있으면 에러)
    if (functionCode & 0x80 != 0) {
      final exceptionCode = header[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x03) {
      throw Exception('Function Code 불일치: 예상 0x03, 실제 0x${functionCode.toRadixString(16)}');
    }

    final byteCount = header[8];

    // 나머지 데이터 읽기
    final dataBytes = await _readResponse(byteCount);

    // 레지스터 값 추출 (각 레지스터는 2바이트)
    final registers = <int>[];
    for (int i = 0; i < byteCount; i += 2) {
      final high = dataBytes[i];
      final low = dataBytes[i + 1];
      registers.add(_bytesToUint16(high, low));
    }

    return registers;
  }

  // 0x06 WRITE_SINGLE_REGISTER
  Future<void> writeSingleRegister(int addr, int value) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(addr));  // Register Address
    data.add(_uint16ToBytes(value)); // Register Value

    final frame = _buildModbusFrame(0x06, data.toBytes());
    _socket!.add(frame);

    // 응답 읽기 (MBAP 7바이트 + Function Code 1바이트 + Address 2바이트 + Value 2바이트 = 12바이트)
    final response = await _readResponse(12);

    // MBAP Header 검증
    final responseTransId = _bytesToUint16(response[0], response[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = response[7];

    // 에러 체크
    if (functionCode & 0x80 != 0) {
      final exceptionCode = response[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x06) {
      throw Exception('Function Code 불일치: 예상 0x06, 실제 0x${functionCode.toRadixString(16)}');
    }

    // 응답에서 주소와 값 추출 (echo back 검증)
    final responseAddr = _bytesToUint16(response[8], response[9]);
    final responseValue = _bytesToUint16(response[10], response[11]);

    // 요청한 값과 응답 값이 일치하는지 확인
    if (responseAddr != addr) {
      throw Exception('주소 불일치: 요청=$addr, 응답=$responseAddr');
    }

    if (responseValue != value) {
      throw Exception('값 불일치: 요청=$value, 응답=$responseValue');
    }
  }
}