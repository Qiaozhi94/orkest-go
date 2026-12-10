// ATELIER PATCH（仓根 ATELIER_PATCHES.md「客户端白名单」；Atelier F044 T053 / IR-003 / Q-031）：
// 手机侧白名单按命名空间放行 Atelier 门面——与 Host 侧自维护插件（Qiaozhi94/ds-harness-remote
// packages/plugin/tests/atelier-allowlist.test.ts）同一条规则：`atelier<标识符>/<标识符>`。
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
      expect(opens, greaterThan(0), reason: 'atelier* 不在门口被拒，而是去打开会话');
    });
  });
}
