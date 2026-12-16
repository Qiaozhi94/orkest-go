// Room（F044 T015 / T016，spec FR-004 / FR-005，AG-07 / AG-08）。
//
// 数据：`watchRoom(roomId)`（每次推完整快照、整体替换）+ `watchRuntime`（执行器在线状态，RoomView 不带）+ 在飞执行的
// `executionEvents`（工具步骤与轨迹）+ 已结束执行的 `executionAnswer`（完整回答，按 executionId 缓存）。
// 成员状态：最近一次执行 running / starting → 运行中；waiting_approval / waiting_input → 等你；unknown → 无法确认（琥珀虚线，
// 从不显示为运行中）；其余 → 空闲；执行器离线 → 离线（AC-004）。
// 写：发消息（每条草稿一个 clientMessageId，重试复用，不自动重发）、采纳 / 拒绝推荐（idempotencyKey）、失败「知道了」。
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart';
import '../security/action_policy.dart';
import 'combo_catalog.dart';
import 'host_registry.dart';
import 'inbox.dart';

enum MemberTone { run, wait, unknown, idle, offline }

class MemberChip {
  const MemberChip({required this.participantId, required this.label, required this.tone, required this.text, this.executorId, this.comboRef, this.ordinal});
  final String participantId;
  final String label;
  final MemberTone tone;
  final String text;
  final String? executorId;
  final String? comboRef;

  /// 同组合的编号成员（验证 / 并行调研派生）的序号，从 2 起；默认成员为 null（web `memberOrdinalOf`）。
  final int? ordinal;
}

/// 下一条消息发给谁：Room 里的成员，或还没有成员的组合（发出后 Core 按组合派生默认成员，web `targetsOf` 同一语义）。
sealed class SendTarget {
  const SendTarget();
}

final class ToMember extends SendTarget {
  const ToMember(this.member);
  final MemberChip member;
}

final class ToCombo extends SendTarget {
  const ToCombo(this.comboRef);
  final String comboRef;
}

const _running = {'running', 'starting'};
const _waiting = {'waiting_approval', 'waiting_input'};

/// 一次执行的步骤（executionEvents 折叠成的工具调用）。
class ExecStep {
  ExecStep(this.callId, this.name, this.detail);
  final String callId;
  final String name;
  final String detail;
  String? status;
  String? result;
}

class ExecTrace {
  final List<ExecStep> steps = [];

  /// 收到过这次执行的实时事件：[steps] 才是它的步骤。Core 的 executionEvents 对已结束的执行不回放（直接结束），
  /// 打开会话前就结束的执行 [steps] 永远是空的，不能当成「0 次」（Orkest BUG-20261203003）。
  bool live = false;
  final StringBuffer text = StringBuffer();
  String? state;
  int approvals = 0;
}

String _newId(String prefix) {
  final r = Random.secure();
  return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join()}';
}

class RoomModel extends ChangeNotifier {
  RoomModel(this.slot, this.policy, this.roomId) {
    _roomSub = slot.watch<RoomView>('room:$roomId', (api) => api.watchRoom(roomId)).listen(_onRoom, onError: (_) {});
    _rtSub = slot.watch<RuntimeView>('runtime', (api) => api.watchRuntime()).listen((v) {
      _runtime = v;
      notifyListeners();
    }, onError: (_) {});
    _view = slot.lastOf<RoomView>('room:$roomId');
    _runtime = slot.lastOf<RuntimeView>('runtime');
    unawaited(loadOptions());
  }

  final HostSlot slot;
  final ActionPolicy policy;
  final String roomId;
  late final StreamSubscription<RoomView> _roomSub;
  late final StreamSubscription<RuntimeView> _rtSub;
  RoomView? _view;
  RuntimeView? _runtime;
  final Map<String, ExecTrace> traces = {};
  final Map<String, StreamSubscription<ExecutionStreamItem>> _eventSubs = {};
  final Map<String, ExecutionAnswer> answers = {};
  final Set<String> _loadingAnswer = {};
  bool _disposed = false;

  RoomView? get view => _view;
  RuntimeView? get runtime => _runtime;

