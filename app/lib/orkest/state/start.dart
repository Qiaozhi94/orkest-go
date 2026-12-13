// 派工与新会话（F044 T020 / T037，spec FR-006，AG-09）。
//
// 组合来自 `startOptions`（离线 / 不可用的组合置灰并写原因）；审批档三档，**未改选不传**（由 Host 按新建默认档写入，静默失效 #49）；
// 提交走 action_policy 的「派工与新会话」类；结果未知时重提复用同一个 `idempotencyKey`（Host 只建一个）。
// startTask 拒绝带 `taskId` = 任务已建、首派未发出：跳到该任务的 Room 显示原因，不再提交；startRoom 的 `{room, send: 拒绝}` 同理。
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart' show GatewayError, PluginUnavailable;
import '../security/action_policy.dart';
import 'combo_catalog.dart';
import 'drafts.dart';
import 'host_registry.dart';
import 'inbox.dart';

String _newKey(String p) {
  final r = Random.secure();
  return '$p-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${List.generate(10, (_) => r.nextInt(36).toRadixString(36)).join()}';
}

/// 提交的结局。
sealed class StartOutcome {
  const StartOutcome();
}

/// 建好且首派已发出：打开该 Room。
final class Started extends StartOutcome {
  const Started(this.roomId, this.title, {required this.task, required this.firstMessage, this.dispatchId});
  final String roomId;
  final String title;

  final bool task;
  final String firstMessage;

  /// 首派的派工 id（外屏新卡上的「停止」即取消它）；Host 没回时为 null。
  final String? dispatchId;
}

/// 建好了但首派没发出：打开该 Room 并显示原因，不再提交。
final class StartedWithoutDispatch extends StartOutcome {
  const StartedWithoutDispatch(this.roomId, this.title, this.reason, {required this.task});
  final String roomId;
  final String title;
  final String reason;
  final bool task;
}

/// Host 已建任务，客户端还在定位它的主 Room。
final class StartedTaskLocating extends StartOutcome {
  const StartedTaskLocating(this.taskId, this.title, this.rejection);
  final String taskId;
  final String title;
  final String rejection;

  String get reason => '任务已建好，暂时找不到会话：$rejection。点重试定位原任务。';
}

/// 直接被拒（预检不过等）：什么都没建，草稿保留，可改后重提（新键）。
final class StartRejected extends StartOutcome {
  const StartRejected(this.reason);
  final String reason;
}

/// 结果未知（断线 / 超时）：保留草稿与同一个幂等键，「重试」复用。
final class StartUnknown extends StartOutcome {
  const StartUnknown(this.reason);
  final String reason;
}

/// 被本机挡下（未认证 / 未连上）：一个请求都没发。
final class StartBlocked extends StartOutcome {
  const StartBlocked(this.reason);
  final String reason;
}

class _StartAttempt {
  _StartAttempt(this.task, this.input, this.onAccepted);

  final bool task;
  final Map<String, Object?> input;
  final VoidCallback? onAccepted;
  StartedTaskLocating? pending;
}

/// 同一 Host 的草稿与提交记录共用生命周期，切屏和切走 Host 都不丢。
class StartSession extends ChangeNotifier {
  final drafts = DraftStore();
  _StartAttempt? _attempt;
  StartOutcome? _last;
  bool _submitting = false;
  bool _retired = false;

  void _changed() {
    if (!_retired) notifyListeners();
  }

  @override
  void dispose() {
    _retired = true;
    _attempt = null;
    _last = null;
    drafts.dispose();
    super.dispose();
  }
}

class StartSessions {
  final _byHost = <String, StartSession>{};

  StartSession forHost(String hostId) => _byHost.putIfAbsent(hostId, StartSession.new);

  /// 明确移除 Host 或退出账户才清除，普通断开与切换会保留。
  void forgetWhere(bool Function(String hostId) matches) {
    for (final id in _byHost.keys.where(matches).toList()) {
      _byHost.remove(id)!.dispose();
    }
  }
}

