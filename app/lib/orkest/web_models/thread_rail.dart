// 移植自 Orkest `packages/core-ui/src/client/views/rail/thread-rail-model.ts`（Orkest commit 50607004；F038 T013 / T015
// `FR-003` / `FR-005`，F012 `FR-009`，F046 FR-006）。计数 `roomCountsOf` 在 threads_model.dart（web 同在 threads-model.ts）。
//
// 会话面左栏的纯模型：两档「独立 | 任务」，dsh 会话按归属并入「独立」、与 Orkest 独立会话混排；dsh 会话一律经 `nativeOpenable`
// （成员会话清单判定）——清单未知时一个都不列（静默失效 #39）。归档视图只列已归档条目，逐行标明四种归档原因，计数按行。
// 必须与 test/orkest/fixtures/web/thread-rail.json（及 host-terminal-workspace.json 的 threadRailModel 例）同步（lockstep）。
import 'js_compat.dart';
import 'native_model.dart';
import 'project_sections.dart';
import 'rail_sort.dart';
import 'threads_model.dart';

/// web `ThreadRailCategory`（与 `RoomCategory` 同一组值）。
typedef ThreadRailCategory = RoomCategory;

/// 会话面分段开关的两档：默认「独立」（web `THREAD_RAIL_CATEGORIES`）。
const threadRailCategories = RoomCategory.values;

/// web `THREAD_RAIL_COPY`。
abstract final class ThreadRailCopy {
  static const pinned = '置顶';
  static const sessions = '会话';
  static const pinnedEmpty = '暂无置顶会话';
  static const empty = '这一类下还没有会话。';
  static const archiveEmpty = '暂无归档会话';
  static String archiveHeader(int n) => '归档会话 · $n';
}

/// 会话归档的四种原因（wire 值同名）。[restoreLabel] = web `THREAD_ARCHIVE_RESTORE`（恢复按钮文案）。
enum ThreadArchiveReason {
  room('room', '取消归档'),
  task('task', '恢复所属任务'),
  both('both', '先恢复所属任务'),
  native('native', '取消归档');

  const ThreadArchiveReason(this.wire, this.restoreLabel);
  final String wire;
  final String restoreLabel;

  static ThreadArchiveReason? parse(Object? wire) => wire == null ? null : ThreadArchiveReason.values.firstWhere((r) => r.wire == wire);
}

/// web `THREAD_ARCHIVE_RESTORE`。
final Map<ThreadArchiveReason, String> threadArchiveRestore = {for (final r in ThreadArchiveReason.values) r: r.restoreLabel};

enum ThreadRailRowKind {
  orkest('orkest'),
  native('native');

  const ThreadRailRowKind(this.wire);
  final String wire;

  static ThreadRailRowKind parse(Object? wire) => ThreadRailRowKind.values.firstWhere((k) => k.wire == wire);
}

class ThreadRailRow {
  const ThreadRailRow({
    this.projectId,
    this.projectTitle,
    required this.key,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.pinned,
    required this.archived,
    required this.lastActivityAt,
    this.createdAt,
    this.stateLabel,
    this.ended,
    this.running,
    this.archiveReason,
  });

  factory ThreadRailRow.fromJson(Map<String, Object?> json) => ThreadRailRow(
        projectId: json['projectId'] as String?,
        projectTitle: json['projectTitle'] as String?,
        key: json['key'] as String,
        kind: ThreadRailRowKind.parse(json['kind']),
        title: json['title'] as String,
        subtitle: json['subtitle'] as String,
        pinned: json['pinned'] as bool,
        archived: json['archived'] as bool,
        lastActivityAt: json['lastActivityAt'] as String,
        createdAt: json['createdAt'] as String?,
        stateLabel: json['stateLabel'] as String?,
        ended: json['ended'] as bool?,
        running: json['running'] as bool?,
        archiveReason: ThreadArchiveReason.parse(json['archiveReason']),
      );

  /// 所属项目（经有效任务取）。
  final String? projectId;
  final String? projectTitle;

  /// Orkest 会话为 roomId，dsh 会话为会话 id。
  final String key;
  final ThreadRailRowKind kind;
  final String title;
  final String subtitle;
  final bool pinned;
  final bool archived;
  final String lastActivityAt;

  /// null = 创建时间未知（「创建时间」排序排末尾）。
  final String? createdAt;
  final String? stateLabel;
  final bool? ended;
  final bool? running;

