// 按 hostId 分槽的连接注册表（F044 T010，design §2 接缝 ③、§5）。
//
// 每个槽持有：Orkest 门面（[OrkestApi]，**只在本文件构造**，结构断言 test/orkest/structure_test.dart）、连接状态机、
// 各列表的最后快照与流订阅。2026-11-29 改版（T057）：连接本身归 dsh-go——dsh-remote 选路、登录、重连都在 dsh-go 里，
// 槽经 [HostClientSource] 拿到当前 Host 的 `DshClient`（**不拥有、不关闭**），探测 Orkest 门面后进 live；连接换了或断了就拆掉
// 门面与订阅，按退避重新探测，把仍有人听的订阅全部重开。本 Feature 同一时刻只打开当前 Host 一个槽（[HostRegistry.openExclusive]，
// 切换时先关旧槽再开新槽，不变量 4）；注册表不限槽数只是代码结构（T018 用两个假槽验互不串）。
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/contract.dart';
import '../api/remote_channel.dart';
import '../diag/rpc_log.dart';
import 'connection_machine.dart';
import 'hosts.dart';

/// 系统网络状态（生产：connectivity_plus；测试：替身）。
class NetworkContext {
  const NetworkContext({required this.online, required this.onWifi});
  final bool online;
  final bool onWifi;
}

/// 某个 Host 此刻的 dsh 连接：dsh-go 建好并持有的 `DshClient` 与它的选路（诊断页显示）。
class HostClient {
  const HostClient(this.client, {this.route = 'relay', this.description = ''});
  final DshClient client;
  final String route;
  final String description;
}

/// 当前 Host 的 dsh 连接来源。生产由挂载层接 dsh-go 的 `activeConnectionProvider`（app/boot.dart）；测试用替身。
abstract interface class HostClientSource {
  /// [hostId] 此刻的连接；没连上（或 dsh-go 当前不是这台 Host）时为 null。
  HostClient? clientFor(String hostId);

  /// 连接有变化（换了新连接、断开、换 Host）时发一个事件。
  Stream<void> get changes;
}

/// 系统网络状态（生产：connectivity_plus；测试：替身）。
abstract interface class NetworkMonitor {
  NetworkContext get current;
  Stream<NetworkContext> get changes;
}

class StaticNetwork implements NetworkMonitor {
  StaticNetwork([this.current = const NetworkContext(online: true, onWifi: false)]);
  @override
  NetworkContext current;
  final _changes = StreamController<NetworkContext>.broadcast();
  @override
  Stream<NetworkContext> get changes => _changes.stream;
  void set(NetworkContext n) {
    current = n;
    _changes.add(n);
  }
}

/// 槽在 live 之外被要求发写（或读）请求。
class NotLive implements Exception {
  const NotLive(this.state);
  final ConnState state;
  @override
  String toString() => 'NotLive(${state.runtimeType})';
}

/// 多步操作绑定发起时的连接。每次调用重新检查，等待中的流随连接一起结束。
class LiveHostOperation {
  LiveHostOperation._(this._slot, this._api, this._lost, this._epoch);

  final HostSlot _slot;
  final OrkestApi _api;
  final Completer<ConnState?> _lost;
  final int _epoch;

  void _check() {
    if (_slot._closed ||
        _slot._suspended ||
        !_slot.state.value.writable ||
        _slot._snapshotEpoch != _epoch ||
        !identical(_slot._api, _api) ||
        !identical(_slot._lost, _lost) ||
        _lost.isCompleted ||
        !identical(_slot._registry.slot(_slot.profile.hostId), _slot) ||
        !identical(_slot._registry.clients.clientFor(_slot.profile.hostId)?.client, _slot._client) ||
        _slot._client?.mux.state != DshConnectionState.connected) {
      throw NotLive(_slot.state.value);
    }
  }

  Future<R> call<R>(Future<R> Function(OrkestApi api) send) => _slot._call(send, check: _check);

  Future<T?> firstFrame<T>(Stream<T> Function(OrkestApi api) watch, Duration timeout) => call((api) async {
    final frames = StreamIterator(watch(api));
    try {
      final ready = await Future.any([
        frames.moveNext(),
        _lost.future.then((_) => false),
      ]).timeout(timeout, onTimeout: () => false);
      return ready ? frames.current : null;
    } finally {
      await frames.cancel();
    }
  });
}

