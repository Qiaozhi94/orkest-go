// dsh 会话的对话（F044 T034，spec FR-016 / IR-004 / AC-020，design §2「dsh 会话」打开与对话；静默失效 #39 / #19）。
//
// 打开前已用最新清单重判（`DshSessionSource.recheck`）；本文件是**全 App 唯一**的激活点（[_activate]）：
// - 0.2.1 上 `activateSessionForInteraction` 恒为 false（版本闸只认 0.2.2，T002 C10），于是退到开一次
//   `session/follow{activate: true}`；两者都紧跟在 `MemberGate.openable` 之后。
// - `session/prompt` 对没加载的会话同样会激活（T002 S7），所以发消息、停止与审批 / 提问应答也只在判定之后（经 GatedDsh）。
// - 外屏对 dsh 会话卡说话确认发送走 [sendFromCover]：先用最新清单重判 → 激活 → `session/prompt`（DOC-043）。
// 对话页的调用链照 dsh-go 会话页（`ChatController`：`watch()` → 同步完成后激活；`respondApproval` / `answerQuestion`
// 都走 `$events/result`；发送 `prompt`、停止 `cancel`，T002 S11）。审批只有「允许本次」「拒绝」两类（0.2.1，S8）。
// 对话中被判为成员（或子代理 / 专用工作区）会话即关闭对话页（[DshConversation.closedReason]）。写全部经 ActionPolicy。
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import '../security/action_policy.dart';
import '../state/dsh_source.dart';
import '../state/host_registry.dart';
import '../state/row_writes.dart' show newIdempotencyKey, rowUndelivered;
import 'dsh_session_hub.dart';
import 'gated_client.dart';

/// 激活会话（全 App 唯一调用点）：先过成员判定；有主订阅的 [epoch] 时先试 `activateSessionForInteraction`，
/// 为 false（0.2.1 恒为 false）时开一次 `session/follow{activate: true}`，收到首帧快照即关掉。
Future<bool> _activate(DshSessionHub hub, String sessionId, {SessionFollowEpoch? epoch}) async {
  if (!hub.gate.openable(sessionId)) return false;
  final client = hub.slot.dshClient;
  if (client == null) return false;
  if (epoch != null) {
    final ok = await client.activateSessionForInteraction(sessionId, epoch: epoch, allowed: () => hub.gate.openable(sessionId));
    if (ok) return true;
  }
  // 等版本探测期间判定可能变了：再判一次。
  if (!hub.gate.openable(sessionId) || !identical(client, hub.slot.dshClient)) return false;
  MuxStream? stream;
  try {
    stream = client.mux.open('session/follow', {
      'request': {'address': client.sessionAddressOf(sessionId), 'activate': true, 'maxMessages': 1},
    });
    final first = await stream.items.first.timeout(const Duration(seconds: 5));
    return first is Map && first['type'] == 'snapshot';
  } on Object {
    return false;
  } finally {
    try {
      await stream?.cancel();
    } on Object {
      // 连接同时关闭：不外抛。
    }
  }
}

/// 外屏对 dsh 会话卡说话的发送结果。
sealed class CoverSendResult {
  const CoverSendResult();
}

final class CoverSent extends CoverSendResult {
  const CoverSent();
}

/// 没发出：[reason] 给用户看（判定不通过、连接不在 live、认证没过…）。
final class CoverNotSent extends CoverSendResult {
  const CoverNotSent(this.reason);
  final String reason;
}

/// 外屏（`ui/glance/`）对 dsh 会话卡说话并确认发送的唯一出口：先用最新清单重判 → 激活 → `session/prompt`。
Future<CoverSendResult> sendFromCover(HostSlot slot, ActionPolicy policy, String sessionId, String text) async {
  final hub = DshSessionHub.of(slot);
  final release = hub.show();
  try {
    final refusal = await hub.recheck(sessionId);
    if (refusal != null) return CoverNotSent(refusal);
    final requestId = newIdempotencyKey();
    await policy.run(ActionRequest(ActionCategory.sendMessage, ActionSource.dshSession, lockKey: 'dsh-prompt/$sessionId'), () async {
      await _activate(hub, sessionId);
      await hub.gated.prompt(sessionId, text, requestId: requestId);
    });
    return const CoverSent();
  } on ActionBlocked catch (e) {
    return CoverNotSent(blockedText(e));
  } on DshNotOpenable catch (e) {
    return CoverNotSent(e.reason);
  } on Object catch (e) {
    return CoverNotSent('未送达：$e');
  } finally {
    release();
  }
}

