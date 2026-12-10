// dsh-go 自带功能的会话来源闸（F044 T058，spec FR-016 / FR-020 / AC-028，design §2「dsh-go 自带的会话功能」；静默失效 #39 / #19）。
//
// 连着装了 Orkest 的 Host 时，dsh-go 自己的对话列表、搜索、备份与恢复、分享与回放、@ 提及只列出、只打开成员判定通过的会话
// （[MemberGate.openable]）：Orkest 成员会话被 dsh-go 打开会触发 dsh 自带恢复、抢走成员的写句柄，成员续派换新会话、丢上下文。
// 判定未就绪时一个都不列、不打开（不退回全部）。
//
// - 本机、没连远程 Host、关掉 Orkest 增补、Host 明确没有 Orkest（[NoOrkest]）：全部放行（原版 dsh-go）。
// - Host 有 Orkest（这次读到过 `coreFacts`，或以前探测通过过）：按该 Host 槽的 [MemberGate]；本闸存在期间持有该槽
//   [DshSessionHub] 的租约（目录与工作区订阅不激活会话）。
// - 其余（服务还在准备、还在探测）：未定——不列、不打开，定下来后各来源自动重算。
//
// 补丁点（ATELIER_PATCHES 补丁 13）：`state/sessions_state.dart`（列表、归档、全部会话）、`state/chat_state.dart`（打开）、
// `state/mention_state.dart`（@ 提及，过滤层在 `dsh_sessions/mention_filter.dart`）、`ui/remote/session_backup_page.dart`
// （备份导出与恢复）。合并上游时若出现新的会话入口，同样接到这里。
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/connection_state.dart';
import '../dsh_sessions/dsh_session_hub.dart';
import '../dsh_sessions/member_gate.dart';
import '../web_models/native_model.dart' show MemberIdsReady;
import '../features.dart';
import '../state/connection_machine.dart';
import '../state/current_host.dart';
import 'boot.dart';

/// 某个 dsh 会话此刻能否被 dsh-go 列出 / 打开。
enum DshSessionAccess {
  /// 放行。
  allowed,

  /// 确定不放行（成员 / 子代理 / 专用工作区会话，或成员清单读取失败）。
  denied,

  /// 还没定（判定未就绪、会话还没被清单覆盖）：暂不列、不打开，定下来后重算。
  pending,
}

abstract class DshSessionVisibility {
  const DshSessionVisibility();

  DshSessionAccess of(String sessionId);

  bool allows(String sessionId) => of(sessionId) == DshSessionAccess.allowed;

  /// 备份恢复到这台 Host（`ui/remote/session_backup_page.dart`）：本地备份可能来自别的 Host、id 不在这台的目录里，
  /// 所以不按「可打开」判，只防覆盖这台 Host 的成员 / 子代理 / 专用工作区会话——清单就绪且该 id 不是它们才放行。
  bool mayRestore(String sessionId);

  /// [items] 里放行的，顺序不变。
  List<T> where<T>(Iterable<T> items, String Function(T) idOf) => [
    for (final item in items)
      if (allows(idOf(item))) item,
  ];
}

/// 原版 dsh-go：全部放行。
final class AllDshSessions extends DshSessionVisibility {
  const AllDshSessions();
  @override
  DshSessionAccess of(String sessionId) => DshSessionAccess.allowed;
  @override
  bool mayRestore(String sessionId) => true;
}

/// 还不知道当前 Host 有没有 Orkest：一律未定。
final class PendingDshSessions extends DshSessionVisibility {
  const PendingDshSessions();
  @override
  DshSessionAccess of(String sessionId) => DshSessionAccess.pending;
  @override
  bool mayRestore(String sessionId) => false;
}

/// Orkest Host：按成员判定。每次判定输入变化换一个实例（各来源据此重算）。
final class GatedDshSessions extends DshSessionVisibility {
  GatedDshSessions(this.gate);
  final MemberGate gate;

  @override
  DshSessionAccess of(String sessionId) {
    if (gate.openable(sessionId)) return DshSessionAccess.allowed;
    if (gate.excluded(sessionId)) return DshSessionAccess.denied;
    // 清单读取失败：确定不放行（用户在 Orkest 会话面看得到原因）。
    if (gate.phase == MemberPhase.failed) return DshSessionAccess.denied;
    return DshSessionAccess.pending;
  }

  @override
  bool mayRestore(String sessionId) {
    final m = gate.effective;
    return m is MemberIdsReady && !m.ids.contains(sessionId) && !gate.excluded(sessionId);
  }
}

final dshSessionVisibilityProvider = NotifierProvider<DshSessionVisibilityController, DshSessionVisibility>(
  DshSessionVisibilityController.new,
);

class DshSessionVisibilityController extends Notifier<DshSessionVisibility> {
  CurrentHost? _current;
  DshSessionHub? _hub;
  void Function()? _release;
  bool _building = false;

  @override
  DshSessionVisibility build() {
    if (!OrkestFeatures.orkestAdditions) return const AllDshSessions();
    if (orkestHostOf(ref.watch(activeConnectionProvider).value) == null) return const AllDshSessions();
    final CurrentHost current;
    try {
      current = ref.watch(currentHostProvider);
    } on Object {
      // 服务还在准备（生产 boot 未完成）：准备好后 currentHostProvider 变化即重建。
      return const PendingDshSessions();
    }
    _building = true;
    _current = current;
    current.addListener(_changed);
    ref.onDispose(() {
      current.removeListener(_changed);
      _setHub(null);
      _current = null;
    });
    try {
      return _derive();
    } finally {
      _building = false;
    }
  }

  DshSessionVisibility _derive() {
    final current = _current;
    final slot = current?.slot;
    if (current == null || slot == null) {
      _setHub(null);
      return const PendingDshSessions();
    }
    if (current.state is NoOrkest) {
      _setHub(null);
      return const AllDshSessions();
    }
    if (!current.hasOrkest) {
      _setHub(null);
      return const PendingDshSessions();
    }
    _setHub(DshSessionHub.of(slot));
    return GatedDshSessions(_hub!.gate);
  }

  void _setHub(DshSessionHub? hub) {
    if (identical(hub, _hub)) return;
    _hub?.gate.removeListener(_changed);
    _release?.call();
    _hub = hub;
    _release = hub?.show();
    hub?.gate.addListener(_changed);
  }

  void _changed() {
    if (_building || !ref.mounted || _current == null) return;
    state = _derive();
  }
}

