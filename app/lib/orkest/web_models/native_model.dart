// 移植自 Orkest `packages/core-ui/src/client/views/threads/native-model.ts`（Orkest commit 50607004；F011 FR-002 / FR-012，
// F038 FR-006，F046 FR-006）。
//
// 会话面 dsh 会话的纯模型：哪些 dsh 会话可以列出与打开、行文案。成员判定以 Core 的成员会话清单为准（`memberSessionIds`），
// 另排除子代理会话（`origin = subagent`）；清单读不到时一律不列、不打开（静默失效 #39：打开成员会话会让 dsh 自带恢复抢走写句柄）。
// 输入是上游 `SessionListState`（`{ids, byId, phase}`）与 `WorkspaceSnapshot`（`{items, archivedSessionIds, pinnedSessionIds?}`）
// 的 JSON。
// 必须与 test/orkest/fixtures/web/{native-model,host-terminal-workspace,thread-rail}.json 同步（lockstep）。
import 'host_terminal_workspace.dart';
import 'js_compat.dart';

/// web `NATIVE_COPY`。
abstract final class NativeCopy {
  static const filterUnknown = '读不到成员会话清单，暂不显示 dsh 会话';
  static const filterLoading = '正在读取成员会话清单，dsh 会话稍后显示…';
  static const servicesMissing = 'dsh 会话服务未就绪，暂时无法列出 dsh 会话';
  static const empty = '这一类下还没有会话。';
  static const openInDsh = '在 dsh 会话页打开';
  static const memberRefused = '这是 Orkest 成员的会话，请在任务的会话里查看，不能在这里打开';
  static const archiveActive = '这个 dsh 会话正在运行：要先停止它再归档吗？';
}

/// 成员会话清单：[MemberIdsUnknown] = 还没读到或读取失败（此时不列任何 dsh 会话）。
sealed class MemberIds {
  const MemberIds();

  /// 夹具 / 网关的 JSON 写法：`{state: 'unknown', reason?}` 或 `{state: 'ready', ids: [...], covered?: [...]}`。
  factory MemberIds.fromJson(Map<String, Object?> json) => json['state'] == 'ready'
      ? MemberIdsReady((json['ids'] as List).cast<String>().toSet(), covered: (json['covered'] as List?)?.cast<String>().toSet())
      : MemberIdsUnknown(reason: json['reason'] as String?);
}

/// 还没读到（[reason] 为 null）或读取失败（带原因）。
final class MemberIdsUnknown extends MemberIds {
  const MemberIdsUnknown({this.reason});
  final String? reason;
}

/// 清单就绪。[covered] = 请求清单那一刻 dsh 目录里已有的会话 id：清单只对它们有效，之后新出现的目录项在下一份清单回来前
/// 不列、不可打开；null 按全覆盖处理。
final class MemberIdsReady extends MemberIds {
  const MemberIdsReady(this.ids, {this.covered});
  final Set<String> ids;
  final Set<String>? covered;
}

/// web `nativeOpenable(id, member, origin)`：能否在会话面列出 / 打开该会话（[origin] 为 `subagent` 或 null）。
bool nativeOpenable(String id, MemberIds member, String? origin) {
  if (member is! MemberIdsReady) return false;
  final covered = member.covered;
  if (covered != null && !covered.contains(id)) return false;
  return origin != 'subagent' && !member.ids.contains(id);
}

class NativeRow {
  const NativeRow({required this.id, required this.title, required this.subtitle, required this.updatedAt, required this.running, required this.archived, required this.pinned});
  final String id;
  final String title;

  /// 副行：`dsh · <工作目录末段>`（没有工作目录时 `dsh`）。
  final String subtitle;

  /// 毫秒时间戳（原样取自会话摘要）。
  final num updatedAt;
  final bool running;
  final bool archived;
  final bool pinned;

  Map<String, Object?> toJson() => {'id': id, 'title': title, 'subtitle': subtitle, 'updatedAt': updatedAt, 'running': running, 'archived': archived, 'pinned': pinned};
}

final _trailingSeps = RegExp(r'[\\/]+$');
final _seps = RegExp(r'[\\/]');

String? _lastSegment(String? p) {
  if (p == null || p.isEmpty) return null;
  final parts = p.replaceFirst(_trailingSeps, '').split(_seps);
  final last = parts.last;
  return last.isEmpty ? null : last;
}

/// web `nativeRowsOf(list, workspaces, member, opts)`：只取目录 `ids` 里可打开的；[archived] 为 true 时把已归档的加回（行带标记），
/// 缺省不含；空白会话只在它是 [selectedId] 时列出；[query] 按标题包含（不区分大小写、去首尾空白）；[profileDir] 给出时专用工作区的
/// 会话一律不列。按最近更新降序，同值按 id（`localeCompare`）。[list] 为 null（目录还没到）或清单未就绪时为空。
List<NativeRow> nativeRowsOf(
  Map<String, Object?>? list,
  Map<String, Object?>? workspaces,
  MemberIds member, {
  required bool archived,
  String? selectedId,
  String? query,
  String? profileDir,
}) {
  if (list == null || member is! MemberIdsReady) return const [];
  final archivedIds = ((workspaces?['archivedSessionIds'] as List?) ?? const []).toSet();
  final pinnedIds = ((workspaces?['pinnedSessionIds'] as List?) ?? const []).toSet();
  final q = query?.trim().toLowerCase() ?? '';
  final byId = list['byId'] as Map<String, Object?>;
  final rows = <NativeRow>[];
  for (final id in (list['ids'] as List).cast<String>()) {
    final s = byId[id] as Map<String, Object?>?;
    if (s == null || !nativeOpenable(id, member, s['origin'] as String?)) continue;
    if (isHostTerminalSession(id, workspaces, list, profileDir)) continue;
    final isArchived = archivedIds.contains(id);
    if (isArchived && !archived) continue;
    if (s['blank'] == true && id != selectedId) continue;
    final title = s['displayTitle'] as String;
    if (q.isNotEmpty && !title.toLowerCase().contains(q)) continue;
    final dir = _lastSegment(s['cwd'] as String?);
    rows.add(NativeRow(
      id: id,
      title: title,
      subtitle: dir == null ? 'dsh' : 'dsh · $dir',
      updatedAt: s['updatedAt'] as num,
      running: s['running'] == true,
      archived: isArchived,
      pinned: pinnedIds.contains(id),
    ));
  }
  return stableSorted(rows, (a, b) {
    final d = b.updatedAt - a.updatedAt;
    return d != 0 ? d.sign.toInt() : jsLocaleCompare(a.id, b.id);
  });
}

class NativeSearchRow {
  const NativeSearchRow({required this.id, required this.title, required this.lastActivityAt});
  final String id;
  final String title;

  /// ISO 时刻（`new Date(updatedAt).toISOString()`）。
  final String lastActivityAt;

  Map<String, Object?> toJson() => {'id': id, 'title': title, 'lastActivityAt': lastActivityAt};
}

/// web `nativeSearchRowsOf`：全局搜索的原生会话行，与会话面「独立」默认视图同一判定（不含已归档 / 空白）。
List<NativeSearchRow> nativeSearchRowsOf(Map<String, Object?>? list, Map<String, Object?>? workspaces, MemberIds member, {String? profileDir}) => [
      for (final r in nativeRowsOf(list, workspaces, member, archived: false, profileDir: profileDir))
        NativeSearchRow(id: r.id, title: r.title, lastActivityAt: jsIsoString(r.updatedAt)),
    ];
