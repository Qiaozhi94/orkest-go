// dsh 会话接口的唯一带判定出口（F044 T034，spec IR-004 / FR-016；静默失效 #39 / #19 / #41 ③）。
//
// 一切以会话 id 为入参的 `dsh_client` 调用（读、订阅、写）与 `orkestProjection.nativeCreatedAt` 都只在本文件发出，每个方法
// 先过 [MemberGate]（`_require` / `openable`）再调用——结构断言 `test/dsh_sessions/structure_test.dart` 守着这一条。
// 激活是唯一例外：它只在 `dsh_conversation.dart` 一处（同样先判定）。不调用 `session/rename` / `fork` / `selectModel`
// 与工作区增删改。
import 'package:dsh_client/dsh_client.dart';

import '../api/orkest_api.dart';
import '../state/host_registry.dart';
import 'member_gate.dart';

/// 判定不通过：一个请求都不发。
class DshNotOpenable implements Exception {
  const DshNotOpenable(this.sessionId, this.reason);
  final String sessionId;
  final String reason;
  @override
  String toString() => reason;
}

/// 连接不在 live（没有 dsh 客户端）。
class DshNotLive implements Exception {
  const DshNotLive();
  @override
  String toString() => '离线，连上后再试';
}

class GatedDsh {
  GatedDsh(this._gate, this._slot);
  final MemberGate _gate;
  final HostSlot _slot;

  DshClient _require(String sessionId) {
    if (!_gate.openable(sessionId)) throw DshNotOpenable(sessionId, _gate.refusal(sessionId) ?? '不能打开这个会话');
    final client = _slot.dshClient;
    if (client == null) throw const DshNotLive();
    return client;
  }

  // ---- 读（都不激活：`session/projections` 是 non-activating，`session/follow` 不带 activate） ----

  /// `session/projections`（外屏 dsh 卡的概况）。
  Future<SessionProjections?> projections(String sessionId) {
    final c = _require(sessionId);
    return c.projections(sessionId);
  }

  /// `session/follow`（对话页的主订阅，不激活；带同步事件，激活要用它的 epoch）。
  Stream<DshEvent> follow(String sessionId) {
    final c = _require(sessionId);
    return c.watch(sessionId, options: const WatchOptions(includeSyncEvents: true));
  }

  /// `orkestProjection.nativeCreatedAt`：只发通过判定的 id（#41 ③）。
  Future<Map<String, num?>> nativeCreatedAt(Iterable<String> sessionIds) async {
    final pass = [for (final id in sessionIds) if (_gate.openable(id)) id];
    if (pass.isEmpty) return const {};
    final out = await _slot.call((api) => api.nativeCreatedAt(pass));
    return switch (out) {
      Ok(:final value) => value,
      Rejected(:final rejection) => throw MemberFetchFailed(rejection.message),
    };
  }

  // ---- 写（调用方先过 ActionPolicy） ----

  /// `session/prompt`（对没加载的会话同样会激活，T002 S7）。
  Future<String> prompt(String sessionId, String text, {String? requestId}) {
    final c = _require(sessionId);
    return c.prompt(sessionId, text, requestId: requestId);
  }

  /// `session/cancel`。
  Future<void> cancel(String sessionId) {
    final c = _require(sessionId);
    return c.cancel(sessionId);
  }

  /// `$events/result`：审批只有「允许本次」「拒绝」（0.2.1，T002 S8）。
  Future<void> respondApproval(ApprovalRequest request, {required bool allow}) {
    final c = _require(request.sessionId);
    return c.respondApproval(request, allow ? ApprovalDecision.allowOnce : ApprovalDecision.reject);
  }

  /// `$events/result`：提问作答（`{answers}`，T002 S9）。
  Future<void> answerQuestion(UserQuestionRequest request, List<QuestionAnswer> answers) {
    final c = _require(request.sessionId);
    return c.answerQuestion(request, answers);
  }

  /// `workspace/pinSession` / `unpinSession`。
  Future<List<String>> pin(String sessionId, {required bool pinned}) {
    final c = _require(sessionId);
    return pinned ? c.pinSession(sessionId) : c.unpinSession(sessionId);
  }

  /// `workspace/archiveSession`（运行中回 `workspace/session-active`，带 [stopActivity] 重发即停止并归档，T002 S4）。
  Future<List<String>> archive(String sessionId, {bool stopActivity = false}) {
    final c = _require(sessionId);
    return c.archiveSession(sessionId, stopActivity: stopActivity ? true : null);
  }

  /// `workspace/unarchiveSession`。
  Future<List<String>> unarchive(String sessionId) {
    final c = _require(sessionId);
    return c.unarchiveSession(sessionId);
  }
}
