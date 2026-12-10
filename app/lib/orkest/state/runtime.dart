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

class RuntimeModel extends ChangeNotifier {
  RuntimeModel(this.slot) {
    _view = slot.lastOf<RuntimeView>(runtimeWatchKey);
    _sub = slot.watch<RuntimeView>(runtimeWatchKey, (api) => api.watchRuntime()).listen(_onFrame, onError: (_) {});
    slot.state.addListener(_onState);
    _onState();
  }

  final HostSlot slot;
  late final StreamSubscription<RuntimeView> _sub;
  RuntimeView? _view;
  bool _fromStream = false;
  bool _loading = false;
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
    if (slot.state.value is Live && !_fromStream && !_loading) unawaited(_loadFirst());
    _notify();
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
