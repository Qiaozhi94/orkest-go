// 移植自 Orkest `packages/core-ui/src/client/views/rail/project-sections.ts`（Orkest commit 50607004；F012 T020 `FR-009`）。
//
// 任务左栏与会话面「任务」档共用的按项目分节：有任务的项目才出分节，按分节内最近活动倒序（同值按项目 id，`localeCompare`）；
// 没有项目的行留在「未归属项目」。行的顺序不动（排序只影响分节内顺序）。
// 必须与 test/orkest/fixtures/web/{task-rail,thread-rail}.json 同步（lockstep）。
import 'js_compat.dart';

/// web `PROJECT_SECTION_COPY`。
abstract final class ProjectSectionCopy {
  static const unassigned = '未归属项目';

  /// 项目记录读不到时也不能把任务藏起来。
  static const unknownProject = '未知项目';
}

/// 分节读的行字段（`projectId` 为 null = 不属于任何项目）。
typedef ProjectOfRow = ({String? projectId, String? projectTitle, String lastActivityAt});

class ProjectSection<R> {
  const ProjectSection({required this.projectId, required this.title, required this.rows});
  final String projectId;
  final String title;
  final List<R> rows;
}

class _Group<R> {
  _Group(this.title, this.rows, this.latest);
  final String title;
  final List<R> rows;
  String latest;
}

/// web `projectSectionsOf`。
({List<ProjectSection<R>> sections, List<R> rest}) projectSectionsOf<R>(Iterable<R> rows, ProjectOfRow Function(R row) projectOf) {
  final groups = <String, _Group<R>>{}; // 插入序（与 JS Map 一致）
  final rest = <R>[];
  for (final row in rows) {
    final p = projectOf(row);
    final id = p.projectId;
    if (id == null) {
      rest.add(row);
      continue;
    }
    final group = groups[id];
    if (group == null) {
      groups[id] = _Group(p.projectTitle ?? ProjectSectionCopy.unknownProject, [row], p.lastActivityAt);
    } else {
      group.rows.add(row);
      if (p.lastActivityAt.compareTo(group.latest) > 0) group.latest = p.lastActivityAt;
    }
  }
  final sorted = stableSorted(groups.entries, (a, b) {
    if (a.value.latest == b.value.latest) return jsLocaleCompare(a.key, b.key);
    return a.value.latest.compareTo(b.value.latest) > 0 ? -1 : 1;
  });
  return (
    sections: [for (final e in sorted) ProjectSection(projectId: e.key, title: e.value.title, rows: e.value.rows)],
    rest: rest,
  );
}
