// 写操作的唯一出口（F044 T013，spec NFR-003，design §2 接缝 ④）。
//
// 每个写操作带「动作类别 × 来源」，按下表判是否放行——不按 Orkest 方法名写分支，以后手机工具的审批只加类别与来源；
// **表外的写一律拒发**（fail closed）。另外两道闸：连接不在 live 时一律不发（写按钮置灰并写原因）；同一条审批 / 提问一次
// 只允许一个在途请求（按 (executionId, requestId) 加锁，design §5「写操作」）。
// 发出前的生物识别 / 锁屏凭据确认已于 2026-12-06 去掉（用户裁决：与 dsh-go 一致，手机锁屏即可）。
import 'dart:async';

import '../state/connection_machine.dart';

enum ActionSource { orkest, dshSession }

enum ActionCategory {
  /// 允许本次（Orkest「允许本次」/ dsh `allowed-once`）。
  allowOnce,

  /// 拒绝。
  deny,

  /// 记住此规则 / 本次派工总是允许（dsh 0.2.1 没有「总是允许」，T002 S8）。
  rememberOrAlways,

  /// 允许并切到自动档。
  upgradeToAuto,

  /// 批量允许（answerApprovalsBatch）。
  batchAllow,

  /// 作答 / 跳过（answerInput、dsh 提问应答）。
  answer,

  /// 推荐采纳 / 拒绝、失败「知道了」、取消待交付（coordinator.confirm / reject、acknowledgeFailure、cancelPendingStart）。
  recommendation,

  /// 发消息（orkestDispatch.send / dsh session/prompt）。
  sendMessage,

  /// 停止运行中的一轮（dsh session/cancel；Orkest `orkestDispatch.stop` / `cancelPendingStart`，外屏卡片左滑「停止」）。
  stop,

  /// 派工与新会话（startTask / startRoom；主屏与外屏新建同一类）。
  dispatch,

  /// 行菜单（置顶 / 重命名 / 归档 / 恢复；dsh pin / archive）。
  rowMenu,
}

/// 一条写操作的描述。
class ActionRequest {
  const ActionRequest(this.category, this.source, {this.lockKey});
  final ActionCategory category;
  final ActionSource source;

  /// 同一条审批 / 提问的锁（`executionId/requestId`）；null = 不加锁。
  final String? lockKey;
}

/// 放行表：表外（false）一律拒发。
bool isAllowedAction(ActionRequest r) => switch ((r.category, r.source)) {
      (ActionCategory.allowOnce, _) ||
      (ActionCategory.deny, _) ||
      (ActionCategory.rememberOrAlways, ActionSource.orkest) ||
      (ActionCategory.upgradeToAuto, ActionSource.orkest) ||
      (ActionCategory.batchAllow, ActionSource.orkest) ||
      (ActionCategory.answer, _) ||
      (ActionCategory.recommendation, ActionSource.orkest) ||
      (ActionCategory.sendMessage, _) ||
      (ActionCategory.stop, _) ||
      (ActionCategory.dispatch, ActionSource.orkest) ||
      (ActionCategory.rowMenu, _) =>
        true,
      _ => false,
    };

/// 写操作被挡下的原因。
sealed class ActionBlocked implements Exception {
  const ActionBlocked();
}

/// 连接不在 live：写按钮本该置灰，[label] 是给用户看的原因（AG-03「离线，连上后再试」等）。
final class NotConnected extends ActionBlocked {
  const NotConnected(this.label);
  final String label;
}

/// 同一条已有在途请求。
final class AlreadyInFlight extends ActionBlocked {
  const AlreadyInFlight();
}

/// 表外动作：拒发。
final class NotAllowed extends ActionBlocked {
  const NotAllowed();
}

/// 连接状态 → 写按钮置灰时写的原因（交互稿 LOCKED）。
String? writeBlockedLabel(ConnState s) => switch (s) {
      Live() => null,
      Connecting() => '连接中，请稍候',
      Snapshot() || Offline() => '离线，连上后再试',
      CoreUnreadyState() => 'Orkest 核心未就绪',
      ReadOnly() => '只读：请升级 App',
      RepairNeeded() => '需重新登录',
      NoOrkest() => '这台 Host 没有 Orkest',
    };

class ActionPolicy {
  ActionPolicy({required this.state});

  /// 当前连接状态（取当前 Host 槽）。
  final ConnState Function() state;

  final Set<String> _inFlight = {};

  bool isInFlight(String lockKey) => _inFlight.contains(lockKey);

  /// 过闸后执行 [send]；挡下抛 [ActionBlocked]（此时一个请求都没发出）。
  Future<T> run<T>(ActionRequest r, Future<T> Function() send) async {
    if (!isAllowedAction(r)) throw const NotAllowed();
    final blocked = writeBlockedLabel(state());
    if (blocked != null) throw NotConnected(blocked);
    final key = r.lockKey;
    if (key != null && _inFlight.contains(key)) throw const AlreadyInFlight();
    if (key != null) _inFlight.add(key);
    try {
      return await send();
    } finally {
      if (key != null) _inFlight.remove(key);
    }
  }
}
