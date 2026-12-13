// 外屏卡片上的写操作（F044 FR-019 / AC-025，定稿交互稿 AG-20 / AG-21 第五版左滑）：都经 `action_policy` 与连接状态闸。
//
// - 停止（进行中 / 刚发出 / 等你 / 无法确认）：Orkest 会话读一次 Room（`watchRoom` 首帧），`pending_start` 的派工经
//   `orkestDispatch.cancelPendingStart` 取消，交付中的派工按原 ID 等待，`submitted` 的经 `orkestDispatch.stop` 停止；
//   dsh 会话经 DshCardModel 的 `session/cancel`。外屏刚派出的那次派工直接取消（[GlanceCard.startedDispatchId]）。
// - 归档（已完成 / 出错 / 已停止）：任务经 `previewWindDown` 取指纹再 `archiveTask`，独立会话 `archiveRoom`，dsh 会话 `archive`。
//   撤销窗口由调用方管（4 s 后才调这里）；外屏不做归档视图与恢复（在内屏）。
import '../../api/orkest_api.dart';
import '../../api/remote_channel.dart' show MethodMissing;
import '../../dsh_sessions/dsh_cards.dart';
import '../../security/action_policy.dart';
import '../../state/host_registry.dart';
import '../../state/inbox.dart' show rejectionText;
import '../../state/row_writes.dart' show newIdempotencyKey;
import 'glance_deck.dart';

/// 一次外屏写操作的结局（给底部提示条）。
class CoverActionResult {
  const CoverActionResult(this.ok, this.text, {this.stopped = false});
  final bool ok;
  final String text;
  final bool stopped;
}

const stopUnsupportedText = '当前版本不支持停止已派出的轮次，请在桌面处理';

class CoverActions {
  CoverActions(this.slot, this.policy, this.dsh);
  final HostSlot slot;
  final ActionPolicy policy;

  /// dsh 会话的写操作只经外屏的 dsh 卡片模型（ui/glance 不直接碰 dsh 会话模块）。
  final DshCardModel dsh;

  Future<CoverActionResult> _guard(ActionCategory category, ActionSource source, String lockKey, Future<CoverActionResult> Function() f) async {
    try {
      return await policy.run(ActionRequest(category, source, lockKey: lockKey), f);
    } on NotConnected catch (e) {
      return CoverActionResult(false, e.label);
    } on NotLive catch (e) {
      return CoverActionResult(false, writeBlockedLabel(e.state) ?? 'Host 连接已变化，请重试');
    } on AlreadyInFlight {
      return const CoverActionResult(false, '正在处理');
    } on Object catch (e) {
      return CoverActionResult(false, '不知道 Host 是否收到（$e）');
    }
  }

  /// 停止这一轮。
  Future<CoverActionResult> stop(GlanceCard c) {
    if (c.isDsh) {
      return _guard(ActionCategory.stop, ActionSource.dshSession, 'dsh-cancel/${c.id}', () async {
        await dsh.cancel(c.id);
        return const CoverActionResult(true, '已停止', stopped: true);
      });
    }
    return _guard(ActionCategory.stop, ActionSource.orkest, 'stop/${c.id}', () async {
      final operation = slot.liveOperation();
      final started = c.startedDispatchId;
      if (started != null && c.tone == GlanceTone.start) {
        return _stopDispatch(operation, c.id, started, cancelPending: true);
      }
      final view = await operation.firstFrame((api) => api.watchRoom(c.id), const Duration(seconds: 10));
      if (view == null) return const CoverActionResult(false, '尚未读到派工，可重试');
      final live = view.dispatches.where((d) => _isLive(d.state));
      if (live.isEmpty) return const CoverActionResult(false, '没有在跑的派工');
      final results = await Future.wait([
        for (final d in live) _stopDispatch(operation, c.id, d.dispatchId, cancelPending: d.state == 'pending_start'),
      ]);
      final text = results.length == 1 ? results.single.text : [for (final (i, item) in results.indexed) '第 ${i + 1} 项：${item.text}'].join('；');
      return CoverActionResult(results.every((r) => r.ok), text, stopped: results.every((r) => r.stopped));
    });
  }

  static bool _isLive(String state) => state == 'pending_start' || state == 'submitted';

