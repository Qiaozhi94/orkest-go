// ATELIER PATCH（仓根 ATELIER_PATCHES.md「客户端白名单」；Atelier F044 T053 / IR-003 / Q-031）：
// 手机侧白名单按命名空间放行 Atelier 门面——与 Host 侧自维护插件（Qiaozhi94/ds-harness-remote
// packages/plugin/tests/atelier-allowlist.test.ts）同一条规则：`atelier<标识符>/<标识符>`。
import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

const _allowed = [
  'orkestProjection/coreFacts',
  'orkestProjection/actionInbox',
  'orkestProjection/watchActionInbox',
  'orkestDispatch/send',
  'orkestTasks/listTasks',
  'orkestArtifacts/list',
  'orkestEvidence/claims',
  'orkestNotify/inbox',
];

const _rejected = [
  'atelierProjection/coreFacts',
  'xorkest/foo',
  'Orkest/foo',
  'ORKESTProjection/coreFacts',
  'orkestProjection',
  'orkestProjection/',
  '/orkestProjection/coreFacts',
  'orkestProjection/a/b',
  'orkestProjection/../session/delete',
  'orkest-projection/coreFacts',
  'orkestProjection/core Facts',
  'session/notOnTheList',
];

RemoteTunnelCarrier _carrier(void Function() onOpen) => RemoteTunnelCarrier(
  hostId: 'host-1',
  healthInterval: const Duration(days: 1),
  open: (_) async {
    onOpen();
    throw StateError('test: no Host');
  },
);

void main() {
  group('Orkest 命名空间白名单（ATELIER PATCH）', () {
    test('判定只认 `orkest<标识符>/<标识符>`', () {
      for (final e in _allowed) {
        expect(isOrkestEndpoint(e), isTrue, reason: e);
      }
      for (final e in _rejected) {
        expect(isOrkestEndpoint(e), isFalse, reason: e);
      }
    });

    test('allowsEndpoint：orkest* 放行，上游白名单照旧，其余拒绝', () async {
      final carrier = _carrier(() {});
      addTearDown(carrier.close);
      for (final e in _allowed) {
        expect(carrier.allowsEndpoint(e), isTrue, reason: e);
      }
      for (final e in harnessRemoteAllowlist.take(5)) {
        expect(carrier.allowsEndpoint(e), isTrue, reason: '上游白名单 $e');
      }
      for (final e in _rejected) {
        expect(carrier.allowsEndpoint(e), isFalse, reason: e);
      }
    });

    test('一元调用：清单外与形似名字当场拒绝、不打开会话；orkest* 照常去打开会话', () async {
      var opens = 0;
      final carrier = _carrier(() => opens++);
      addTearDown(carrier.close);
      for (final e in _rejected) {
        final result = await carrier.call(e, const {});
        expect(result, isA<RpcError>(), reason: e);
        final error = (result as RpcError).error;
        expect(error, isA<DshRemoteException>().having((x) => x.code, 'code', 'METHOD_NOT_ALLOWED'), reason: e);
      }
      expect(opens, 0);
      await carrier.call('orkestProjection/coreFacts', const {}).then((_) {}, onError: (_) {});
      expect(opens, greaterThan(0), reason: 'orkest* 不在门口被拒，而是去打开会话');
    });

    test('流式订阅：orkest* 经 harness.remote.stream.open 放行；上游非流端点与名单外仍拒绝', () async {
      final host = _StubRpc({'orkestProjection/watchTaskList', 'orkestProjection/watchActionInbox'});
      final carrier = RemoteTunnelCarrier(
        hostId: 'host-1',
        healthInterval: const Duration(days: 1),
        open: (_) async => RemoteHostSession(rpc: host, capabilities: const [], harnessVersion: '0.2.2-rc.5'),
      );
      addTearDown(carrier.close);
      final link = await carrier.openLink(const MuxOptions());
      final frames = <Map<String, Object?>>[];
      link.start(onFrame: frames.add, onLost: (_, _) {});

      link.open('s-ok-1', 'orkestProjection/watchTaskList', const {'args': <String, Object?>{}});
      link.open('s-ok-2', 'orkestProjection/watchActionInbox', const {'args': <String, Object?>{}});
      await Future<void>.delayed(Duration.zero);
      expect(
        host.calls.map((c) => (c.$1, c.$2['endpoint'])),
        [
          ('harness.remote.stream.open', 'orkestProjection/watchTaskList'),
          ('harness.remote.stream.open', 'orkestProjection/watchActionInbox'),
        ],
        reason: 'orkest* 流式端点不得被 _streamEndpoints 拦成 METHOD_NOT_ALLOWED',
      );
      expect(frames, isEmpty);

      // 非流上游端点与非法前缀仍当场拒绝、不发往 Host。
      link.open('s-bad-1', 'session/list', const {'args': <String, Object?>{}});
      link.open('s-bad-2', 'atelierProjection/watchTaskList', const {'args': <String, Object?>{}});
      await Future<void>.delayed(Duration.zero);
      expect(host.calls, hasLength(2));
      expect(
        frames.map((f) => (f['type'], f['streamId'], (f['error']! as Map)['code'])),
        [
          ('error', 's-bad-1', 'METHOD_NOT_ALLOWED'),
          ('error', 's-bad-2', 'METHOD_NOT_ALLOWED'),
        ],
      );
      await link.close(1000, 'test finished');
    });
  });
}

class _StubRpc implements RemoteRpcClient {
  _StubRpc(this.allowed);

  final Set<String> allowed;
  final calls = <(String, Map<String, Object?>)>[];
  final _done = Completer<SecureChannelClosed>();
  final _events = StreamController<RemoteEvent>.broadcast();

  @override
  Future<SecureChannelClosed> get done => _done.future;
  @override
  Stream<RemoteEvent> get events => _events.stream;
  @override
  bool get isClosed => _done.isCompleted;

  @override
  Future<Object?> call(String method, Object? params, {Duration? timeout}) async {
    final request = params! as Map<String, Object?>;
    calls.add((method, request));
    if (!allowed.contains(request['endpoint'])) {
      throw const RemoteRpcException('METHOD_NOT_ALLOWED', 'not allowed');
    }
    return {'ok': true, 'value': <String, Object?>{}};
  }

  @override
  Future<void> close() async {
    if (isClosed) return;
    _done.complete(const SecureChannelClosed('CLIENT_CLOSED', 'test finished', retryable: false));
    await _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