/// 诊断页的数据（FR-010）。
class SlotDiagnostics {
  /// 最近 20 次 RPC 与 20 条错误、契约解码状态（FR-010）。
  final log = RpcLog();
  DateTime? lastReconnectAt;
  String? lastReconnectReason;
  String? pathDescription;
  int reconnects = 0;
  final List<String> recentFailures = [];
  void failure(String s) {
    recentFailures.add(s);
    if (recentFailures.length > 20) recentFailures.removeAt(0);
  }
}

class HostRegistry {
  HostRegistry({
    required this.clients,
    required this.schema,
    required this.network,
    Backoff Function()? backoff,
    this.readyTimeout = const Duration(seconds: 15),
    this.startupGrace = const Duration(seconds: 10),
    DateTime Function()? clock,
  })  : _backoff = backoff ?? Backoff.new,
        _clock = clock ?? DateTime.now;

  final HostClientSource clients;
  final ContractSchema schema;
  final NetworkMonitor network;
  final Backoff Function() _backoff;
  final Duration readyTimeout;

  /// 冷启动 / 恢复前台建连宽限期（BUG-20261216001）：宽限期内暂态未连上保持 [Connecting]，超时后再降级 [Snapshot]。
  final Duration startupGrace;
  final DateTime Function() _clock;
  final Map<String, HostSlot> _slots = {};

  Iterable<HostSlot> get slots => _slots.values;
  HostSlot? slot(String hostId) => _slots[hostId];

  /// 打开 [profile] 的槽，先关闭其它全部槽（流全部结束、连接关闭之后才开新槽；不变量 4）。
  Future<HostSlot> openExclusive(HostProfile profile) async {
    for (final other in _slots.values.where((s) => s.profile.hostId != profile.hostId).toList()) {
      await close(other.profile.hostId);
    }
    return openSlot(profile);
  }

  /// 打开（或取回）一个槽，不动别的槽。App 只经 [openExclusive]；本方法给注册表结构测试用。
  HostSlot openSlot(HostProfile profile) {
    final existing = _slots[profile.hostId];
    if (existing != null) return existing;
    final slot = HostSlot._(this, profile, _backoff());
    _slots[profile.hostId] = slot;
    slot._start();
    return slot;
  }

  Future<void> close(String hostId) async {
    final slot = _slots.remove(hostId);
    await slot?._close();
  }

  Future<void> closeAll() async {
    for (final id in _slots.keys.toList()) {
      await close(id);
    }
  }
}

class _Sub<T> {
  _Sub(this.key, this.open);
  final String key;
  final Stream<T> Function(OrkestApi api) open;
  late final StreamController<(int, T)> controller;
  StreamSubscription<T>? upstream;
  T? last;
  Future<void>? cancelling;
  int generation = 0;
}

class HostSlot {
  HostSlot._(this._registry, this.profile, this._backoff) {
    _connectStartedAt = _registry._clock();
    state = ValueNotifier<ConnState>(const Connecting())..addListener(_protectSnapshots);
  }

  final HostRegistry _registry;
  final HostProfile profile;
  final Backoff _backoff;
  late final ValueNotifier<ConnState> state;
  final diagnostics = SlotDiagnostics();

  DateTime? _connectStartedAt;

  DshClient? _client;
  OrkestApi? _api;
  CoreFacts? _facts;
  bool _closed = false;
  bool _suspended = false;
  bool _snapshotsRevoked = false;
  int _snapshotEpoch = 0;

  bool get snapshotsRevoked => _snapshotsRevoked;

  void _protectSnapshots() {
    if (state.value is Live) _snapshotsRevoked = false;
    if (state.value case RepairNeeded(kind: RepairKind.repair) when !_snapshotsRevoked) {
      _snapshotsRevoked = true;
      _snapshotEpoch++;
      final lost = _lost;
      if (lost != null) _signal(lost, state.value);
      for (final sub in _subs.values.toList()) {
        sub.last = null;
        unawaited(_stopSub(sub));
      }
    }
  }
  Completer<void> _wake = Completer<void>();
  Completer<ConnState?>? _lost;
  final Map<String, _Sub<Object?>> _subs = {};
  Live? _pendingLive;
  StreamSubscription<NetworkContext>? _netSub;
  StreamSubscription<void>? _clientSub;