final startSessionsProvider = Provider<StartSessions>((ref) {
  final sessions = StartSessions();
  ref.onDispose(() => sessions.forgetWhere((_) => true));
  return sessions;
});

class StartModel extends ChangeNotifier {
  StartModel(this.slot, this.policy, this._session) {
    _session.addListener(notifyListeners);
  }
  final HostSlot slot;
  final ActionPolicy policy;

  StartOptions? options;
  List<ProjectView> projects = const [];
  String? loadError;

  String? comboRef;
  String? projectId;

  /// null = 未改选（不传，按 Host 的新建默认档）。
  String? tier;
  String behavior = 'implement';

  /// 新会话的行为（`startRoom.mode`；外屏新建页的「讨论 / 检视 / 实现」）。null = 不传，由 Host 按默认行为。
  String? roomMode;
  String goal = '';

  final StartSession _session;
  bool get submitting => _session._submitting;
  StartOutcome? get last => _session._last;
  String? get retryLabel => switch (_session._attempt) {
    _StartAttempt(pending: final pending) when pending != null => '重试定位原任务',
    _StartAttempt() when !submitting => '重试原提交',
    _ => null,
  };

  /// 首页随主壳常驻：读组合 / 发起在途时切走 Host（主壳卸掉）不再通知。
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _session.removeListener(notifyListeners);
    super.dispose();
  }

  Future<void> load() async {
    try {
      final o = await slot.call((api) => api.startOptions());
      if (o is Ok<StartOptions>) {
        options = o.value;
        comboRef ??= catalog.firstSelectable?.comboRef;
      }
      try {
        final p = await slot.call((api) => api.listProjectsForStart());
        projects = p.where((x) => x.json['state'] != 'archived').toList();
      } on PluginUnavailable {
        projects = const []; // Host 没有项目服务：胶囊只有「无项目」，连接不降级
      } on GatewayError {
        projects = const [];
      }
    } on Object catch (e) {
      loadError = '$e';
    }
    notifyListeners();
  }

  List<ComboOption> get combos => options?.options ?? const [];
  List<ComboOption> get availableCombos => combos.where((c) => disabledReason(c) == null).toList();

  /// 「交给谁」的三层目录（BUG-20261206001）；审批档按将要用的档（未改选时是 Host 的新建默认档）判，不支持的执行器置灰（#57）。
  ComboCatalog get catalog {
    final t = tier ?? hostDefaultTier;
    final cached = _catalog;
    if (cached != null && identical(cached.$1, options) && cached.$2 == t) return cached.$3;
    final c = ComboCatalog.of(combos, options?.executors ?? const [], tier: t);
    _catalog = (options, t, c);
    return c;
  }

  (StartOptions?, String?, ComboCatalog)? _catalog;

  /// 置灰原因（执行器离线 / 审批档不支持 / 组合不可用 / 状态未知）；null = 可选。执行器 offline 优先：组合自己即使 available / unknown，
  /// 执行器离线也派不出去（FR-006「startOptions 显示某组合的执行器 offline → 置灰并写明离线原因」）。
  String? disabledReason(ComboOption c) => catalog.disabledReason(c);

  /// Host 的新建默认档（`coreFacts.defaultApprovalTier`）：预选「默认（…）」里显示它；未改选不传（#49）。
  String? get hostDefaultTier => slot.coreFacts?.defaultApprovalTier;

  void set(void Function() f) {
    f();
    notifyListeners();
  }

  Future<StartOutcome> submit({required bool task, VoidCallback? onAccepted}) async {
    const hostRemoved = StartBlocked('Host 已移除');
    if (_session._retired) return hostRemoved;
    if (submitting) return const StartBlocked('正在提交');
    _session._submitting = true;
    _session._changed();
    try {
      final out = await policy.run(
        const ActionRequest(ActionCategory.dispatch, ActionSource.orkest, lockKey: 'start'),
        () {
          if (_session._retired) return Future<StartOutcome>.value(hostRemoved);
          final attempt = _session._attempt ??= _newAttempt(task, onAccepted);
          return switch (attempt.pending) {
            final pending? => _locateTask(pending),
            null => attempt.task ? _startTask(attempt) : _startRoom(attempt),
          };
        },
      );
      if (_session._retired) return hostRemoved;
      _session._last = out;
      if (out is Started || out is StartedWithoutDispatch || out is StartRejected) {
        final attempt = _session._attempt;
        _session._attempt = null;
        if (out is! StartRejected) attempt?.onAccepted?.call();
      }
    } on NotConnected catch (e) {
      _session._last = StartBlocked(e.label);
    } on AlreadyInFlight {
      _session._last = const StartBlocked('正在提交');
    } on Object catch (e) {
      _session._last = StartUnknown('不知道 Host 是否收到（$e），点重试不会建第二个');
    } finally {
      _session._submitting = false;
      _session._changed();
    }
    return _session._retired ? hostRemoved : _session._last!;
  }

  _StartAttempt _newAttempt(bool task, VoidCallback? onAccepted) {
    final message = goal.trim();
    return _StartAttempt(task, {
      'idempotencyKey': _newKey('start'),
      'approvalTier': ?tier,
      if (task) ...{
        'goal': message,
        'comboRef': comboRef,
        'behavior': behavior,
        'projectId': ?projectId,
      } else ...{
        'body': message,
        'mentions': [if (comboRef != null) {'comboRef': comboRef}],
        'clientMessageId': _newKey('msg'),
        'mode': ?roomMode,
      },
    }, onAccepted);
  }

  Future<StartOutcome> _startTask(_StartAttempt attempt) async {
    final goal = attempt.input['goal'] as String;
    final r = await slot.liveOperation().call((api) => api.startTask(attempt.input));
    if (r.ok) {
      final first = (r.json['dispatches'] as List?)?.firstOrNull as Map?;
      return Started(
        r.room?.json['room_id'] as String? ?? '',
        r.task?.json['title'] as String? ?? goal,
        task: true,
        firstMessage: goal,
        dispatchId: first?['dispatch_id'] as String?,
      );
    }
    final reason = rejectionText(Rejection(r.json));
    final taskId = r.taskId;
    if (taskId == null) return StartRejected(reason);
    return _locateTask(attempt.pending = StartedTaskLocating(taskId, goal, reason));
  }

  Future<StartOutcome> _locateTask(StartedTaskLocating created) async {
    try {
      final roomId = await slot.liveOperation().firstFrame(
        (api) => api.watchTaskList().expand((rows) => [
          for (final row in rows)
            if (row.taskId == created.taskId)
              if (row.roomId case final String id) id,
        ]),
        const Duration(seconds: 10),
      );
      if (roomId == null) return created;
      return StartedWithoutDispatch(roomId, created.title, created.rejection, task: true);
    } on Object {
      return created;
    }
  }

  Future<StartOutcome> _startRoom(_StartAttempt attempt) async {
    final message = attempt.input['body'] as String;
    final out = await slot.liveOperation().call((api) => api.startRoom(attempt.input));
    switch (out) {
      case Ok(:final value):
        final room = (value.json['room'] as Map).cast<String, Object?>();
        final send = (value.json['send'] as Map).cast<String, Object?>();
        final roomId = room['room_id'] as String;
        final title = room['title'] as String? ?? message;
        if (send['ok'] == false) return StartedWithoutDispatch(roomId, title, rejectionText(Rejection(send)), task: false);
        final first = (send['dispatches'] as List?)?.firstOrNull as Map?;
        return Started(roomId, title, task: false, firstMessage: message, dispatchId: first?['dispatch_id'] as String?);
      case Rejected(:final rejection):
        return StartRejected(rejectionText(rejection));
    }
  }
}