/// ActionPolicy 挡下的原因（一个请求都没发出）。
String blockedText(ActionBlocked e) => switch (e) {
      NotConnected(:final label) => label,
      AlreadyInFlight() => '上一次还在发送中',
      NotAllowed() => '这个操作不被允许',
    };

String _toolStatus(ToolStatus s) => switch (s) {
      ToolStatus.streaming || ToolStatus.running => '运行中',
      ToolStatus.awaitingApproval => '等你审批',
      ToolStatus.succeeded => '已完成',
      ToolStatus.failed => '失败',
      ToolStatus.denied => '已拒绝',
      ToolStatus.cancelled => '已取消',
    };

String _brief(String s) {
  final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return one.length <= 80 ? one : '${one.substring(0, 80)}…';
}

/// 对话页的模型（[DshConversationModel] 的实现）。持有会话模块的一份租约（判定在对话期间保持更新）。
class DshConversation extends ChangeNotifier implements DshConversationModel {
  DshConversation(this.hub, this.policy, this.sessionId) {
    _release = hub.show();
    hub.addListener(_onHub);
    hub.slot.state.addListener(_onHub);
    _onHub();
  }

  final DshSessionHub hub;
  final ActionPolicy policy;
  @override
  final String sessionId;

  late final void Function() _release;
  final ChatTranscript _t = ChatTranscript();
  DshClient? _client;
  StreamSubscription<DshEvent>? _sub;
  SessionFollowEpoch? _epoch;
  bool _activated = false;
  bool _loaded = false;
  bool _disposed = false;
  String? _notice;
  String? _followError;
  String? _writeResult;
  String? _closed;

  @override
  String? get title => _t.title ?? hub.titleOf(sessionId);
  @override
  bool get loaded => _loaded;
  @override
  bool get running => _t.running;
  @override
  String? get notice => _notice ?? _followError;
  @override
  String? get writeResult => _writeResult;
  @override
  String? get closedReason => _closed;

  @override
  List<DshItem> get items => [
        for (final i in _t.items)
          switch (i) {
            UserChatItem(:final text) => DshUserItem(i.key, text),
            AssistantChatItem(:final text, :final streaming) => DshAssistantItem(i.key, text, streaming: streaming),
            ToolChatItem(:final name, :final status, :final arguments) =>
              DshToolItem(i.key, name, _toolStatus(status), _brief(status == ToolStatus.succeeded || status == ToolStatus.failed ? i.resultText : arguments)),
            NoticeChatItem(:final text) => DshNoticeItem(i.key, text),
          },
      ];

  @override
  List<DshApprovalView> get approvals => [
        for (final a in _t.pendingApprovals.values)
          DshApprovalView(eventId: a.eventId, toolName: a.toolName, reason: a.displayReason['zh'] ?? a.reason ?? a.displayReason['en'] ?? ''),
      ];

  @override
  List<DshQuestionView> get questions => [
        for (final q in _t.pendingQuestions.values)
          DshQuestionView(eventId: q.eventId, questions: [
            for (final item in q.questions)
              DshQuestionItem(
                id: item.id,
                question: item.question,
                header: item.header,
                multiSelect: item.multiSelect,
                options: [for (final o in item.options) DshQuestionOption(o.label, o.description)],
              ),
          ]),
      ];

  void _set() {
    if (!_disposed) notifyListeners();
  }

