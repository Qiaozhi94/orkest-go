// 收件箱（F044 T012，spec FR-002 / FR-003 / UX-001 / UX-002，AG-03 / 04 / 05）。
//
// 数据：当前 Host 槽的 `watchActionInbox`（每次推完整列表，整体替换）。「需处理」（待批准、待作答、待确认推荐）在前、其余
// （失败、无法确认等）在后，同类按 `at` 倒序；红线审批排在「需处理」最前。每张卡一条结果行：发送中 / 已送达 / 已在别处应答 /
// 已过期 / 被拒绝 + 原因 / 未送达 + 重试——写操作只在 Host 返回后显示成功，断线只显示「未送达」（不变量 1）。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart';
import '../security/action_policy.dart';
import '../security/cache.dart';
import 'host_registry.dart';

const needCodes = {'waiting_approval', 'waiting_input', 'recommendation_pending'};

/// 收件箱里的一张卡：一条强提醒，或强提醒下挂的一条审批 / 提问（一个派工可能同时有多条审批）。
class InboxItem {
  InboxItem(this.entry, {this.approval, this.input});
  final ActionInboxEntry entry;
  final ActionInboxApproval? approval;
  final ActionInboxInput? input;

  String get code => entry.code;
  bool get need => needCodes.contains(code);

  /// 卡的稳定 id：审批 / 提问按 (executionId, requestId)，其余按 sourceKey。
  String get id => approval != null
      ? 'a:${approval!.executionId}/${approval!.requestId}'
      : input != null
          ? 'i:${input!.executionId}/${input!.requestId}'
          : 's:${entry.sourceKey}';

  bool get redLine => approval?.redLineId != null;
  String get title => entry.taskTitle ?? entry.roomTitle ?? '';
  DateTime get at => DateTime.tryParse(entry.at) ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// 推荐卡的派工（`ref.kind = dispatch`）。
  String? get dispatchId => entry.ref['kind'] == 'dispatch' ? entry.ref['id'] as String? : null;

  /// 审批的成员名（派工的组合快照，与 ApprovalBatchItem.combo 同义）。
  String get member {
    final combo = approval?.combo;
    final label = combo?['combo_label'];
    if (label is String && label.isNotEmpty) return label;
    return '';
  }

  /// 提问的题目（questionsJson：`[{id, question, options[{label}], multiSelect}]`）。
  List<Map<String, Object?>> get questions {
    final raw = input?.questionsJson;
    if (raw == null) return const [];
    try {
      final v = jsonDecode(raw);
      if (v is List) return [for (final q in v) if (q is Map) q.cast<String, Object?>()];
      if (v is Map && v['questions'] is List) return [for (final q in v['questions'] as List) if (q is Map) q.cast<String, Object?>()];
    } on FormatException {
      // 读不出题目：作答页只给「跳过」。
    }
    return const [];
  }
}

enum ResultState { sending, ok, warn, bad }

class ItemResult {
  const ItemResult(this.state, this.text, {this.retry});
  final ResultState state;
  final String text;

  /// 「重试」：用同一幂等键重发（不自动重发）。
  final Future<void> Function()? retry;
}

/// 送达后的文案（交互稿 OKTEXT）。
const okText = {
  'allow': '已送达 · 允许本次',
  'deny': '已送达 · 已拒绝',
  'remember': '已送达 · 已允许并记住规则',
  'grant': '已送达 · 本次派工总是允许',
  'upgrade': '已送达 · 已允许，任务切到自动档',
  'batch': '已送达 · 批量允许',
  'skip': '已送达 · 已跳过',
  'submit': '已送达 · 已回答',
  'adopt': '已送达 · 已采纳',
  'reject': '已送达 · 推荐已拒绝',
  'ack': '已送达 · 已知悉',
};

/// 拒绝码 → 给人看的原因。
String rejectionText(Rejection r) => switch (r.code) {
      'approval_not_pending' || 'input_not_pending' || 'execution_unknown' => '该请求已过期',
      'approval_settled' => '已在别处应答，本次未生效',
      'not_proposed' => '这条推荐已处理',
      _ => '被拒绝：${r.message}',
    };

class InboxModel extends ChangeNotifier {
  InboxModel(this.slot, this.policy, {this.cache}) {
    _sub = slot.watch<List<ActionInboxEntry>>('inbox', (api) => api.watchActionInbox()).listen(_onFrame, onError: (_) {});
    final last = slot.lastOf<List<ActionInboxEntry>>('inbox');
    if (last != null) {
      _entries = last;
    } else if (cache != null) {
      // 冷启动还没连上：先显示加密缓存里的列表级快照（只有 code / 摘要 / 标题 / 时间，写按钮在非 live 时本就置灰）。
      unawaited(cache!.read(slot.profile.hostId).then((c) {
        if (_disposed || _loaded || c['inbox'] == null) return;
        _entries = [for (final r in c['inbox']!) ActionInboxEntry({'ref': const <String, Object?>{}, ...r})];
        notifyListeners();
      }));
    }
  }

