part of 'app.dart';

// Node type definitions.
enum NodeType {
  start,
  connect,
  readReg,
  writeReg,
  wait,
  whileLoop,
  end,
  Joint,
  socket,
  socketRead,
  socketServer,
}

class FlowNode {
  FlowNode({
    required this.id,
    required this.type,
    required this.pos,
    this.params = const {},
  });

  final String id;
  final NodeType type;
  Offset pos; // Top-left position in canvas coordinates.
  Map<String, dynamic> params;
  String? status;
  Color? statusColor;

  Size get size {
    switch (type) {
      case NodeType.Joint:
        return const Size(380, 250);
      default:
        return const Size(260, 130);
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

class MockModbus {
  MockModbus(this.ip, this.port);

  final String ip;
  final int port;
  Socket? _socket;
  int _transactionId = 0;
  final List<int> _buffer = [];

  Future<void> connect() async {
    try {
      _socket = await Socket.connect(
        ip,
        port,
        timeout: const Duration(seconds: 5),
      );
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

  Uint8List _buildModbusFrame(int functionCode, Uint8List data) {
    _transactionId = (_transactionId + 1) % 65536;
    final frame = BytesBuilder();

    frame.add(_uint16ToBytes(_transactionId));
    frame.add([0x00, 0x00]);
    frame.add(_uint16ToBytes(data.length + 2));
    frame.addByte(0x01);
    frame.addByte(functionCode);
    frame.add(data);

    return frame.toBytes();
  }

  Uint8List _uint16ToBytes(int value) {
    return Uint8List.fromList([(value >> 8) & 0xFF, value & 0xFF]);
  }

  int _bytesToUint16(int high, int low) {
    return (high << 8) | low;
  }

  Future<List<int>> readHoldingRegisters(int startAddr, int count) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(startAddr));
    data.add(_uint16ToBytes(count));

    final frame = _buildModbusFrame(0x03, data.toBytes());
    _socket!.add(frame);

    final header = await _readResponse(9);

    final responseTransId = _bytesToUint16(header[0], header[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = header[7];

    if (functionCode & 0x80 != 0) {
      final exceptionCode = header[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x03) {
      throw Exception(
        'Function Code 불일치: 예상 0x03, 실제 0x${functionCode.toRadixString(16)}',
      );
    }

    final byteCount = header[8];
    final dataBytes = await _readResponse(byteCount);

    final registers = <int>[];
    for (int i = 0; i < byteCount; i += 2) {
      final high = dataBytes[i];
      final low = dataBytes[i + 1];
      registers.add(_bytesToUint16(high, low));
    }

    return registers;
  }

  Future<void> writeSingleRegister(int addr, int value) async {
    if (_socket == null) throw Exception('연결되지 않음');

    final data = BytesBuilder();
    data.add(_uint16ToBytes(addr));
    data.add(_uint16ToBytes(value));

    final frame = _buildModbusFrame(0x06, data.toBytes());
    _socket!.add(frame);

    final response = await _readResponse(12);

    final responseTransId = _bytesToUint16(response[0], response[1]);
    if (responseTransId != _transactionId) {
      throw Exception('Transaction ID 불일치');
    }

    final functionCode = response[7];

    if (functionCode & 0x80 != 0) {
      final exceptionCode = response[8];
      throw Exception('Modbus 예외: 0x${exceptionCode.toRadixString(16)}');
    }

    if (functionCode != 0x06) {
      throw Exception(
        'Function Code 불일치: 예상 0x06, 실제 0x${functionCode.toRadixString(16)}',
      );
    }

    final responseAddr = _bytesToUint16(response[8], response[9]);
    final responseValue = _bytesToUint16(response[10], response[11]);

    if (responseAddr != addr) {
      throw Exception('주소 불일치: 요청=$addr, 응답=$responseAddr');
    }

    if (responseValue != value) {
      throw Exception('값 불일치: 요청=$value, 응답=$responseValue');
    }
  }
}
