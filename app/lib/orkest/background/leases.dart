// 租约式前台服务（F044 T022，design §2 接缝 ⑤；形状照 Eta `ExecutionLeaseRegistry`）。
//
// 服务不由守候开关直接起停：要它的人领一份租约，用完释放；最后一份释放时服务停下。每份租约记着领它时服务实例的代次——
// 实例被系统销毁时只收回这一代的租约（持有者收到 [ServiceLease.revoked]），之后持有者再拿旧租约来释放是空操作，
// 不会把新实例停掉；迟到的旧实例销毁回报同样不碰新实例的租约。本 Feature 只有 `watch` 一种租约。
import 'dart:async';

import 'watch_platform.dart';

class ServiceLease {
  ServiceLease._(this.id, this.kind, this.generation);
  final int id;
  final String kind;

  /// 领租约时服务实例的代次。
  final int generation;

  final _revoked = Completer<void>();

  /// 服务实例被销毁、这份租约被收回时完成（持有者据此决定重领或停下）。
  Future<void> get revoked => _revoked.future;
  bool get isRevoked => _revoked.isCompleted;

  @override
  String toString() => 'ServiceLease($kind#$id@$generation)';
}

class ServiceLeaseRegistry {
  ServiceLeaseRegistry(this.platform, {required this.content}) {
    _sub = platform.events.listen((e) {
      if (e is ServiceDestroyed) _onDestroyed(e.generation);
    });
  }

  final WatchPlatform platform;

  /// 启动新实例时常驻通知的内容。
  final OngoingContent Function() content;

  late final StreamSubscription<WatchEvent> _sub;
  final Map<int, ServiceLease> _leases = {};
  int _nextLease = 1;
  int _lastGeneration = 0;

  /// 当前实例的代次；0 = 没有服务（或已要求停下）。
  int _generation = 0;
  Future<void>? _starting;

  int get generation => _generation;
  bool get running => _generation != 0;
  Iterable<ServiceLease> get leases => _leases.values;

  /// 领一份 [kind] 租约；没有服务就先起一个新实例（新代次）。起不来抛 [WatchStartFailed]，不留租约。
  Future<ServiceLease> acquire(String kind) async {
    while (_starting != null) {
      await _starting;
    }
    if (_generation == 0) {
      final g = ++_lastGeneration;
      final done = Completer<void>();
      _starting = done.future;
      try {
        await platform.startService(g, content());
        _generation = g;
      } finally {
        _starting = null;
        done.complete();
      }
    }
    final lease = ServiceLease._(_nextLease++, kind, _generation);
    _leases[lease.id] = lease;
    return lease;
  }

  /// 释放 [lease]。已被收回、已释放过、或属于旧代次的租约：什么都不做（不停新实例）。
  /// 当前代次的最后一份租约释放时，停掉这一代的实例。
  Future<void> release(ServiceLease lease) async {
    if (_leases.remove(lease.id) == null) return;
    if (lease.generation != _generation) return;
    if (_leases.values.any((l) => l.generation == _generation)) return;
    final g = _generation;
    _generation = 0;
    await platform.stopService(g);
  }

  void _onDestroyed(int generation) {
    for (final l in _leases.values.where((l) => l.generation == generation).toList()) {
      _leases.remove(l.id);
      if (!l._revoked.isCompleted) l._revoked.complete();
    }
    if (generation == _generation) _generation = 0;
  }

  Future<void> dispose() => _sub.cancel();
}