  /// 当前的 Orkest 门面（只在 live 时有）。
  OrkestApi? get api => _api;
  CoreFacts? get coreFacts => _facts;

  /// dsh 会话模块（`dsh_sessions/`）专用：dsh 的会话 / 工作区接口只经它调用（design §2「不引用的东西」）。
  DshClient? get dshClient => state.value is Live ? _client : null;

  // ---------------------------------------------------------------- 生命周期

  void _start() {
    _netSub = _registry.network.changes.listen((_) => _poke());
    _clientSub = _registry.clients.changes.listen((_) => _onClientChange());
    unawaited(_loop());
  }

  /// 「重新检查」：read_only / repair_needed / 门控停住时由用户触发；退避中则立即重试。dsh-go 的连接停在
  /// 被拒（401 / 403 后 mux 不再自动重试）时请它立即重拨一次——连接仍归 dsh-go，这里只是替用户按一下「重连」。
  void recheck() {
    final client = _registry.clients.clientFor(profile.hostId)?.client;
    if (client != null && client.mux.state == DshConnectionState.unauthorized) client.mux.reconnect();
    _connectStartedAt = _registry._clock();
    _backoff.reset();
    _poke();
  }

  /// 挂起：拆掉链路与连接、不再重连，但槽、订阅与最后快照都留着（App 在后台且没开守候时，NFR-006 / FR-009「后台无连接」；
  /// T022 的 `WatchController`）。挂起期间一元调用抛 [NotLive]。
  bool get suspended => _suspended;
  void suspend() {
    if (_closed || _suspended) return;
    _suspended = true;
    final lost = _lost;
    if (lost != null && !lost.isCompleted) lost.complete(null);
    _poke();
  }

  /// 解除挂起：立即重新连接，仍有人听的订阅在 live 后重开。
  void resume() {
    if (_closed || !_suspended) return;
    _suspended = false;
    _connectStartedAt = _registry._clock();
    _set(const Connecting());
    _poke();
  }

  void _poke() {
    if (!_wake.isCompleted) _wake.complete();
  }

  /// dsh-go 的连接变了：live 时当作断线（拆门面、重新探测）；等待中则立即重试。
  void _onClientChange() {
    final lost = _lost;
    final current = _registry.clients.clientFor(profile.hostId)?.client;
    if (lost != null && !lost.isCompleted && !identical(current, _client)) lost.complete(null);
    _backoff.reset();
    _poke();
  }

  Future<void> _sleepOrWake(Duration d) async {
    _wake = Completer<void>();
    await Future.any([Future<void>.delayed(d), _wake.future]);
  }

  Future<void> _waitForWake() async {
    _wake = Completer<void>();
    await _wake.future;
  }

  void _set(ConnState s) {
    if (_closed) return;
    state.value = s;
  }

  Future<void> _loop() async {
    while (!_closed) {
      if (_suspended) {
        await _teardown();
        // 拆连接期间可能已被解除挂起：同步复核后才等唤醒（resume 的 _poke 落在新的 _wake 上）。
        if (_suspended && !_closed) {
          _set(const Snapshot('在后台'));
          await _waitForWake();
        }
        continue;
      }
      final net = _registry.network.current;
      if (!net.online) {
        _set(const Offline());
        await _waitForWake();
        _backoff.reset();
        continue;
      }
      // 重试期间保持原来的显示（快照 / 核心未就绪），只有首次连接才显示「连接中」——不在两次重试之间来回跳（FR-008）。
      final shown = state.value;
      if (shown is! Snapshot && shown is! CoreUnreadyState) _set(const Connecting());
      final result = await _connectOnce();
      if (_closed) break;
      if (_suspended) continue;
      if (result is Live) {
        _connectStartedAt = null;
        _backoff.reset();
        // 有人听的订阅先要到第一帧才算在线：流打开即被门控拒绝（Core 未就绪）时不先闪成在线（spec §5）。
        final waiting = _subs.values.where((s) => s.controller.hasListener).toList();
        if (waiting.isEmpty) {
          _set(result);
        } else {
          _pendingLive = result;
        }
        _openSubs();
        final after = await _lost!.future;
        _pendingLive = null;
        if (_closed) break;
        if (_suspended) continue;
        await _teardown();
        if (after != null) {
          // 流 / 调用里遇到需要人处理或停住的失败（只读、需重新配对、门控停住）。
          _set(after);
          await _applyEffects(after);
          if (!autoRetries(after)) {
            await _waitForWake();
            continue;
          }
        } else {
          diagnostics.reconnects++;
          diagnostics.lastReconnectAt = DateTime.now();
          diagnostics.lastReconnectReason = '连接已断开';
          _set(const Snapshot('连接已断开'));
        }
      } else {
        // BUG-20261216001：冷启动 / 恢复前台宽限期内，暂态未连上（Snapshot）继续保持 Connecting 转圈等待，
        // 避免 dsh-remote 尚在握手时瞬间闪「连接失败 / 快照」；确定性错误（无网 / 鉴权 / 只读等）照常立即呈现。
        final startedAt = _connectStartedAt;
        if (result is Snapshot && startedAt != null) {
          final remaining = _registry.startupGrace - _registry._clock().difference(startedAt);
          if (remaining > Duration.zero) {
            await _teardown();
            if (_closed) break;
            final wait = _backoff.next();
            await _sleepOrWake(wait < remaining ? wait : remaining);
            continue;
          }
        }
        _connectStartedAt = null;
        _set(result);
        await _teardown();
        await _applyEffects(result);
        if (!autoRetries(result)) {
          await _waitForWake();
          continue;
        }
      }
      if (_closed) break;
      await _sleepOrWake(_backoff.next());
    }
  }