  /// 判定或连接变化：被确定排除即关闭；暂时不能判（清单读取中 / 失败）只写说明、不发任何请求；通过且有连接即订阅。
  void _onHub() {
    if (_disposed || _closed != null) return;
    final gate = hub.gate;
    if (gate.excluded(sessionId)) {
      _closed = gate.refusal(sessionId) ?? NativeCopyClosed.member;
      unawaited(_sub?.cancel());
      _sub = null;
      _set();
      return;
    }
    final next = gate.openable(sessionId) ? null : gate.refusal(sessionId);
    _notice = next;
    if (next == null) {
      final client = hub.slot.dshClient;
      if (client != null && !identical(client, _client)) _follow(client);
    }
    // 连接状态也在这里变：写按钮的置灰原因随之刷新。
    _set();
  }

  void _follow(DshClient client) {
    unawaited(_sub?.cancel());
    _client = client;
    _activated = false;
    try {
      _followError = null;
      _sub = hub.gated.follow(sessionId).listen(_onEvent, onError: (Object e) {
        _followError = '读不到这个会话：$e';
        _set();
      }, onDone: () {
        // 连接换代时主订阅随旧客户端结束：等新连接再订阅。
        if (identical(_client, client)) _client = null;
      });
    } on DshNotOpenable catch (e) {
      _followError = e.reason;
      _client = null;
      _set();
    } on DshNotLive {
      _client = null;
    }
  }

  void _onEvent(DshEvent e) {
    if (e is SessionSyncEvent) _epoch = e.epoch;
    _t.apply(e);
    if (e is SessionSnapshotEvent) {
      _loaded = true;
      // 用户进入对话页即请求激活（只在判定之后，且每个连接一次）。
      if (!_activated) {
        _activated = true;
        unawaited(_activate(hub, sessionId, epoch: e.followEpoch ?? _epoch));
      }
    }
    _set();
  }

  Future<void> _write(ActionRequest r, Future<void> Function() call) async {
    _writeResult = null;
    _set();
    try {
      await policy.run(r, call);
    } on ActionBlocked catch (e) {
      _writeResult = blockedText(e);
    } on DshNotOpenable catch (e) {
      _writeResult = e.reason;
    } on DshNotLive {
      _writeResult = rowUndelivered;
    } on DshRemoteException catch (e) {
      _writeResult = 'Host 拒绝：${e.message}';
    } on Object {
      _writeResult = rowUndelivered;
    }
    _set();
  }

  @override
  Future<void> send(String text) {
    final requestId = newIdempotencyKey();
    return _write(ActionRequest(ActionCategory.sendMessage, ActionSource.dshSession, lockKey: 'dsh-prompt/$sessionId'),
        () => hub.gated.prompt(sessionId, text, requestId: requestId));
  }

  @override
  Future<void> stop() => _write(ActionRequest(ActionCategory.stop, ActionSource.dshSession, lockKey: 'dsh-cancel/$sessionId'), () => hub.gated.cancel(sessionId));

  @override
  Future<void> answerApproval(String eventId, {required bool allow}) async {
    final request = _t.pendingApprovals[eventId];
    if (request == null) return;
    await _write(
      ActionRequest(allow ? ActionCategory.allowOnce : ActionCategory.deny, ActionSource.dshSession,
          lockKey: 'dsh/$sessionId/$eventId'),
      () => hub.gated.respondApproval(request, allow: allow),
    );
  }

  @override
  Future<void> submitAnswers(String eventId, Map<String, List<String>> selected) async {
    final request = _t.pendingQuestions[eventId];
    if (request == null) return;
    final answers = [for (final q in request.questions) QuestionAnswer(q.id, selected: selected[q.id] ?? const [])];
    await _write(ActionRequest(ActionCategory.answer, ActionSource.dshSession, lockKey: 'dsh/$sessionId/$eventId'),
        () => hub.gated.answerQuestion(request, answers));
  }

  @override
  void dispose() {
    _disposed = true;
    hub.removeListener(_onHub);
    hub.slot.state.removeListener(_onHub);
    unawaited(_sub?.cancel());
    _release();
    super.dispose();
  }
}

/// 关闭对话页时的缺省原因。
abstract final class NativeCopyClosed {
  static const member = '这是 Orkest 成员的会话，已关闭对话';
}