  Future<CoverActionResult> _stopDispatch(LiveHostOperation operation, String roomId, String id, {required bool cancelPending}) async {
    Future<({String state, bool stopped})?> observe({required bool Function(String) matches}) {
      return operation.firstFrame(
        (api) => api.watchRoom(roomId).expand<({String state, bool stopped})>((view) {
          final dispatch = view.dispatches.where((d) => d.dispatchId == id).firstOrNull;
          if (dispatch == null || !matches(dispatch.state)) return const [];
          ExecutionRef? latest;
          for (final execution in view.executions) {
            if (execution.dispatchId == id && (latest == null || execution.sequence > latest.sequence)) latest = execution;
          }
          return [(state: dispatch.state, stopped: latest?.observedState == 'stopped')];
        }),
        const Duration(seconds: 8),
      );
    }

    CoverActionResult terminal(String state, {bool stopped = false}) {
      if (state == 'cancelled') return const CoverActionResult(true, '这次派工已取消', stopped: true);
      if (stopped) return const CoverActionResult(true, '已停止', stopped: true);
      return const CoverActionResult(true, '派工已结束');
    }

    const unconfirmed = CoverActionResult(false, '停止处理中，尚未确认，可重试');
    if (cancelPending) {
      final cancelled = await operation.call((api) => api.cancelPendingStart(id));
      if (cancelled case Rejected(:final rejection)) return CoverActionResult(false, '没有停止：${rejectionText(rejection)}');
      final state = (cancelled as Ok<Dispatch>).value.state;
      if (state != 'submitted') {
        if (state == 'cancelled') return terminal(state);
        final next = await observe(matches: state == 'pending_start' ? (state) => state != 'pending_start' : (state) => !_isLive(state));
        if (next == null) return _isLive(state) ? unconfirmed : terminal(state);
        if (next.state != 'submitted') return terminal(next.state, stopped: next.stopped);
      }
    }
    final result = await operation.call((api) async {
      if (!api.supports('orkestDispatch', 'stop')) return null;
      try {
        return await api.stop(id);
      } on MethodMissing {
        return null;
      }
    });
    if (result == null) return const CoverActionResult(false, stopUnsupportedText);
    if (result case Rejected(:final rejection)) return CoverActionResult(false, '没有停止：${rejectionText(rejection)}');
    final state = (result as Ok<Dispatch>).value.state;
    if (state == 'cancelled') return terminal(state);
    final next = await observe(matches: (state) => !_isLive(state));
    if (next != null) return terminal(next.state, stopped: next.stopped);
    return _isLive(state) ? unconfirmed : terminal(state);
  }

  /// 归档（撤销窗口过后才调用）。
  Future<CoverActionResult> archive(GlanceCard c) {
    if (c.isDsh) {
      return _guard(ActionCategory.rowMenu, ActionSource.dshSession, 'native/${c.id}', () async {
        await dsh.archive(c.id);
        return const CoverActionResult(true, '已归档');
      });
    }
    final taskId = c.taskId;
    if (taskId != null) {
      return _guard(ActionCategory.rowMenu, ActionSource.orkest, 'task/$taskId', () async {
        final preview = await slot.call((api) => api.previewWindDown({'taskId': taskId}, 'archive'));
        switch (preview) {
          case Rejected(:final rejection):
            return CoverActionResult(false, '没有归档：${rejectionText(rejection)}');
          case Ok(:final value):
            final out = await slot.call((api) => api.archiveTask(taskId: taskId, fingerprint: value.fingerprint, idempotencyKey: newIdempotencyKey()));
            return switch (out) {
              Ok() => const CoverActionResult(true, '已归档'),
              Rejected(:final rejection) => CoverActionResult(false, '没有归档：${rejectionText(rejection)}'),
            };
        }
      });
    }
    return _guard(ActionCategory.rowMenu, ActionSource.orkest, 'room/${c.id}', () async {
      final out = await slot.call((api) => api.archiveRoom(c.id));
      return switch (out) {
        Ok() => const CoverActionResult(true, '已归档'),
        Rejected(:final rejection) => CoverActionResult(false, '没有归档：${rejectionText(rejection)}'),
      };
    });
  }
}
