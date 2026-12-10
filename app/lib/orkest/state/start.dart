// 派工与新会话（F044 T020 / T037，spec FR-006，AG-09）。
//
// 组合来自 `startOptions`（离线 / 不可用的组合置灰并写原因）；审批档三档，**未改选不传**（由 Host 按新建默认档写入，静默失效 #49）；
// 提交走 action_policy 的「派工与新会话」类；结果未知时重提复用同一个 `idempotencyKey`（Host 只建一个）。
// startTask 拒绝带 `taskId` = 任务已建、首派未发出：跳到该任务的 Room 显示原因，不再提交；startRoom 的 `{room, send: 拒绝}` 同理。
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart' show GatewayError, PluginUnavailable;
import '../security/action_policy.dart';
import 'combo_catalog.dart';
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
  const Started(this.roomId, this.title, {this.dispatchId});
  final String roomId;
  final String title;

  /// 首派的派工 id（外屏新卡上的「停止」即取消它）；Host 没回时为 null。
  final String? dispatchId;
}

/// 建好了但首派没发出：打开该 Room 并显示原因，不再提交。
final class StartedWithoutDispatch extends StartOutcome {
  const StartedWithoutDispatch(this.roomId, this.title, this.reason);
  final String roomId;
  final String title;
  final String reason;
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

class StartModel extends ChangeNotifier {
  StartModel(this.slot, this.policy);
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

  String? _idempotencyKey;
  String? _clientMessageId;
  bool submitting = false;
  StartOutcome? last;

  /// 首页随主壳常驻：读组合 / 发起在途时切走 Host（主壳卸掉）不再通知。
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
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
    // 改了内容 = 新的一次提交（上一次是明确拒绝时）；结果未知时保留键，重试仍是同一次。
    if (last is! StartUnknown) _idempotencyKey = null;
    notifyListeners();
  }

  Future<StartOutcome> _run(Future<StartOutcome> Function(String key) send) async {
    submitting = true;
    notifyListeners();
    final key = _idempotencyKey ??= _newKey('start');
    try {
      final out = await policy.run(const ActionRequest(ActionCategory.dispatch, ActionSource.orkest, lockKey: 'start'), () => send(key));
      last = out;
      if (out is! StartUnknown) {
        if (out is StartRejected) _idempotencyKey = null;
      }
    } on NotConnected catch (e) {
      last = StartBlocked(e.label);
    } on AlreadyInFlight {
      last = const StartBlocked('正在提交');
    } on Object catch (e) {
      last = StartUnknown('不知道 Host 是否收到（$e），点重试不会建第二个');
    } finally {
      submitting = false;
      notifyListeners();
    }
    return last!;
  }

  /// 新建任务（AG-09）。
  Future<StartOutcome> startTask() => _run((key) async {
        final input = <String, Object?>{
          'goal': goal.trim(),
          'comboRef': comboRef,
          'idempotencyKey': key,
          'behavior': behavior,
          'projectId': ?projectId,
          'approvalTier': ?tier,
        };
        final r = await slot.call((api) => api.startTask(input));
        if (r.ok) {
          final room = r.room;
          final first = (r.json['dispatches'] as List?)?.firstOrNull as Map?;
          return Started(room?.json['room_id'] as String? ?? '', r.task?.json['title'] as String? ?? goal.trim(), dispatchId: first?['dispatch_id'] as String?);
        }
        final reason = rejectionText(Rejection(r.json));
        final taskId = r.taskId;
        if (taskId != null) {
          // 任务已建、首派未发出（start-task.ts 第 ③ 步）：找它的主 Room。
          final roomId = await _roomOfTask(taskId);
          if (roomId != null) return StartedWithoutDispatch(roomId, goal.trim(), reason);
        }
        return StartRejected(reason);
      });

  Future<String?> _roomOfTask(String taskId) async {
    try {
      // 取一帧任务列表（首帧即当前值），找该任务的主 Room。
      final rows = await slot.call((api) => api.watchTaskList().first.timeout(const Duration(seconds: 10)));
      return rows.where((t) => t.taskId == taskId).firstOrNull?.roomId;
    } on Object {
      return null;
    }
  }

  /// 新会话（会话面「新会话」，组合含 dsh）。
  Future<StartOutcome> startRoom() => _run((key) async {
        final msgId = _clientMessageId ??= _newKey('msg');
        final out = await slot.call((api) => api.startRoom({
              'body': goal.trim(),
              'mentions': [if (comboRef != null) {'comboRef': comboRef}],
              'clientMessageId': msgId,
              'idempotencyKey': key,
              'approvalTier': ?tier,
              'mode': ?roomMode,
            }));
        switch (out) {
          case Ok(:final value):
            final room = (value.json['room'] as Map).cast<String, Object?>();
            final send = (value.json['send'] as Map).cast<String, Object?>();
            final roomId = room['room_id'] as String;
            final title = room['title'] as String? ?? goal.trim();
            _clientMessageId = null;
            if (send['ok'] == false) return StartedWithoutDispatch(roomId, title, rejectionText(Rejection(send)));
            final first = (send['dispatches'] as List?)?.firstOrNull as Map?;
            return Started(roomId, title, dispatchId: first?['dispatch_id'] as String?);
          case Rejected(:final rejection):
            return StartRejected(rejectionText(rejection));
        }
      });
}
