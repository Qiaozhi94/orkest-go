// 当前 Host：跟随 dsh-go 当前连着的 Host（[OrkestHosts]，T057），经 host_registry 打开它的槽（openExclusive：先关旧槽，不变量 4），
// 并给界面一个 ActionPolicy（写操作唯一出口）与各面的模型（收件箱等，随槽重建）。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/services.dart';
import '../security/action_policy.dart';
import 'connection_machine.dart';
import 'host_registry.dart';
import 'inbox.dart';
import 'surface_lists.dart';

class CurrentHost extends ChangeNotifier {
  CurrentHost(this.services) {
    services.hosts.addListener(_sync);
    unawaited(_loadSeen());
    _sync();
  }

  /// 门面探测通过过的 Host（本机偏好）：冷启动、断线时据此直接显示 Orkest 的快照，不先闪原版 dsh-go。
  static const seenKey = 'atelier_hosts_seen';
  Set<String> _seen = {};
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  final AppServices services;
  HostSlot? _slot;
  Future<void> _switching = Future<void>.value();
  ActionPolicy? _policy;
  InboxModel? _inbox;
  SurfaceLists? _lists;

  HostSlot? get slot => _slot;
  ActionPolicy get policy => _policy!;
  InboxModel? get inbox => _inbox;
  SurfaceLists? get lists => _lists;

  ConnState get state => _slot?.state.value ?? const Connecting();

  /// 需要到 dsh-go 的「远程主机」处理登录或钉住（dsh-remote 拒绝本设备 / 证书不符）。
  bool get needsPairing => state is RepairNeeded;
  bool get snapshotsRevoked => _slot?.snapshotsRevoked ?? false;

  /// 当前 Host 有 Orkest 门面（工作模式据此挂 Orkest 导航，Q-032）：这次读到过 `coreFacts`，或以前探测通过过；
  /// 探测明确说没有（[NoOrkest]）即为 false。
  bool get hasOrkest {
    final s = _slot;
    if (s == null || state is NoOrkest) return false;
    return s.coreFacts != null || _seen.contains(s.profile.hostId);
  }

  Future<void> _loadSeen() async {
    final text = await services.prefs.read(seenKey);
    if (text == null) return;
    try {
      _seen = {..._seen, ...(jsonDecode(text) as List).cast<String>()};
    } on Object {
      return;
    }
    _notify();
  }

  void _onSlotState() {
    final s = _slot;
    if (s != null) {
      final id = s.profile.hostId;
      final conn = state;
      if (conn is Live) {
        services.cache?.resume(id);
        _attachModels(s);
      }
      if (conn case RepairNeeded(kind: RepairKind.repair)) {
        unawaited(services.cache?.revoke(id));
        _dropModels();
      }
      final changed = state is NoOrkest ? _seen.remove(id) : (s.coreFacts != null && _seen.add(id));
      if (changed) unawaited(services.prefs.write(seenKey, jsonEncode(_seen.toList()..sort())));
    }
    _notify();
  }
  RepairKind? get repairKind => switch (state) {
        RepairNeeded(:final kind) => kind,
        _ => null,
      };

  void _sync() {
    _switching = _switching.then((_) => _syncLatest());
  }

  Future<void> _syncLatest() async {
    if (_disposed || _slot?.profile.hostId == services.hosts.current?.hostId) return;
    await _drop();
    final profile = services.hosts.current;
    if (_disposed || profile == null) return;
    final slot = await services.registry.openExclusive(profile);
    if (_disposed || services.hosts.current?.hostId != profile.hostId) {
      await services.registry.close(profile.hostId);
      return;
    }
    _attach(slot);
  }

  void _attach(HostSlot slot) {
    _slot = slot;
    _policy = ActionPolicy(state: () => slot.state.value);
    if (!slot.snapshotsRevoked) _attachModels(slot);
    slot.state.addListener(_onSlotState);
    _onSlotState();
  }

  void _attachModels(HostSlot slot) {
    _inbox ??= InboxModel(slot, _policy!, cache: services.cache);
    _lists ??= SurfaceLists(slot, _policy!, cache: services.cache, now: () => services.clock().millisecondsSinceEpoch, prefs: services.prefs);
  }

  void _dropModels() {
    _inbox?.dispose();
    _inbox = null;
    _lists?.dispose();
    _lists = null;
  }

  Future<void> _drop() async {
    final old = _slot;
    if (old == null) return;
    old.state.removeListener(_onSlotState);
    _dropModels();
    _slot = null;
    await services.registry.close(old.profile.hostId);
    _notify();
  }

  /// 「重新检查」：清掉 [NoOrkest] / 只读等停住的状态，立即再探测一次门面。
  void recheck() => _slot?.recheck();

  /// 清掉这台 Host 的本机列表缓存（设置页「清除本机缓存」）；登录凭据归 dsh-go，不在这里。
  Future<void> clearCache(String hostId) async => services.cache?.clear(hostId);

  @override
  void dispose() {
    _disposed = true;
    services.hosts.removeListener(_sync);
    // 槽由注册表持有、比 CurrentHost 活得久（closeAll 时还会改它的状态）：先摘掉监听，免得销毁后仍被通知。
    _slot?.state.removeListener(_onSlotState);
    _dropModels();
    super.dispose();
  }
}

final currentHostProvider = Provider<CurrentHost>((ref) {
  final c = CurrentHost(ref.watch(servicesProvider));
  ref.onDispose(c.dispose);
  return c;
});