  /// 归档视图里该行的归档原因（正常视图为 null）。
  final ThreadArchiveReason? archiveReason;

  Map<String, Object?> toJson() => {
        'projectId': ?projectId,
        'projectTitle': ?projectTitle,
        'key': key,
        'kind': kind.wire,
        'title': title,
        'subtitle': subtitle,
        'pinned': pinned,
        'archived': archived,
        'lastActivityAt': lastActivityAt,
        'createdAt': ?createdAt,
        'stateLabel': ?stateLabel,
        'ended': ?ended,
        'running': ?running,
        'archiveReason': ?archiveReason?.wire,
      };
}

class ThreadRailSection {
  const ThreadRailSection({required this.key, required this.title, required this.rows, this.empty});

  /// `pinned` / `sessions` / `project:<projectId>`。
  final String key;
  final String title;
  final List<ThreadRailRow> rows;
  final String? empty;

  Map<String, Object?> toJson() => {'key': key, 'title': title, 'rows': [for (final r in rows) r.toJson()], 'empty': ?empty};
}

class ThreadRailModel {
  const ThreadRailModel({this.archiveHeader, required this.sections});

  /// 归档视图的视图行标题（「归档会话 · N」）；正常视图为 null。
  final String? archiveHeader;
  final List<ThreadRailSection> sections;

  Map<String, Object?> toJson() => {'archiveHeader': ?archiveHeader, 'sections': [for (final s in sections) s.toJson()]};
}

class ThreadRailView {
  const ThreadRailView({this.sort = RailSort.updated, this.archived = false, this.query, this.selectedId, this.now});
  final RailSort sort;
  final bool archived;
  final String? query;

  /// 当前选中的会话 id（空白 dsh 会话只在选中时列出）。
  final String? selectedId;

  /// 正常视图副行相对时间的「现在」（毫秒；null = 取时钟）。
  final int? now;
}

class ThreadRailInput {
  const ThreadRailInput({
    required this.rooms,
    required this.list,
    required this.workspaces,
    required this.member,
    required this.category,
    required this.view,
    this.nativeCreatedAt,
    this.profileDir,
  });

  /// `RoomListRow` JSON。
  final List<Map<String, Object?>> rooms;

  /// `SessionListState` JSON（null = 目录还没到）。
  final Map<String, Object?>? list;

  /// `WorkspaceSnapshot` JSON（null = 基线未到）。
  final Map<String, Object?>? workspaces;
  final MemberIds member;
  final ThreadRailCategory category;
  final ThreadRailView view;

  /// dsh 会话创建时间（毫秒，按会话 id）；缺的行 `createdAt` 为 null。
  final Map<String, num>? nativeCreatedAt;

  /// Core 报告的 profile 目录；给出时专用工作区的会话不进列表（含归档视图）。
  final String? profileDir;
}

List<ThreadRailRow> _sortRows(List<ThreadRailRow> rows, RailSort sort) =>
    sortRailRows(rows, sort, (r) => (key: r.key, lastActivityAt: r.lastActivityAt, createdAt: r.createdAt));

List<ThreadRailSection> _groupedSessions(List<ThreadRailRow> rows) {
  final grouped = projectSectionsOf(rows, (r) => (projectId: r.projectId, projectTitle: r.projectTitle, lastActivityAt: r.lastActivityAt));
  if (grouped.sections.isEmpty) {
    return [ThreadRailSection(key: 'sessions', title: ThreadRailCopy.sessions, rows: rows, empty: rows.isEmpty ? ThreadRailCopy.empty : null)];
  }
  return [
    for (final s in grouped.sections) ThreadRailSection(key: 'project:${s.projectId}', title: s.title, rows: s.rows),
    if (grouped.rest.isNotEmpty) ThreadRailSection(key: 'sessions', title: ProjectSectionCopy.unassigned, rows: grouped.rest),
  ];
}

int _wallClock() => DateTime.now().millisecondsSinceEpoch;

