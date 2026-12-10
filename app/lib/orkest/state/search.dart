// 本机搜索（F044 T033，spec FR-004「搜索」，design §2）：移植自 Orkest `packages/core-ui/src/client/views/command-search-model.ts`
// 的 `searchAll`（Orkest commit 50607004）——只在已推送的任务、会话与通过判定的 dsh 会话列表上检索，不调用任何 Host 接口
// （不用 dsh 的会话搜索：它会把成员会话也搜出来）。任务按编号 / 标题 / 完整目标，会话与 dsh 会话按标题；编号命中 → 标题 →
// 目标，同级按最近活动倒序；最多 50 条；不含已归档。片段（`snippetOf`）与数据源状态行不移植（手机结果行只列标题与副行）。
import '../web_models/js_compat.dart';
import '../web_models/native_model.dart';

enum SearchKind { task, room, native }

enum SearchMatch { key, title, goal }

class SearchResult {
  const SearchResult({required this.kind, required this.id, required this.title, required this.matched, required this.at, this.subtitle, this.taskId, this.key, this.roomId});
  final SearchKind kind;
  final String id;
  final String title;
  final SearchMatch matched;
  final String at;
  final String? subtitle;

  /// 会话结果所属任务（独立会话 / dsh 会话没有）。
  final String? taskId;

  /// 任务编号（有才带）。
  final String? key;

  /// 任务结果的主 Room（没有则不可打开；web 的 TaskListRow.roomId）。
  final String? roomId;
}

/// web `SEARCH_LIMIT`。
const searchLimit = 50;

bool _has(String text, String q) => text.toLowerCase().contains(q);

bool _keyHit(String? key, String q) => key != null && (key.toLowerCase() == q || (q.contains('-') && key.toLowerCase().startsWith(q)));

/// web `searchAll`：[tasks] 是 `TaskListRow` JSON，[rooms] 是 `RoomListRow` JSON，[native] 是通过判定的 dsh 会话（调用方先经
/// 成员清单判定，静默失效 #39）。空查询返回空。
List<SearchResult> searchAll({
  required Iterable<Map<String, Object?>> tasks,
  required Iterable<Map<String, Object?>> rooms,
  required Iterable<NativeSearchRow> native,
  required String query,
  int limit = searchLimit,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final out = <SearchResult>[];
  for (final t in tasks) {
    if (t['lifecycle'] == 'archived') continue;
    final key = t['key'] as String?;
    final title = t['title'] as String? ?? '';
    final goal = t['goal'] as String? ?? '';
    final matched = _keyHit(key, q)
        ? SearchMatch.key
        : _has(title, q)
            ? SearchMatch.title
            : _has(goal, q)
                ? SearchMatch.goal
                : null;
    if (matched == null) continue;
    out.add(SearchResult(
        kind: SearchKind.task, id: t['taskId'] as String, title: title, matched: matched, at: t['lastActivityAt'] as String, key: key, roomId: t['roomId'] as String?));
  }
  for (final r in rooms) {
    if (r['archivedAt'] != null || r['taskLifecycle'] == 'archived') continue;
    final title = r['title'] as String? ?? '';
    if (!_has(title, q)) continue;
    final taskId = r['taskId'] as String?;
    final taskTitle = r['taskTitle'] as String?;
    out.add(SearchResult(
      kind: SearchKind.room,
      id: r['roomId'] as String,
      title: title,
      matched: SearchMatch.title,
      at: r['lastActivityAt'] as String,
      subtitle: taskId == null || taskTitle == null ? null : '任务 · $taskTitle',
      taskId: taskId,
    ));
  }
  for (final n in native) {
    if (!_has(n.title, q)) continue;
    out.add(SearchResult(kind: SearchKind.native, id: n.id, title: n.title, matched: SearchMatch.title, at: n.lastActivityAt));
  }
  final sorted = stableSorted(out, (a, b) {
    final d = a.matched.index - b.matched.index;
    if (d != 0) return d;
    final t = jsLocaleCompare(b.at, a.at);
    return t != 0 ? t : jsLocaleCompare(a.id, b.id);
  });
  return sorted.take(limit).toList();
}