  // ---------------------------------------------------------------- 「交给谁」（BUG-20261206001）

  /// `startOptions` 的组合与执行器状态（Room 里可以发给任一组合，不只是已有成员）。
  StartOptions? options;
  (StartOptions?, String?, ComboCatalog)? _catalog;

  /// 打开 Room 时读一次，打开「交给谁」弹层前再读一次；读不到保留上一次。
  Future<void> loadOptions() async {
    try {
      final o = await slot.call((api) => api.startOptions());
      if (o is Ok<StartOptions>) {
        options = o.value;
        if (!_disposed) notifyListeners();
      }
    } on Object {
      // 读不到组合：胶囊照常显示当前成员，弹层写「还没有可用的执行组合」。
    }
  }

  /// 三层目录；审批档按本 Room 的档（不支持它的执行器整组置灰，#57）。
  ComboCatalog get catalog {
    final tier = _view?.approvalTier;
    final cached = _catalog;
    if (cached != null && identical(cached.$1, options) && cached.$2 == tier) return cached.$3;
    final c = ComboCatalog.of(options?.options ?? const [], options?.executors ?? const [], tier: tier);
    _catalog = (options, tier, c);
    return c;
  }
  String get title => (_view?.room as Map?)?['title'] as String? ?? '';

  /// 所属任务（产物按任务登记；独立会话为 null，不出「产物」入口）。
  String? get taskId => (_view?.room as Map?)?['task_id'] as String?;

  /// 某次派工的成员显示名（产物页的「成员 · rN」）。
  String? memberOfDispatch(String dispatchId) {
    final d = dispatches.where((x) => x['dispatch_id'] == dispatchId).firstOrNull;
    final p = d?['target_participant_id'] as String?;
    return p == null ? null : memberLabel(p);
  }

  void _onRoom(RoomView v) {
    _view = v;
    for (final e in executions) {
      final id = e['execution_id'] as String;
      final state = e['observed_state'] as String;
      if (_running.contains(state) || _waiting.contains(state)) {
        _followEvents(id);
      } else if (!answers.containsKey(id)) {
        unawaited(_loadAnswer(id));
      }
    }
    notifyListeners();
  }

  List<Map<String, Object?>> get messages => [for (final m in (_view?.messages ?? const [])) (m as Map).cast<String, Object?>()];
  List<Map<String, Object?>> get dispatches => [for (final d in (_view?.dispatches ?? const [])) (d as Map).cast<String, Object?>()];
  List<Map<String, Object?>> get executions => [for (final e in (_view?.executions ?? const [])) (e as Map).cast<String, Object?>()];
  List<Map<String, Object?>> get participants => [for (final p in (_view?.participants ?? const [])) (p as Map).cast<String, Object?>()];

  String? _userParticipant() => participants.where((p) => p['kind'] == 'user').map((p) => p['participant_id'] as String).firstOrNull;

  /// 某次派工的最新一次执行。
  Map<String, Object?>? executionOf(String dispatchId) {
    final l = executions.where((e) => e['dispatch_id'] == dispatchId).toList()
      ..sort((a, b) => ((a['sequence'] as num?) ?? 0).compareTo((b['sequence'] as num?) ?? 0));
    return l.lastOrNull;
  }

  /// 成员的显示名：取它最近一次派工的组合快照标签，退回 combo_ref。
  String memberLabel(String participantId) {
    for (final d in dispatches.reversed) {
      if (d['target_participant_id'] == participantId) {
        final label = (d['combo_snapshot'] as Map?)?['combo_label'];
        if (label is String) return label;
      }
    }
    final p = participants.where((x) => x['participant_id'] == participantId).firstOrNull;
    return (p?['combo_ref'] as String?) ?? '成员';
  }

  bool? _executorOnline(String? executorId) {
    if (executorId == null || _runtime == null) return null;
    for (final e in _runtime!.executors) {
      if (e.executorId == executorId) return e.online;
    }
    return null;
  }