  Future<void> _applyEffects(ConnState s) async {
    // 登录与凭据归 dsh-go（dsh-remote）：本层不清任何东西，只记诊断。
    if (s is ReadOnly || s is RepairNeeded || s is Snapshot || s is CoreUnreadyState || s is NoOrkest) {
      diagnostics.failure('${s.runtimeType}: ${switch (s) {
        RepairNeeded(:final detail) => detail,
        ReadOnly(:final detail) => detail,
        Snapshot(:final reason) => reason,
        CoreUnreadyState(:final code) => code,
        NoOrkest(:final detail) => detail,
        _ => '',
      }}');
    }
  }

  Future<ConnState> _connectOnce() async {
    final held = _registry.clients.clientFor(profile.hostId);
    if (held == null) return const Snapshot(Snapshot.notConnected);
    final client = held.client;
    _client = client;
    diagnostics.pathDescription = held.description.isEmpty ? held.route : held.description;
    try {
      await client.mux.ready(timeout: _registry.readyTimeout);
    } on Object catch (e) {
      return stateForFailure(classifyFailure(e));
    }
    final api = OrkestApi(RecordingChannel(DshRemoteChannel(client), diagnostics.log), _registry.schema);
    try {
      final facts = await api.coreFacts();
      if (facts is Ok<CoreFacts>) _facts = facts.value;
    } on RemoteFailure catch (f) {
      _noteContract(f);
      // 探测门面时 Host 说「没有这个服务 / 方法」或白名单不放行：这台 Host 没有 Orkest（Q-032），不当只读也不重试。
      if (f is MethodMissing) return NoOrkest(f.detail);
      return stateForFailure(f);
    }
    _api = api;
    final lost = _lost = Completer<ConnState?>();
    unawaited(client.mux.states.firstWhere((s) => s != DshConnectionState.connected).then((_) => _signal(lost, null), onError: (_) {}));
    return Live(held.route, description: held.description);
  }

  void _signal(Completer<ConnState?> lost, ConnState? state) {
    if (!lost.isCompleted) lost.complete(state);
  }

  /// 流或调用里遇到的失败：传输类 → 断线重连；其余 → 停在对应状态（read_only / repair_needed / core_unready）。
  void _noteContract(RemoteFailure f) {
    if (f is ContractFailure && f.mismatch != null) diagnostics.log.error(f.mismatch!.method, f);
  }

  void _onFailure(Object error) {
    final f = classifyFailure(error);
    _noteContract(f);
    final lost = _lost;
    if (lost == null || lost.isCompleted) return;
    if (f is TransportFailure || f is GatewayError) {
      lost.complete(null);
    } else {
      final next = stateForFailure(f);
      lost.complete(next);
      if (f is DeviceDenied) _set(next);
    }
  }

  Future<void> _teardown() async {
    _api = null;
    await Future.wait(_subs.values.toList().map(_stopSub));
    // 连接归 dsh-go：不关闭 client，只放下引用。
    _client = null;
  }

  Future<void> _close() async {
    _closed = true;
    _poke();
    final lost = _lost;
    if (lost != null) _signal(lost, null);
    await _netSub?.cancel();
    await _clientSub?.cancel();
    await _teardown();
    for (final sub in _subs.values.toList()) {
      await sub.controller.close();
    }
    _subs.clear();
    state.value = const Snapshot('已关闭');
  }

  // ---------------------------------------------------------------- 订阅与调用

  /// 同一键共享上游。列表保留离线快照，Room 与执行流在无人监听时释放。
  Stream<T> watch<T>(String key, Stream<T> Function(OrkestApi api) open) => Stream<T>.multi((listener) {
        if (_closed) {
          listener.close();
          return;
        }
        final sub = _subs.putIfAbsent(key, () {
          final entry = _Sub<Object?>(key, (api) => open(api).cast<Object?>());
          entry.controller = StreamController<(int, Object?)>.broadcast(
            onListen: () => _openSub(entry),
            onCancel: () => unawaited(_idleSub(entry)),
          );
          return entry;
        });
        final subscription = sub.controller.stream.where((frame) => !_snapshotsRevoked && frame.$1 == _snapshotEpoch)
            .map((frame) => frame.$2 as T).listen(listener.addSync, onError: listener.addError, onDone: listener.close);
        listener.onCancel = subscription.cancel;
      }, isBroadcast: true);

  Future<void> _stopSub(_Sub<Object?> sub) {
    final old = sub.upstream;
    if (old == null) return sub.cancelling ?? Future<void>.value();
    sub.upstream = null;
    sub.generation++;
    return sub.cancelling = old.cancel().whenComplete(() => sub.cancelling = null);
  }

  Future<void> _idleSub(_Sub<Object?> sub) async {
    await _stopSub(sub);
    if (_closed || !identical(_subs[sub.key], sub)) return;
    if (sub.controller.hasListener) {
      _openSub(sub);
    } else if (sub.key.startsWith('room:') || sub.key.startsWith('exec:')) {
      _subs.remove(sub.key);
      await sub.controller.close();
    }
  }

  /// 某条订阅的最后快照（断线 / 只读时界面照旧显示它）。
  T? lastOf<T>(String key) => _subs[key]?.last as T?;

  void _openSubs() {
    for (final sub in _subs.values) {
      if (sub.controller.hasListener) _openSub(sub);
    }
  }

  void _openSub(_Sub<Object?> sub) {
    final api = _api;
    if (_closed || api == null || (_snapshotsRevoked && _pendingLive == null) || sub.upstream != null || sub.cancelling != null) return;
    final generation = ++sub.generation;
    sub.upstream = sub.open(api).listen(
      (v) {
        if (generation != sub.generation) return;
        sub.last = v;
        final pending = _pendingLive;
        if (pending != null) {
          _pendingLive = null;
          _set(pending);
        }
        sub.controller.add((_snapshotEpoch, v));
      },
      onError: (Object e) {
        if (generation != sub.generation) return;
        sub.upstream = null;
        _onFailure(e);
      },
      onDone: () {
        if (generation == sub.generation) sub.upstream = null;
      },
    );
  }

  LiveHostOperation liveOperation() {
    final api = _api;
    final lost = _lost;
    if (api == null || lost == null) throw NotLive(state.value);
    return LiveHostOperation._(this, api, lost, _snapshotEpoch).._check();
  }

  /// 一元调用：只在 live 时发；失败按类别推状态（传输类触发重连），并把异常原样抛给调用方（UI 显示「未送达」等）。
  Future<R> call<R>(Future<R> Function(OrkestApi api) f) => _call(f);

  Future<R> _call<R>(Future<R> Function(OrkestApi api) f, {void Function()? check}) async {
    check?.call();
    final api = _api;
    if (api == null || state.value is! Live) throw NotLive(state.value);
    final epoch = _snapshotEpoch;
    try {
      final result = await f(api);
      if (epoch != _snapshotEpoch) throw NotLive(state.value);
      check?.call();
      return result;
    } on RemoteFailure catch (e) {
      if (epoch != _snapshotEpoch) throw NotLive(state.value);
      check?.call();
      _onFailure(e);
      rethrow;
    }
  }
}
