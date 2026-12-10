// dsh 会话的成员判定（F044 T034，spec FR-016 / IR-004 / Q-029，design §2「dsh 会话」规则 1–3；静默失效 #39 / #19 / #41 ③）。
//
// 逐条移植 web `views/threads/member-ids-core.ts`（读取控制器：代次、`covered`、300 ms 合并）与 `native-model.ts` 的
// `nativeOpenable`，再加 Q-029 的专用工作区排除（web `host-terminal-workspace.ts` 的 `isHostTerminalSession`，移植在
// `web_models/`）。App 里**一切** dsh 会话的列出、打开、激活、订阅与写都先问这里（[MemberGate.openable]）：
//
// - 清单状态 `unknown / loading / ready / failed`，只有 `ready` 时才可能放行；读取中 / 失败一个都不放（不退回列全部）。
// - 每次请求清单时拍下当时目录里的会话 id（`covered`）：清单只对它们有效，之后新出现的会话等下一份清单。
// - 请求按代次编号，晚到的旧回复丢弃；列表变化后 300 ms 合并再取。
// - `coreFacts` 还没读到按未知处理（不放行）；读到且带 `profileDir` 而 `workspace/follow` 基线未到时也不放行；
//   `profileDir` 缺省时不按专用工作区排除（Host 建不了专用工作区，F046 FR-005）。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../web_models/host_terminal_workspace.dart';
import '../web_models/native_model.dart';

/// web `MEMBER_IDS_DEBOUNCE_MS`。
const memberIdsDebounce = Duration(milliseconds: 300);

enum MemberPhase { unknown, loading, ready, failed }

/// `coreFacts` 的读取状态：[known] 为 false = 还没读到（按未知处理）；[profileDir] 为 null 且 [known] = 确实缺省。
class CoreFactsView {
  const CoreFactsView.unknown()
      : known = false,
        profileDir = null;
  const CoreFactsView.known(this.profileDir) : known = true;
  final bool known;
  final String? profileDir;
}