  /// 首条派工是验证 / 并行调研的成员是编号成员（web `memberOriginOf`）。
  bool _numbered(String participantId) {
    final mine = dispatches.where((d) => d['target_participant_id'] == participantId).toList()
      ..sort((a, b) => (a['created_at'] as String).compareTo(b['created_at'] as String));
    final mode = mine.firstOrNull?['mode'];
    return mode == 'verify' || mode == 'research';
  }

  static int _byJoin(Map<String, Object?> a, Map<String, Object?> b) {
    final c = ((a['joined_at'] as String?) ?? '').compareTo((b['joined_at'] as String?) ?? '');
    return c != 0 ? c : (a['participant_id'] as String).compareTo(b['participant_id'] as String);
  }

  static String _dispatchTime(Map<String, Object?> d) =>
      (d['confirmed_at'] as String?) ?? (d['created_at'] as String);

  static String _dispatchActivity(Map<String, Object?> d) =>
      (d['submitted_at'] as String?) ?? _dispatchTime(d);

  static bool _hiddenRecommendation(Map<String, Object?> d) =>
      d['origin'] != 'user' && d['confirmed_at'] == null && d['recommendation_outcome'] == 'expired';

  static int _byDispatchTime(Map<String, Object?> a, Map<String, Object?> b) {
    final c = _dispatchTime(a).compareTo(_dispatchTime(b));
    return c != 0 ? c : (a['dispatch_id'] as String).compareTo(b['dispatch_id'] as String);
  }

  /// Room 里 active 的成员，按进 Room 的先后排（BUG-20261206001）。
  List<MemberChip> get members {
    final out = <MemberChip>[];
    final active = participants.where((p) => p['kind'] == 'agent' && p['state'] == 'active').toList()..sort(_byJoin);
    final numbered = [for (final p in participants.where((p) => p['kind'] == 'agent').toList()..sort(_byJoin)) if (_numbered(p['participant_id'] as String)) p];
    for (final p in active) {
      final id = p['participant_id'] as String;
      final mine = dispatches.where((d) => d['target_participant_id'] == id).toList()
        ..sort((a, b) => _dispatchActivity(a).compareTo(_dispatchActivity(b)));
      Map<String, Object?>? exec;
      for (final d in mine.reversed) {
        exec = executionOf(d['dispatch_id'] as String);
        if (exec != null) break;
      }
      final executorId = (exec?['executor_id'] as String?) ?? ((mine.lastOrNull?['combo_snapshot'] as Map?)?['executor_id'] as String?);
      final online = _executorOnline(executorId);
      final state = exec?['observed_state'] as String?;
      final (tone, text) = online == false
          ? (MemberTone.offline, '离线')
          : switch (state) {
              'running' || 'starting' => (MemberTone.run, '运行中'),
              'waiting_approval' => (MemberTone.wait, '等你审批'),
              'waiting_input' => (MemberTone.wait, '等你回答'),
              'unknown' => (MemberTone.unknown, '无法确认'),
              _ => (MemberTone.idle, '空闲'),
            };
      final comboRef = p['combo_ref'] as String?;
      int? ordinal;
      if (_numbered(id)) {
        ordinal = numbered.where((x) => x['combo_ref'] == comboRef).toList().indexWhere((x) => x['participant_id'] == id) + 2;
      }
      out.add(MemberChip(participantId: id, label: memberLabel(id), tone: tone, text: text, executorId: executorId, comboRef: comboRef, ordinal: ordinal));
    }
    return out;
  }