/// web `threadRailModel(input)`：正常视图置顶 / 会话两节（dsh 会话并入「独立」，任务档按项目分节）；归档视图只列已归档 + 标题计数 +
/// 四种原因。
///
/// [clock] 是 web 里 `Date.now()` 的替身：正常视图 `view.now` 为 null 时、以及归档视图的副行（web 归档视图不看 `view.now`，
/// 一律取当前时刻）都用它。
ThreadRailModel threadRailModel(ThreadRailInput input, {int Function() clock = _wallClock, Duration utcOffset = orkestUtcOffset}) {
  final view = input.view;
  if (view.archived) return _archiveModel(input, clock(), utcOffset);

  final atelier = [
    for (final r in roomRowsOf(input.rooms, input.category, query: view.query, archived: false, now: view.now ?? clock(), utcOffset: utcOffset))
      ThreadRailRow(
        key: r.roomId,
        kind: ThreadRailRowKind.orkest,
        title: r.title,
        subtitle: r.subtitle,
        pinned: r.pinned,
        archived: r.archived,
        lastActivityAt: r.lastActivityAt,
        ended: r.ended,
        projectId: r.projectId,
        projectTitle: r.projectTitle,
        createdAt: r.createdAt,
        stateLabel: r.stateLabel,
      ),
  ];
  final native = input.category == RoomCategory.solo
      ? [
          for (final r in nativeRowsOf(input.list, input.workspaces, input.member,
              archived: false, profileDir: input.profileDir, query: view.query, selectedId: view.selectedId))
            ThreadRailRow(
              key: r.id,
              kind: ThreadRailRowKind.native,
              title: r.title,
              subtitle: r.subtitle,
              pinned: r.pinned,
              archived: r.archived,
              lastActivityAt: jsIsoString(r.updatedAt),
              running: r.running,
              createdAt: switch (input.nativeCreatedAt?[r.id]) { final num at => jsIsoString(at), null => null },
            ),
        ]
      : const <ThreadRailRow>[];
  final merged = _sortRows([...atelier, ...native], view.sort);
  final pinned = merged.where((r) => r.pinned).toList();
  final rest = merged.where((r) => !r.pinned).toList();
  return ThreadRailModel(sections: [
    ThreadRailSection(key: 'pinned', title: ThreadRailCopy.pinned, rows: pinned, empty: pinned.isEmpty ? ThreadRailCopy.pinnedEmpty : null),
    ..._groupedSessions(rest),
  ]);
}

ThreadArchiveReason _reasonOf(Map<String, Object?> r) {
  final self = r['archivedAt'] != null;
  final task = r['taskLifecycle'] == 'archived';
  return self && task ? ThreadArchiveReason.both : self ? ThreadArchiveReason.room : ThreadArchiveReason.task;
}

/// 归档视图：只列已归档（会话自身归档或所属任务归档；dsh 按 `archivedSessionIds`），逐行标原因，计数按行。
/// web 这里的 Orkest 行（`orkestRow`）不带 `ended` / `stateLabel` / 项目字段，照搬。
ThreadRailModel _archiveModel(ThreadRailInput input, int now, Duration utcOffset) {
  final view = input.view;
  final rows = <ThreadRailRow>[];
  for (final r in input.rooms) {
    final inCategory = input.category == RoomCategory.solo ? r['taskId'] == null : r['taskId'] != null;
    if (!inCategory) continue;
    if (r['archivedAt'] == null && r['taskLifecycle'] != 'archived') continue;
    rows.add(ThreadRailRow(
      key: r['roomId'] as String,
      kind: ThreadRailRowKind.orkest,
      title: r['title'] as String,
      subtitle: roomSubtitleOf(r, now: now, utcOffset: utcOffset),
      pinned: r['pinned'] == true,
      archived: true,
      lastActivityAt: r['lastActivityAt'] as String,
      createdAt: r['createdAt'] == '' ? null : r['createdAt'] as String?,
      archiveReason: _reasonOf(r),
    ));
  }
  if (input.category == RoomCategory.solo) {
    for (final n in nativeRowsOf(input.list, input.workspaces, input.member, archived: true, query: view.query, profileDir: input.profileDir)) {
      if (!n.archived) continue;
      rows.add(ThreadRailRow(
        key: n.id,
        kind: ThreadRailRowKind.native,
        title: n.title,
        subtitle: n.subtitle,
        pinned: n.pinned,
        archived: true,
        lastActivityAt: jsIsoString(n.updatedAt),
        running: n.running,
        archiveReason: ThreadArchiveReason.native,
      ));
    }
  }
  final sorted = _sortRows(rows, view.sort);
  return ThreadRailModel(
    archiveHeader: ThreadRailCopy.archiveHeader(sorted.length),
    sections: [ThreadRailSection(key: 'sessions', title: '', rows: sorted, empty: sorted.isEmpty ? ThreadRailCopy.archiveEmpty : null)],
  );
}