  final HostSlot slot;
  final ActionPolicy policy;
  final ListCache? cache;
  late final StreamSubscription<List<ActionInboxEntry>> _sub;
  List<ActionInboxEntry> _entries = const [];
  bool _loaded = false;
  bool _disposed = false;
  final Map<String, ItemResult> results = {};

  bool get loaded => _loaded || _entries.isNotEmpty;

  /// 已收到当前连接的真实一帧（不是冷启动的缓存快照）：守候的提醒汇总在这之后才取基线（T022）。
  bool get hasLiveFrame => _loaded;

  void _onFrame(List<ActionInboxEntry> v) {
    _entries = v;
    _loaded = true;
    unawaited(cache?.put(slot.profile.hostId, 'inbox', [for (final e in v) e.json]));
    // 已结算（从列表消失）的卡，结果行随之清掉；仍在的保留。
    final ids = items.map((i) => i.id).toSet();
    results.removeWhere((k, r) => !ids.contains(k) && r.state != ResultState.bad);
    notifyListeners();
  }

  /// 展开：审批 / 提问按条成卡，其余一条一卡。
  List<InboxItem> get items {
    final out = <InboxItem>[];
    for (final e in _entries) {
      if (e.weak == true) continue;
      final approvals = e.approvals ?? const <ActionInboxApproval>[];
      final inputs = e.inputs ?? const <ActionInboxInput>[];
      if (e.code == 'waiting_approval' && approvals.isNotEmpty) {
        for (final a in approvals) {
          out.add(InboxItem(e, approval: a));
        }
      } else if (e.code == 'waiting_input' && inputs.isNotEmpty) {
        for (final i in inputs) {
          out.add(InboxItem(e, input: i));
        }
      } else {
        out.add(InboxItem(e));
      }
    }
    return out;
  }

  /// 需处理：红线审批最前，其余按时间倒序。
  List<InboxItem> get need {
    final l = items.where((i) => i.need).toList()
      ..sort((a, b) {
        if (a.redLine != b.redLine) return a.redLine ? -1 : 1;
        return b.at.compareTo(a.at);
      });
    return l;
  }

  List<InboxItem> get watch => items.where((i) => !i.need).toList()..sort((a, b) => b.at.compareTo(a.at));

  int get needCount => need.length;

  InboxItem? byId(String id) => items.where((i) => i.id == id).firstOrNull;

  // ---------------------------------------------------------------- 动作

  Future<void> _write<T>(String id, String okKey, ActionRequest req, Future<Outcome<T>> Function(OrkestApi api) send, {
    bool Function(T)? wasRepeated,
    List<String>? Function(T)? savedRules,
  }) async {
    Future<void> attempt() async {
      results[id] = const ItemResult(ResultState.sending, '发送中…');
      notifyListeners();
      try {
        final out = await policy.run(req, () => slot.call(send));
        switch (out) {
          case Ok(:final value):
            final repeated = wasRepeated?.call(value) ?? false;
            // 记住规则：显示 Host 返回写入的规则 id（此后同类调用不再来问）。
            final rules = savedRules?.call(value) ?? const <String>[];
            final text = '${okText[okKey] ?? '已送达'}${rules.isEmpty ? '' : '（规则 ${rules.join('、')}）'}';
            results[id] = repeated ? const ItemResult(ResultState.warn, '已在别处应答，本次未生效') : ItemResult(ResultState.ok, text);
          case Rejected(:final rejection):
            results[id] = ItemResult(rejection.code == 'approval_settled' ? ResultState.warn : ResultState.bad, rejectionText(rejection));
        }
      } on AlreadyInFlight {
        return;
      } on NotConnected {
        results[id] = ItemResult(ResultState.bad, '未送达：没有连上 Host', retry: attempt);
      } on NotLive {
        results[id] = ItemResult(ResultState.bad, '未送达：没有连上 Host', retry: attempt);
      } on RemoteFailure {
        // 结果未知（断线、超时）：保留「重试」，同一幂等键，不自动重发。
        results[id] = ItemResult(ResultState.bad, '未送达：没有连上 Host', retry: attempt);
      }
      notifyListeners();
    }

    await attempt();
  }

  Future<void> answerApproval(InboxItem it, String decision, {Map<String, Object?>? action, String okKey = 'allow'}) {
    final a = it.approval!;
    final category = switch (action?['kind']) {
      'remember' || 'grant_dispatch' => ActionCategory.rememberOrAlways,
      'upgrade_task_to_auto' => ActionCategory.upgradeToAuto,
      _ => decision == 'deny' ? ActionCategory.deny : ActionCategory.allowOnce,
    };
    return _write(
      it.id,
      decision == 'deny' ? 'deny' : okKey,
      ActionRequest(category, ActionSource.orkest, lockKey: '${a.executionId}/${a.requestId}'),
      (api) => api.answerApproval(executionId: a.executionId, requestId: a.requestId, decision: decision, action: action),
      wasRepeated: (value) => value.repeated,
      savedRules: (value) => value.ruleIds,
    );
  }