  /// 时间线（BUG-20261215001，对齐 web `timelineOf`）：消息按 seq/时间排，有来源消息的派工紧跟其来源消息之后，
  /// 无来源消息的派工按 confirmed_at ?? created_at 插到消息块之间；过期且未确认的推荐不进时间线。
  List<Object> get timeline {
    final sortedMsgs = [...messages]..sort((a, b) {
      final sa = (a['seq'] as num?)?.toInt();
      final sb = (b['seq'] as num?)?.toInt();
      if (sa != null && sb != null && sa != sb) return sa.compareTo(sb);
      return (a['created_at'] as String).compareTo(b['created_at'] as String);
    });
    final msgIds = {for (final m in sortedMsgs) m['message_id'] as String};
    final visibleDispatches = [for (final d in dispatches) if (!_hiddenRecommendation(d)) d]..sort(_byDispatchTime);
    final bySource = <String, List<Map<String, Object?>>>{};
    final orphans = <Map<String, Object?>>[];
    for (final d in visibleDispatches) {
      final src = d['source_message_id'] as String?;
      if (src != null && msgIds.contains(src)) {
        (bySource[src] ??= []).add(d);
      } else {
        orphans.add(d);
      }
    }
    final out = <Object>[];
    var nextOrphan = 0;
    for (final m in sortedMsgs) {
      final mAt = m['created_at'] as String;
      while (nextOrphan < orphans.length && _dispatchTime(orphans[nextOrphan]).compareTo(mAt) < 0) {
        out.add(orphans[nextOrphan++]);
      }
      out.add(m);
      final linked = bySource[m['message_id'] as String];
      if (linked != null) out.addAll(linked);
    }
    while (nextOrphan < orphans.length) {
      out.add(orphans[nextOrphan++]);
    }
    return out;
  }

  bool isUserMessage(Map<String, Object?> m) => m['author_participant_id'] == _userParticipant();

  // ---------------------------------------------------------------- 执行事件与回答

  void _followEvents(String executionId) {
    if (_eventSubs.containsKey(executionId)) return;
    final trace = traces.putIfAbsent(executionId, ExecTrace.new);
    _eventSubs[executionId] = slot.watch<ExecutionStreamItem>('exec:$executionId', (api) => api.executionEvents(executionId)).listen((ev) {
      trace.live = true;
      switch (ev.kind) {
        case 'text':
          trace.text.write(ev.delta ?? '');
        case 'tool_use':
          trace.steps.add(ExecStep(ev.callId ?? '', ev.name ?? '工具', ev.detailJson ?? ''));
        case 'tool_result':
          final s = trace.steps.where((x) => x.callId == ev.callId).lastOrNull;
          if (s != null) {
            s.status = ev.status;
            s.result = ev.detailJson;
          }
        case 'status':
          trace.state = ev.state;
        case 'approval_request':
          trace.approvals++;
      }
      if (!_disposed) notifyListeners();
    }, onError: (_) {});
  }

  /// 打开轨迹（AG-08）时补订阅（已结束的执行也能看）。
  void ensureTrace(String executionId) => _followEvents(executionId);

  Future<void> _loadAnswer(String executionId) async {
    if (!_loadingAnswer.add(executionId)) return;
    try {
      final out = await slot.call((api) => api.executionAnswer(executionId));
      if (out is Ok<ExecutionAnswer>) {
        answers[executionId] = out.value;
        if (!_disposed) notifyListeners();
      }
    } on Object {
      // 读不到回答：照样显示派工行，回答处写「读不到」。
    } finally {
      _loadingAnswer.remove(executionId);
    }
  }

  // ---------------------------------------------------------------- 发消息（T016）

  String draft = '';
  String? mentionParticipantId;
  String? _clientMessageId;
  ItemResult? sendResult;

  void setDraft(String v) {
    if (v == draft) return;
    draft = v;
    // 草稿改了而上一次结果是明确的拒绝：这是一条新草稿，换新的 clientMessageId（结果未知时不换，重试必须同一个）。
    if (sendResult?.retry == null) _clientMessageId = null;
    notifyListeners();
  }

  /// 弹层里选的、Room 里还没有默认成员的组合；发出后成员出现，[target] 自动落到它身上。
  String? targetComboRef;

  /// 点成员圈：下一条发给它。
  void mention(String? participantId) {
    mentionParticipantId = participantId;
    targetComboRef = null;
    notifyListeners();
  }

  /// 「交给谁」里选了组合：Room 里已有它的默认成员即选中那个成员，否则记下组合（发出后派生新成员）。
  void selectCombo(String comboRef) {
    final member = _defaultMemberOf(comboRef);
    mentionParticipantId = member?.participantId;
    targetComboRef = member == null ? comboRef : null;
    notifyListeners();
  }

