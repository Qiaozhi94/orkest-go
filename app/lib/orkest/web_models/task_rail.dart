// 移植自 Orkest `packages/core-ui/src/client/views/rail/task-rail-model.ts`（Orkest commit 50607004；F038 T011 `FR-002` / `FR-004`）。
//
// 任务面左栏的纯模型：分节（置顶 / 按项目 / 任务）、两种排序、归档过滤。置顶是唯一标记；正常视图不列已归档，归档视图只列已归档并给
// 标题计数与空态。行是 `TaskListRow` 的 JSON（`Map<String, Object?>`，App 的 DTO 是它上面的 extension type），原样放进分节。
// 必须与 test/orkest/fixtures/web/task-rail.json（及 row-menu.json 的 pinnedToggleOf 例）同步（lockstep）。
import 'project_sections.dart';
import 'rail_sort.dart';

/// web `TASK_RAIL_COPY`。
abstract final class TaskRailCopy {
  static const pinned = '置顶';
  static const tasks = '任务';
  static const pinnedEmpty = '暂无置顶任务';
  static const tasksEmpty = '暂无任务';
  static const archiveEmpty = '暂无归档任务';
  static String archiveHeader(int n) => '归档任务 · $n';
}

class TaskRailSection {
  const TaskRailSection({required this.key, required this.title, required this.rows, this.empty});

  /// `pinned` / `tasks` / `project:<projectId>`。
  final String key;
  final String title;

  /// `TaskListRow` JSON，原样。
  final List<Map<String, Object?>> rows;

  /// 空节说明（空节时给；非空为 null）。
  final String? empty;

  Map<String, Object?> toJson() => {'key': key, 'title': title, 'rows': rows, 'empty': ?empty};
}

class TaskRailModel {
  const TaskRailModel({this.archiveHeader, required this.sections});

  /// 归档视图的视图行标题（「归档任务 · N」）；正常视图为 null。
  final String? archiveHeader;
  final List<TaskRailSection> sections;

  Map<String, Object?> toJson() => {'archiveHeader': ?archiveHeader, 'sections': [for (final s in sections) s.toJson()]};
}

String? _str(Map<String, Object?> row, String field) => row[field] as String?;

List<Map<String, Object?>> _sortTasks(Iterable<Map<String, Object?>> rows, RailSort sort) =>
    sortRailRows(rows, sort, (r) => (key: r['taskId'] as String, lastActivityAt: r['lastActivityAt'] as String, createdAt: _str(r, 'createdAt')));

List<TaskRailSection> _groupedTasks(List<Map<String, Object?>> rows) {
  final grouped = projectSectionsOf(rows, (r) => (projectId: _str(r, 'projectId'), projectTitle: _str(r, 'projectTitle'), lastActivityAt: r['lastActivityAt'] as String));
  if (grouped.sections.isEmpty) {
    return [TaskRailSection(key: 'tasks', title: TaskRailCopy.tasks, rows: rows, empty: rows.isEmpty ? TaskRailCopy.tasksEmpty : null)];
  }
  return [
    for (final s in grouped.sections) TaskRailSection(key: 'project:${s.projectId}', title: s.title, rows: s.rows),
    if (grouped.rest.isNotEmpty) TaskRailSection(key: 'tasks', title: ProjectSectionCopy.unassigned, rows: grouped.rest),
  ];
}

/// web `taskRailModel(rows, view)`：正常视图「置顶 /（按项目）/ 任务」；归档视图单节 + 标题计数。
TaskRailModel taskRailModel(Iterable<Map<String, Object?>> rows, RailViewState view) {
  final visible = rows.where((r) => (r['lifecycle'] == 'archived') == view.archived);
  final sorted = _sortTasks(visible, view.sort);
  if (view.archived) {
    return TaskRailModel(
      archiveHeader: TaskRailCopy.archiveHeader(sorted.length),
      sections: [TaskRailSection(key: 'tasks', title: '', rows: sorted, empty: sorted.isEmpty ? TaskRailCopy.archiveEmpty : null)],
    );
  }
  final pinned = sorted.where((r) => r['pinned'] == true).toList();
  final rest = sorted.where((r) => r['pinned'] != true).toList();
  return TaskRailModel(sections: [
    TaskRailSection(key: 'pinned', title: TaskRailCopy.pinned, rows: pinned, empty: pinned.isEmpty ? TaskRailCopy.pinnedEmpty : null),
    ..._groupedTasks(rest),
  ]);
}

/// 行菜单里的置顶切换：文案与要写入的标记。
class PinnedToggle {
  const PinnedToggle({required this.label, required this.pinned});
  final String label;

  /// 要写入的 `flags.pinned`。
  final bool pinned;

  Map<String, Object?> toJson() => {'label': label, 'flags': {'pinned': pinned}};
}

/// web `pinnedToggleOf(row)`：[row] 只读 `pinned`。
PinnedToggle pinnedToggleOf(Map<String, Object?> row) =>
    row['pinned'] == true ? const PinnedToggle(label: '取消置顶', pinned: false) : const PinnedToggle(label: '置顶', pinned: true);