  Future<void> answerInput(InboxItem it, {required bool skip, Map<String, Object?>? answers}) {
    final i = it.input!;
    return _write(
      it.id,
      skip ? 'skip' : 'submit',
      ActionRequest(ActionCategory.answer, ActionSource.orkest, lockKey: '${i.executionId}/${i.requestId}'),
      (api) => api.answerInput(executionId: i.executionId, requestId: i.requestId, action: skip ? 'decline' : 'accept', answers: answers),
      wasRepeated: (value) => value.repeated,
    );
  }

  /// 采纳 / 拒绝推荐：幂等键每张卡生成一次、重试复用。
  final Map<String, String> _idem = {};
  Future<void> answerRecommendation(InboxItem it, {required bool adopt}) {
    final dispatchId = it.dispatchId;
    if (dispatchId == null) return Future.value();
    final key = _idem.putIfAbsent(it.id, () => 'ag-${DateTime.now().microsecondsSinceEpoch}-${it.id.hashCode}');
    return _write(
      it.id,
      adopt ? 'adopt' : 'reject',
      ActionRequest(ActionCategory.recommendation, ActionSource.orkest, lockKey: 'rec/$dispatchId'),
      (api) => adopt ? api.confirmRecommendation(dispatchId: dispatchId, idempotencyKey: key) : api.rejectRecommendation(dispatchId),
    );
  }

  // ---------------------------------------------------------------- 审批详情（隐藏项、记住规则候选）

  final Map<String, ApprovalCardInfo> cardInfo = {};
  final Map<String, Future<ApprovalCardInfo?>> _loadingInfo = {};

  /// 取审批详情（`approvalCardInfo`）：卡片据此隐藏不可用的项；只读、不经 action_policy。加载中再调用拿到同一个 future。
  Future<ApprovalCardInfo?> loadCardInfo(InboxItem it) {
    final a = it.approval;
    if (a == null) return Future.value();
    final cached = cardInfo[it.id];
    if (cached != null) return Future.value(cached);
    return _loadingInfo.putIfAbsent(it.id, () async {
      try {
        final out = await slot.call((api) => api.approvalCardInfo(executionId: a.executionId, requestId: a.requestId));
        if (out is Ok<ApprovalCardInfo>) {
          cardInfo[it.id] = out.value;
          notifyListeners();
          return out.value;
        }
      } on Object {
        // 读不到详情：卡片按缺省显示（更宽的授权项点了以后 Host 会按规则拒绝）。
      } finally {
        _loadingInfo.remove(it.id);
      }
      return null;
    });
  }

  // ---------------------------------------------------------------- 批量（FR-003，US-001 场景 7）

  /// 预览「全部允许」：`previewApprovalBatch({all: true})` 的快照（token 绑定子集）。
  Future<Outcome<ApprovalBatchPreview>> previewBatch() => slot.call((api) => api.previewApprovalBatch(const {'all': true}));

  /// 批量结果：按 (executionId/requestId) 的人话文案。
  final Map<String, ItemResult> batchResults = {};

  /// 确认后批量允许；逐项按 `ApprovalBatchOutcome` 显示 Host 的结果。
  Future<String?> answerBatch(ApprovalBatchPreview preview) async {
    try {
      final out = await policy.run(
        const ActionRequest(ActionCategory.batchAllow, ActionSource.orkest, lockKey: 'batch'),
        () => slot.call((api) => api.answerApprovalsBatch(
              token: preview.token,
              items: [for (final i in preview.items) {'executionId': i.executionId, 'requestId': i.requestId}],
              decision: 'allow',
            )),
      );
      switch (out) {
        case Ok(:final value):
          for (final r in value.results) {
            final id = 'a:${r.executionId}/${r.requestId}';
            results[id] = ItemResult(r.outcome == 'answered' ? ResultState.ok : (r.outcome == 'rejected' ? ResultState.bad : ResultState.warn), batchOutcomeText(r));
          }
          notifyListeners();
          return null;
        case Rejected(:final rejection):
          return rejectionText(rejection);
      }
    } on ActionBlocked {
      return '未送达：没有连上 Host';
    } on RemoteFailure {
      return '未送达：没有连上 Host';
    } on NotLive {
      return '未送达：没有连上 Host';
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _entries = const [];
    _loaded = false;
    results.clear();
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// `ApprovalBatchOutcome` 六值（US-001 场景 7）。
String batchOutcomeText(ApprovalBatchItemResult r) => switch (r.outcome) {
      'answered' => '已送达 · 批量允许',
      'already_answered' => '已在别处应答，本次未生效',
      'expired' => '该请求已过期',
      'execution_changed' => '执行已更换，本次未生效',
      'not_in_snapshot' => '不在确认的清单里，未处理',
      _ => '被拒绝：${r.message ?? '原因未知'}',
    };