  MemberChip? _defaultMemberOf(String comboRef) => members.where((m) => m.comboRef == comboRef && m.ordinal == null).firstOrNull;

  /// 下一条发给谁：点过的成员（仍在 Room 里）→ 选过的组合（已有默认成员则是它）→ 最早进 Room 的成员。
  SendTarget? get target {
    final all = members;
    final picked = all.where((m) => m.participantId == mentionParticipantId).firstOrNull;
    if (picked != null) return ToMember(picked);
    final ref = targetComboRef;
    if (ref != null) {
      final member = _defaultMemberOf(ref);
      return member != null ? ToMember(member) : ToCombo(ref);
    }
    final first = all.firstOrNull;
    return first == null ? null : ToMember(first);
  }

  Future<void> send() async {
    final body = draft.trim();
    if (body.isEmpty) return;
    final id = _clientMessageId ??= _newId('msg');
    final to = target;
    sendResult = const ItemResult(ResultState.sending, '发送中');
    notifyListeners();
    try {
      final out = await policy.run(
        ActionRequest(ActionCategory.sendMessage, ActionSource.orkest, lockKey: 'send:$roomId'),
        () => slot.call((api) => api.send({
              'roomId': roomId,
              'clientMessageId': id,
              'body': body,
              'mentions': [
                ?switch (to) {
                  ToMember(:final member) => {'participantId': member.participantId},
                  ToCombo(:final comboRef) => {'comboRef': comboRef},
                  null => null,
                },
              ],
            })),
      );
      switch (out) {
        case Ok():
          sendResult = null;
          draft = '';
          _clientMessageId = null;
        case Rejected(:final rejection):
          // 被拒：草稿保留、写原因，可改后重发（改了即新草稿、新 id）。
          sendResult = ItemResult(ResultState.bad, '未发出：${rejectionText(rejection)}');
      }
    } on AlreadyInFlight {
      return;
    } on NotConnected catch (e) {
      sendResult = ItemResult(ResultState.bad, e.label, retry: send);
    } on Object catch (e) {
      // 结果未知（断线、超时）：保留草稿与同一 clientMessageId，给「重试」，不自动重发。
      sendResult = ItemResult(ResultState.bad, e is NotLive || e is RemoteFailure ? '不知道 Host 是否收到，点重试（不会重复发送）' : '$e', retry: send);
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- 推荐与失败

  final Map<String, ItemResult> results = {};
  final Map<String, String> _idem = {};

  Future<void> _write(String key, String okKey, Future<Outcome<Object?>> Function(OrkestApi api) f) async {
    results[key] = const ItemResult(ResultState.sending, '发送中…');
    notifyListeners();
    try {
      final out = await policy.run(ActionRequest(ActionCategory.recommendation, ActionSource.orkest, lockKey: 'room:$key'), () => slot.call(f));
      results[key] = switch (out) {
        Ok() => ItemResult(ResultState.ok, okText[okKey] ?? '已送达'),
        Rejected(:final rejection) => ItemResult(ResultState.bad, rejectionText(rejection)),
      };
    } on AlreadyInFlight {
      return;
    } on Object {
      results[key] = ItemResult(ResultState.bad, '未送达：没有连上 Host', retry: () => _write(key, okKey, f));
    }
    notifyListeners();
  }

  Future<void> adopt(String dispatchId) {
    final key = _idem.putIfAbsent(dispatchId, () => _newId('adopt'));
    return _write(dispatchId, 'adopt', (api) => api.confirmRecommendation(dispatchId: dispatchId, idempotencyKey: key));
  }

  Future<void> rejectRecommendation(String dispatchId) => _write(dispatchId, 'reject', (api) => api.rejectRecommendation(dispatchId));

  Future<void> acknowledge(String dispatchId) => _write(dispatchId, 'ack', (api) => api.acknowledgeFailure(dispatchId));

  @override
  void dispose() {
    _disposed = true;
    unawaited(_roomSub.cancel());
    unawaited(_rtSub.cancel());
    for (final s in _eventSubs.values) {
      unawaited(s.cancel());
    }
    super.dispose();
  }
}
