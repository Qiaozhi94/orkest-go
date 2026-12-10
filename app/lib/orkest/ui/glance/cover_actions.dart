// 外屏卡片上的写操作（F044 FR-019 / AC-025，定稿交互稿 AG-20 / AG-21 第五版左滑）：都经 `action_policy` 与连接状态闸。
//
// - 停止（进行中 / 刚发出 / 等你 / 无法确认）：Orkest 会话读一次 Room（`watchRoom` 首帧），`pending_start` 的派工经
//   `orkestDispatch.cancelPendingStart` 取消，`submitted` 的经 `orkestDispatch.stop` 停止（Core 一并作废它挂着的审批与提问）；
//   dsh 会话经 DshCardModel 的 `session/cancel`。外屏刚派出的那次派工直接取消（[GlanceCard.startedDispatchId]）。
//   App 同步的契约快照（test/fixtures/atelier，取自 Orkest tests/fixtures/mobile-contract）还没有 `orkestDispatch.stop` 的参数
//   形状：这时不发（发了会被参数校验当成契约不符、整条连接转只读），写明原因——快照补上后自动可用（T048 交付说明的缺口）。
// - 归档（已完成 / 出错 / 已停止）：任务经 `previewWindDown` 取指纹再 `archiveTask`，独立会话 `archiveRoom`，dsh 会话 `archive`。
//   撤销窗口由调用方管（4 s 后才调这里）；外屏不做归档视图与恢复（在内屏）。
import '../../api/orkest_api.dart';
import '../../dsh_sessions/dsh_cards.dart';
import '../../security/action_policy.dart';
import '../../state/host_registry.dart';
import '../../state/inbox.dart' show rejectionText;
import '../../state/row_writes.dart' show newIdempotencyKey;
import 'glance_deck.dart';

/// 一次外屏写操作的结局（给底部提示条）。
class CoverActionResult {
  const CoverActionResult(this.ok, this.text);
  final bool ok;
  final String text;
}

/// 契约快照里没有 `orkestDispatch.stop` 时的说明。
const stopUnsupportedText = '这一轮还在跑：App 的契约快照还没有「停止」（orkestDispatch.stop），请在桌面停止';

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
        return const CoverActionResult(true, '已停止');
      });
    }
    return _guard(ActionCategory.stop, ActionSource.orkest, 'stop/${c.id}', () async {
      final started = c.startedDispatchId;
      if (started != null && c.tone == GlanceTone.start) {
        final out = await slot.call((api) => api.cancelPendingStart(started));
        if (out is Ok) return const CoverActionResult(true, '已停止，这次派工已取消');
        // 已经交付出去了：按正在跑的一轮停。
      }
      final view = await slot.call((api) => api.watchRoom(c.id).first.timeout(const Duration(seconds: 10)));
      final live = [
        for (final d in view.dispatches)
          if (d.json['state'] == 'pending_start' || d.json['state'] == 'submitted') d.json,
      ];
      if (live.isEmpty) return const CoverActionResult(true, '已停止（没有在跑的派工）');
      final canStop = slot.api?.supports('orkestDispatch', 'stop') ?? false;
      String? refused;
      var stopped = 0;
      var unsupported = false;
      for (final d in live) {
        final id = d['dispatch_id'] as String;
        final Outcome<Dispatch> out;
        if (d['state'] == 'pending_start') {
          out = await slot.call((api) => api.cancelPendingStart(id));
        } else if (canStop) {
          out = await slot.call((api) => api.stop(id));
        } else {
          unsupported = true;
          continue;
        }
        switch (out) {
          case Ok():
            stopped++;
          case Rejected(:final rejection):
            refused ??= rejectionText(rejection);
        }
      }
      if (unsupported) return const CoverActionResult(false, stopUnsupportedText);
      if (refused != null && stopped == 0) return CoverActionResult(false, '没有停止：$refused');
      return const CoverActionResult(true, '已停止（Host 已确认）');
    });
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
