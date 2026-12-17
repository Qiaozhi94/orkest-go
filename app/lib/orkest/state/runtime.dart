// 运行时面的数据（F044 T035，spec FR-017，design §2「运行时面」）：首屏 `runtimeView`，之后 `watchRuntime` 推完整快照、整体替换；
// 断线后注册表按新连接重开流，最后一次解码成功的视图留作快照（界面标「快照」，不清空）。
// 只读：本文件只调 `runtimeView` / `watchRuntime`（不调 recheckRuntime / overrideTier / rotateMemberSession / refreshModelEfforts）。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import 'connection_machine.dart';
import 'host_registry.dart';

/// 注册表里运行时流的订阅键（同一 Host 槽上共用一条，Room 的执行器在线状态也可复用）。
const runtimeWatchKey = 'runtime';

/// 运行时视图本地判过期的缺省时长（BUG-20261217001：对齐 Host `COMBO_FACTS_TTL_MS` 30 秒）。
const runtimeStaleAge = Duration(seconds: 30);

/// 两次主动刷新的最小间隔（防快速切换页面连续重发）。
const _refreshDebounceMs = 5000;

class RuntimeModel extends ChangeNotifier {
  RuntimeModel(this.slot, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    _view = slot.lastOf<RuntimeView>(runtimeWatchKey);
    _sub = slot.watch<RuntimeView>(runtimeWatchKey, (api) => api.watchRuntime()).listen(_onFrame, onError: (_) {});
    slot.state.addListener(_onState);
    _onState();
  }

  final HostSlot slot;
  final DateTime Function() _clock;
  late final StreamSubscription<RuntimeView> _sub;
  RuntimeView? _view;
  bool _fromStream = false;
  bool _loading = false;
  int _lastRefreshMs = 0;
  String? _error;
  bool _disposed = false;

  RuntimeView? get view => _view;

  /// 首屏读取失败的原因（还没有任何视图时显示）。
  String? get error => _error;

  /// 手上的视图是断线前的快照（连接不在 live）。
  bool get snapshot => _view != null && slot.state.value is! Live;

  void _onFrame(RuntimeView v) {
    _view = v;
    _fromStream = true;
    _error = null;
    _notify();
  }

  void _onState() {
    if (slot.state.value is Live && !_loading) {
      if (!_fromStream) {
        unawaited(_loadFirst());
      } else {
        unawaited(refreshIfStale());
      }
    }
    _notify();
  }

  /// BUG-20261217001：长连接复用的流存活期间，视图超过 [maxAge] 时主动调 `runtimeView` 触发 Host 后台复探并应用最新快照。
  Future<void> refreshIfStale({Duration maxAge = runtimeStaleAge}) async {
    if (_disposed || _loading || slot.state.value is! Live) return;
    final nowMs = _clock().millisecondsSinceEpoch;
    final current = _view;
    if (current != null && nowMs - current.observedAt.toInt() < maxAge.inMilliseconds) return;
    if (_lastRefreshMs > 0 && nowMs - _lastRefreshMs < _refreshDebounceMs) return;
    _lastRefreshMs = nowMs;
    _loading = true;
    try {
      final out = await slot.call((api) => api.runtimeView());
      if (_disposed) return;
      switch (out) {
        case Ok(:final value):
          if (_view == null || value.observedAt >= _view!.observedAt) {
            _view = value;
            _error = null;
          }
        case Rejected(:final rejection):
          if (_view == null) _error = rejection.message;
      }
    } on Object catch (e) {
      if (_view == null && !_disposed) _error = e is NotLive ? '没有连上 Host' : '读取失败：$e';
    } finally {
      _loading = false;
      _notify();
    }
  }

  /// 首屏：流的第一帧还没到时先读一次 `runtimeView`（流先到则以流为准）。
  Future<void> _loadFirst() async {
    _loading = true;
    try {
      final out = await slot.call((api) => api.runtimeView());
      if (_disposed || _fromStream) return;
      switch (out) {
        case Ok(:final value):
          _view = value;
          _error = null;
        case Rejected(:final rejection):
          if (_view == null) _error = rejection.message;
      }
    } on Object catch (e) {
      if (_view == null && !_disposed) _error = e is NotLive ? '没有连上 Host' : '读取失败：$e';
    } finally {
      _loading = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    slot.state.removeListener(_onState);
    unawaited(_sub.cancel());
    super.dispose();
  }
}
