// 行菜单写的结果行（F044 T038，spec FR-018 / UX-002 / UX-003，交互稿 `rowWrite` / `rowRes`）。
//
// 每个写都经 `ActionPolicy.run`（类别 `rowMenu`）：连接不在 live 时一个请求都不发。等待 Host 时该行下方写「发送中…」，
// 超过 2 s 写「仍在等待 Host…」；Host 接受后写送达文案（一会儿后自动收起），拒绝写原因、断线写「未送达」。
// **不乐观改写**：行的位置、标题与标记只随随后推送的列表变化（不变量 1）。
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart';
import '../security/action_policy.dart';
import 'host_registry.dart';
import 'dsh_source.dart';

enum RowResultState { sending, ok, bad }

class RowResult {
  const RowResult(this.state, this.text);
  final RowResultState state;
  final String text;
}

/// 「未送达」（连不上 / 结果未知）。
const rowUndelivered = '未送达：没有连上 Host';

/// Orkest 门面结果 → [RowReply]。
RowReply replyOf(Outcome<Object?> out) => switch (out) {
      Ok() => const RowOk(),
      Rejected(:final rejection) => RowRefused(rejection.code, rejection.message, dispatchId: rejection.dispatchId, reason: rejection.reason),
    };

/// 一次打开 / 一次点击一个新幂等键（归档与恢复任务按键判重）。
String newIdempotencyKey() {
  final r = Random.secure();
  final hex = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  return 'ag-${DateTime.now().microsecondsSinceEpoch}-$hex';
}

class RowWrites {
  RowWrites(this.slot, this.policy, this._notify);

  final HostSlot slot;
  final ActionPolicy policy;
  final VoidCallback _notify;
  final Map<String, RowResult> results = {};
  final Map<String, Timer> _timers = {};
  bool _disposed = false;

  /// 当前连接下写条目置灰的原因（交互稿 LOCKED）；null = 可写。
  String? get blocked => writeBlockedLabel(slot.state.value);

  void _set(String id, RowResult? r) {
    if (_disposed) return;
    _timers.remove(id)?.cancel();
    if (r == null) {
      results.remove(id);
    } else {
      results[id] = r;
    }
    _notify();
  }

  /// 直接写一条结果行（如归档弹层里成功后的「已归档」）；送达文案 1.4 s 后收起。
  void note(String id, RowResult r) {
    _set(id, r);
    if (r.state == RowResultState.ok) _timers[id] = Timer(const Duration(milliseconds: 1400), () => _set(id, null));
  }

  void clear(String id) => _set(id, null);

  /// 发一个写：返回 Host 的回答（挡下 / 未送达时为 null，结果行已写好）。[intercept] 对某些拒绝自行处理（返回 true 则不写结果行，
  /// 如 dsh 的 `session-active` 改问「停止并归档」）。
  Future<RowReply?> run(
    String id, {
    required ActionSource source,
    required String lockKey,
    required Future<RowReply> Function() call,
    required String okText,
    bool Function(RowRefused r)? intercept,
  }) async {
    _set(id, const RowResult(RowResultState.sending, '发送中…'));
    _timers[id] = Timer(const Duration(seconds: 2), () {
      if (results[id]?.state == RowResultState.sending) _set(id, const RowResult(RowResultState.sending, '仍在等待 Host…'));
    });
    try {
      final reply = await policy.run(ActionRequest(ActionCategory.rowMenu, source, lockKey: lockKey), call);
      switch (reply) {
        case RowOk():
          note(id, RowResult(RowResultState.ok, okText));
        case RowRefused r:
          if (intercept != null && intercept(r)) {
            _set(id, null);
          } else {
            _set(id, RowResult(RowResultState.bad, refusedText(r)));
          }
      }
      return reply;
    } on AlreadyInFlight {
      // 同一行已有在途请求：保留它的结果行。
    } on NotConnected {
      _set(id, const RowResult(RowResultState.bad, rowUndelivered));
    } on NotAllowed {
      _set(id, const RowResult(RowResultState.bad, '这个操作不允许'));
    } on NotLive {
      _set(id, const RowResult(RowResultState.bad, rowUndelivered));
    } on RemoteFailure {
      // 断线 / 超时：结果未知，不假装成功；以随后推送的列表为准。
      _set(id, const RowResult(RowResultState.bad, rowUndelivered));
    }
    return null;
  }

  void dispose() {
    _disposed = true;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
  }
}

/// 拒绝 → 给人看的原因。
String refusedText(RowRefused r) => '被拒绝：${r.message}';
