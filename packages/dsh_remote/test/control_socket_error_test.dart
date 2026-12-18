// ATELIER PATCH 17 (Atelier BUG-20261203001)：dart:io 的 WebSocket 在底层 socket 出错（连接被重置、TLS 断开）时
// 不把错误交给监听方，而是以本地合成的 1002（protocolError、closeReason 为 null）结束流；浏览器 / ws 在同样情形
// 报 1006。Control 关闭分类照搬 TS 的表（1002 不可重试），于是中继重启时手机端被判成终止、不再重连。
// 这里用一个可控的假 Socket 驱动 dart:io 真实的 WebSocket（fromUpgradedSocket），不依赖内核发 RST。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_remote/src/transport/relay_transport.dart';
import 'package:dsh_remote/src/transport/transport.dart';
import 'package:test/test.dart';

/// 升级后的 TCP 连接的另一端：测试往里塞服务端帧或让它出错，客户端写出的字节只记下「写过」。
class _PeerSocket extends Stream<Uint8List> implements Socket {
  final _incoming = StreamController<Uint8List>();
  final _done = Completer<void>();
  final wrote = Completer<void>();

  /// 服务端发来的字节（服务端帧不加掩码）。
  void serverBytes(List<int> bytes) => _incoming.add(Uint8List.fromList(bytes));

  /// 底层连接出错，如对端重启导致的 RST。
  void fail(Object error) => _incoming.addError(error);

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _incoming.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  void add(List<int> data) {
    if (!wrote.isCompleted) wrote.complete();
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final data in stream) {
      add(data);
    }
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
    if (!_incoming.isClosed) unawaited(_incoming.close());
  }

  @override
  Future<void> get done => _done.future;

  @override
  void destroy() => unawaited(close());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 服务端发来的 Close 帧：code 1002，不带原因文字。
const _closeFrame1002 = [0x88, 0x02, 0x03, 0xEA];

const _reset = SocketException('Connection reset by peer', osError: OSError('Connection reset by peer', 104));

Future<RemoteTransportException> _connectError(_PeerSocket peer, void Function() afterHello) async {
  unawaited(peer.wrote.future.then((_) => afterHello()));
  try {
    final transport = await RelayTransport.connect(
      url: Uri.parse('ws://127.0.0.1:1/ws/v1/connect'),
      deviceId: 'phone',
      accessToken: 'token',
      hostDeviceId: 'host',
      timeout: const Duration(seconds: 5),
      connector: (_, _) async => WebSocket.fromUpgradedSocket(peer, serverSide: false),
    );
    await transport.close();
    fail('connected');
  } on RemoteTransportException catch (error) {
    return error;
  }
}

void main() {
  group('dart:io 的关闭码（升级 Dart / Flutter 时先看这组）', () {
    test('底层 socket 出错：本地合成 1002，closeReason 为 null', () async {
      final peer = _PeerSocket();
      final ws = WebSocket.fromUpgradedSocket(peer, serverSide: false);
      final closed = Completer<void>();
      ws.listen((_) {}, onDone: closed.complete);
      peer.fail(_reset);
      await closed.future;
      expect(ws.closeCode, WebSocketStatus.protocolError);
      expect(ws.closeReason, isNull);
    });

    test('对端发来的 1002 Close 帧：closeReason 不是 null（空字符串）', () async {
      final peer = _PeerSocket();
      final ws = WebSocket.fromUpgradedSocket(peer, serverSide: false);
      final closed = Completer<void>();
      ws.listen((_) {}, onDone: closed.complete);
      peer.serverBytes(_closeFrame1002);
      await closed.future;
      expect(ws.closeCode, WebSocketStatus.protocolError);
      expect(ws.closeReason, isNotNull);
    });
  });

  test('Control 连接被重置（中继重启）：可重试的 CONNECTION_FAILED，不当成协议错误', () async {
    final peer = _PeerSocket();
    final error = await _connectError(peer, () => peer.fail(_reset));
    expect(error.code, 'CONNECTION_FAILED');
    expect(error.retryable, isTrue);
    expect(error.closeCode, WebSocketStatus.protocolError);
  });

  test('对端真发来 1002 Close 帧：仍是终止（不改协议错误的语义）', () async {
    final peer = _PeerSocket();
    final error = await _connectError(peer, () => peer.serverBytes(_closeFrame1002));
    expect(error.retryable, isFalse);
  });
}