/// 清单读不到（读取失败 / Host 拒绝）。
class MemberFetchFailed implements Exception {
  const MemberFetchFailed(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// 定时器工厂（测试换成手动推进的替身）。
typedef GateTimer = Timer Function(Duration d, void Function() fn);

Timer _realTimer(Duration d, void Function() fn) => Timer(d, fn);

class MemberGate extends ChangeNotifier {
  MemberGate({required this.fetch, required this.currentIds, GateTimer? timer}) : _timer = timer ?? _realTimer;

  /// `orkestProjection.memberSessionIds`；失败抛 [MemberFetchFailed]（或任意异常，按其文本记原因）。
  final Future<List<String>> Function() fetch;

  /// 当前 dsh 会话目录里的 id（`session/list` 的 `ids`）。
  final Iterable<String> Function() currentIds;
  final GateTimer _timer;

  // ---- 判定的输入（由会话模块随流更新） ----

  /// `SessionListState` JSON（`{ids, byId, phase}`）；null = 目录还没到。
  Map<String, Object?>? list;

  /// `WorkspaceSnapshot` JSON；null = `workspace/follow` 基线未到。
  Map<String, Object?>? workspaces;

  CoreFactsView facts = const CoreFactsView.unknown();

  // ---- 清单状态 ----

  MemberPhase _phase = MemberPhase.unknown;
  Set<String> _ids = const {};
  Set<String> _covered = const {};
  String? _failure;
  int _generation = 0;
  Timer? _debounce;
  Future<void>? _latest;
  bool _disposed = false;

  MemberPhase get phase => _phase;
  int get generation => _generation;

  /// 最近一次清单请求时拍下的会话集合。
  Set<String> get covered => _covered;

  /// 列表变化（新的 `session/list` 结果、目录里出现新会话）：第一次立即取清单，之后 300 ms 合并再取。
  void listChanged() {
    if (_disposed) return;
    if (_phase == MemberPhase.unknown && _latest == null) {
      unawaited(load());
      return;
    }
    _debounce?.cancel();
    _debounce = _timer(memberIdsDebounce, () {
      _debounce = null;
      unawaited(load());
    });
  }

  /// 立即取一次清单（代次 +1、拍下 `covered`）；更早发出、还没回来的回复作废。
  Future<void> load() {
    if (_disposed) return Future.value();
    _debounce?.cancel();
    _debounce = null;
    final mine = ++_generation;
    final covered = currentIds().toSet();
    if (_phase != MemberPhase.ready) {
      _phase = MemberPhase.loading;
      notifyListeners();
    }
    final f = _run(mine, covered);
    _latest = f;
    return f;
  }

  Future<void> _run(int mine, Set<String> covered) async {
    try {
      final ids = await fetch();
      if (_disposed || mine != _generation) return;
      _ids = ids.toSet();
      _covered = covered;
      _failure = null;
      _phase = MemberPhase.ready;
    } on Object catch (e) {
      if (_disposed || mine != _generation) return;
      final text = e is MemberFetchFailed ? e.reason : e.toString();
      _failure = text.isEmpty ? '读取失败' : text;
      _phase = MemberPhase.failed;
    }
    notifyListeners();
  }

  /// 用最新清单重判（打开对话前、外屏发送前，design §2）：立即重取一次，等到最新一代回来再判。
  Future<bool> recheck(String id) async {
    await load();
    // 等待期间可能又有更新的一代（列表变化）：以最新一代为准。
    while (true) {
      final latest = _latest;
      if (latest == null) break;
      await latest;
      if (identical(latest, _latest)) break;
    }
    return openable(id);
  }

  /// 停用（会话面与外屏都不可见）：清空状态，在途的回复作废。
  void reset() {
    _debounce?.cancel();
    _debounce = null;
    _generation++;
    _latest = null;
    _phase = MemberPhase.unknown;
    _ids = const {};
    _covered = const {};
    _failure = null;
    list = null;
    workspaces = null;
    facts = const CoreFactsView.unknown();
    notifyListeners();
  }

  /// 给 web 纯函数（`nativeRowsOf` / `threadRailModel` / `nativeNoticeOf`）的清单：只有清单就绪、`coreFacts` 已读到、
  /// （带 `profileDir` 时）工作区基线已到才是 ready，否则一律未知（读取失败带原因）。
  MemberIds get effective {
    if (_phase == MemberPhase.failed) return MemberIdsUnknown(reason: _failure);
    if (_phase != MemberPhase.ready || !facts.known) return const MemberIdsUnknown();
    if (facts.profileDir != null && workspaces == null) return const MemberIdsUnknown();
    return MemberIdsReady(_ids, covered: _covered);
  }

  Map<String, Object?>? _summary(String id) {
    final l = list;
    if (l == null || !(l['ids'] as List).contains(id)) return null;
    return (l['byId'] as Map<String, Object?>)[id] as Map<String, Object?>?;
  }

  /// 该 dsh 会话可列出 / 打开 / 激活 / 写：清单 ready ∧ 在目录里 ∧ id ∈ covered ∧ 不是子代理 ∧ 不在成员清单 ∧ 不在专用工作区。
  bool openable(String id) {
    final s = _summary(id);
    if (s == null) return false;
    if (!nativeOpenable(id, effective, s['origin'] as String?)) return false;
    return !isHostTerminalSession(id, workspaces, list, facts.profileDir);
  }

  /// [ids] 里通过判定的。
  List<String> filter(Iterable<String> ids) => [for (final id in ids) if (openable(id)) id];

  /// 判定**确定地**排除了它（清单就绪且是成员 / 子代理 / 专用工作区会话）：对话中出现即关闭对话页。
  /// 清单未知、读取中不算（那时只是暂不能写）。
  bool excluded(String id) {
    if (effective is! MemberIdsReady) return false;
    final s = _summary(id);
    if (s == null) return false;
    return _ids.contains(id) || s['origin'] == 'subagent' || isHostTerminalSession(id, workspaces, list, facts.profileDir);
  }

  /// 不放行时给用户看的原因（null = 放行）。
  String? refusal(String id) {
    if (openable(id)) return null;
    final m = effective;
    if (m is MemberIdsUnknown) return m.reason == null ? NativeCopy.filterLoading : '${NativeCopy.filterUnknown}（${m.reason}）';
    final s = _summary(id);
    if (s == null) return '会话列表里没有这个 dsh 会话';
    if (_ids.contains(id)) return NativeCopy.memberRefused;
    if (s['origin'] == 'subagent') return '这是子代理的会话，不能在这里打开';
    if (!_covered.contains(id)) return '这个会话刚出现，成员清单还没覆盖它，请稍后再试';
    return '这是主机终端登录用的会话，不能在这里打开';
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    super.dispose();
  }
}
