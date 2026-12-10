// 移植自 Orkest `packages/core-ui/src/client/views/threads/threads-model.ts`（Orkest commit 50607004；F011 T022 FR-002 / FR-011）。
//
// 会话面「独立 / 任务」两类的纯模型：哪些 Room 进哪一类、行文案、搜索、排序与计数。行是 Core 推送流 `watchRoomList` 的
// `RoomListRow` JSON。已归档（会话本身或所属任务）的默认不列。
// 必须与 test/orkest/fixtures/web/thread-rail.json 同步（lockstep）。
import 'format.dart';
import 'js_compat.dart';

/// 会话面两类（wire 值 `solo` / `task`）。web 的 `RoomCategory` 与 `ThreadRailCategory` 是同一组值，这里合成一个。
enum RoomCategory {
  solo('solo', '独立'),
  task('task', '任务');

  const RoomCategory(this.wire, this.label);
  final String wire;

  /// 分段开关的文案（web `THREAD_RAIL_CATEGORIES`）。
  final String label;

  static RoomCategory parse(Object? wire) => RoomCategory.values.firstWhere((c) => c.wire == wire);
}

/// web `ROOM_LIST_COPY`。
abstract final class RoomListCopy {
  static const loading = '正在读取会话…';
  static const empty = '这一类下还没有会话。';
  static const error = '会话列表读不出来：推送中断，正在重连。';
  static const pick = '从左栏选一个会话，或点「＋」新建。';
  static const neverDispatched = '还没派给任何执行组合';
}

class RoomRow {
  const RoomRow({
    this.projectId,
    this.projectTitle,
    required this.roomId,
    this.taskId,
    required this.title,
    this.taskLabel,
    required this.subtitle,
    this.stateLabel,
    required this.ended,
    required this.archived,
    required this.pinned,
    required this.lastActivityAt,
    this.createdAt,
  });
  final String? projectId;
  final String? projectTitle;
  final String roomId;
  final String? taskId;
  final String title;

  /// 所属任务（只在任务类出现）。
  final String? taskLabel;

  /// `<最近执行组合> · <相对时间>`。
  final String subtitle;

  /// 已结束 / 已归档 / 任务已关闭等状态字样；活跃且任务进行中时为 null。
  final String? stateLabel;
  final bool ended;

  /// 会话本身已归档（不含「所属任务已归档」）。
  final bool archived;
  final bool pinned;
  final String lastActivityAt;

  /// 创建时刻；Core 给空串（旧会话）时为 null。
  final String? createdAt;

  Map<String, Object?> toJson() => {
        'roomId': roomId,
        'taskId': ?taskId,
        'title': title,
        'taskLabel': ?taskLabel,
        'subtitle': subtitle,
        'stateLabel': ?stateLabel,
        'ended': ended,
        'archived': archived,
        'pinned': pinned,
        'lastActivityAt': lastActivityAt,
        'projectId': ?projectId,
        'projectTitle': ?projectTitle,
        'createdAt': ?createdAt,
      };
}

const _taskState = {'closed': '任务已关闭', 'archived': '任务已归档'};

String? _stateLabelOf(Map<String, Object?> row) {
  final parts = [
    if (row['state'] == 'ended') '已结束',
    if (row['archivedAt'] != null) '已归档',
    if (row['taskLifecycle'] != null && _taskState[row['taskLifecycle']] != null) _taskState[row['taskLifecycle']]!,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

bool _inCategory(Map<String, Object?> row, RoomCategory category) => category == RoomCategory.solo ? row['taskId'] == null : row['taskId'] != null;

/// 默认不列：会话本身已归档，或所属任务已归档。
bool _hiddenByArchive(Map<String, Object?> row) => row['archivedAt'] != null || row['taskLifecycle'] == 'archived';

/// 行的副行：`<最近执行组合> · <相对时间>`（web 两处共用的写法）。
String roomSubtitleOf(Map<String, Object?> row, {required int now, Duration utcOffset = orkestUtcOffset}) {
  final combo = row['lastCombo'] as Map<String, Object?>?;
  return '${combo?['label'] as String? ?? RoomListCopy.neverDispatched} · ${agoText(row['lastActivityAt'] as String, now: now, utcOffset: utcOffset)}';
}

/// web `roomRowsOf(rows, category, opts)`：[archived] 为 true 把已归档的会话加回列表（行上带标记）；[query] 按标题或任务标题包含；
/// 按最近活动倒序、同值按 roomId。[now] 缺省取当前时刻。
List<RoomRow> roomRowsOf(Iterable<Map<String, Object?>> rows, RoomCategory category, {int? now, bool archived = false, String? query, Duration utcOffset = orkestUtcOffset}) {
  final at = now ?? DateTime.now().millisecondsSinceEpoch;
  final q = query?.trim().toLowerCase() ?? '';
  final picked = rows
      .where((row) => _inCategory(row, category))
      .where((row) => archived || !_hiddenByArchive(row))
      .where((row) => q.isEmpty || (row['title'] as String).toLowerCase().contains(q) || ((row['taskTitle'] as String?) ?? '').toLowerCase().contains(q));
  final sorted = stableSorted(picked, (a, b) {
    final d = jsLocaleCompare(b['lastActivityAt'] as String, a['lastActivityAt'] as String);
    return d != 0 ? d : jsLocaleCompare(a['roomId'] as String, b['roomId'] as String);
  });
  return [
    for (final row in sorted)
      RoomRow(
        roomId: row['roomId'] as String,
        taskId: row['taskId'] as String?,
        title: row['title'] as String,
        taskLabel: category == RoomCategory.task ? row['taskTitle'] as String? : null,
        subtitle: roomSubtitleOf(row, now: at, utcOffset: utcOffset),
        stateLabel: _stateLabelOf(row),
        ended: row['state'] == 'ended',
        archived: row['archivedAt'] != null,
        pinned: row['pinned'] == true,
        lastActivityAt: row['lastActivityAt'] as String,
        projectId: row['projectId'] as String?,
        projectTitle: row['projectTitle'] as String?,
        createdAt: row['createdAt'] == '' ? null : row['createdAt'] as String?,
      ),
  ];
}

/// 分类计数（web `roomCountsOf`）。
class RoomCounts {
  const RoomCounts({required this.solo, required this.task});

  /// 无任务且未归档的 Room。
  final int solo;

  /// 有任务、会话与任务都未归档的 Room。
  final int task;

  int of(RoomCategory category) => category == RoomCategory.solo ? solo : task;

  Map<String, Object?> toJson() => {'solo': solo, 'task': task};
}

RoomCounts roomCountsOf(Iterable<Map<String, Object?>> rows) => RoomCounts(
      solo: rows.where((r) => r['taskId'] == null && !_hiddenByArchive(r)).length,
      task: rows.where((r) => r['taskId'] != null && !_hiddenByArchive(r)).length,
    );
