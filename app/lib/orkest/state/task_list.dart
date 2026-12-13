// 任务面（F044 T033 / T038，spec FR-004 / FR-018，AG-06）。
//
// 数据：当前 Host 槽的 `watchTaskList`（每次推完整列表，整体替换）；分节、排序与归档视图一律交给 web 移植的 `taskRailModel`，
// 行菜单条目交给 `rowMenuOf`——这里只持有视图状态（排序、归档视图）与行菜单写。写全部经 ActionPolicy（`rowMenu`），不乐观改写：
// 置顶、改名、归档、恢复之后行保持原状，直到随后推送的列表变化。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../security/action_policy.dart';
import '../security/cache.dart';
import '../web_models/rail_sort.dart';
import '../web_models/task_rail.dart';
import 'host_registry.dart';
import 'row_writes.dart';
import 'dsh_source.dart';

/// web `TASK_STATUS_COPY`（`copy.ts`）：任务行副行的状态字样。
const taskStatusCopy = {
  'waiting_approval': '等待你审批',
  'waiting_input': '等你回答',
  'unknown': '执行状态未知',
  'failed': '执行失败',
  'running': '执行中',
  'completed': '已完成',
  'not_dispatched': '刚创建 · 还没有指派',
};

/// web `BATCH_ALL_MIN_TASKS`：跨任务批量条出现的门槛。
const batchAllMinTasks = 2;

/// web `waitingApprovalTaskCount`：此刻在等审批的任务数。
int waitingApprovalTaskCount(Iterable<Map<String, Object?>> rows) => rows.where((r) => r['status'] == 'waiting_approval').length;

class TaskListModel extends ChangeNotifier {
  TaskListModel(this.slot, this.policy, {this.cache, int Function()? now}) : now = now ?? _wall {
    writes = RowWrites(slot, policy, notifyListeners);
    _sub = slot.watch<List<TaskListRow>>('tasks', (api) => api.watchTaskList()).listen(_onFrame, onError: (_) {});
    final last = slot.lastOf<List<TaskListRow>>('tasks');
    if (last != null) {
      _rows = [for (final r in last) r.json];
      _loaded = true;
    } else if (cache != null) {
      // 冷启动还没连上：先显示加密缓存里的列表级快照（写条目在非 live 时本就置灰）。
      unawaited(cache!.read(slot.profile.hostId).then((c) {
        if (_loaded || c['tasks'] == null || _disposed) return;
        _rows = c['tasks']!;
        notifyListeners();
      }));
    }
  }

  static int _wall() => DateTime.now().millisecondsSinceEpoch;

  final HostSlot slot;
  final ActionPolicy policy;
  final ListCache? cache;
  final int Function() now;
  late final RowWrites writes;
  late final StreamSubscription<List<TaskListRow>> _sub;
  List<Map<String, Object?>> _rows = const [];
  bool _loaded = false;
  bool _disposed = false;

  RailSort _sort = RailSort.updated;
  bool _archived = false;

  RailSort get sort => _sort;
  bool get archived => _archived;
  set sort(RailSort s) {
    _sort = s;
    notifyListeners();
  }

  set archived(bool a) {
    _archived = a;
    notifyListeners();
  }

  /// 推送来的 `TaskListRow` JSON（原样）。
  List<Map<String, Object?>> get rows => _rows;
  bool get loaded => _loaded || _rows.isNotEmpty;

  TaskRailModel get model => taskRailModel(_rows, RailViewState(sort: _sort, archived: _archived));
  int get archivedCount => _rows.where((r) => r['lifecycle'] == 'archived').length;
  int get waitingApprovalTasks => waitingApprovalTaskCount(_rows);

  Map<String, Object?>? byId(String taskId) => _rows.where((r) => r['taskId'] == taskId).firstOrNull;

  void _onFrame(List<TaskListRow> v) {
    _rows = [for (final r in v) r.json];
    _loaded = true;
    unawaited(cache?.put(slot.profile.hostId, 'tasks', _rows));
    notifyListeners();
  }

  // ---------------------------------------------------------------- 行菜单（FR-018）

  Future<RowReply?> setPinned(Map<String, Object?> row) {
    final toggle = pinnedToggleOf(row);
    final id = row['taskId'] as String;
    return writes.run(id,
        source: ActionSource.orkest,
        lockKey: 'task/$id',
        okText: toggle.pinned ? '已置顶' : '已取消置顶',
        call: () => slot.call((api) => api.setTaskPinned(id, toggle.pinned)).then(replyOf));
  }

  /// 就地重命名：trim 后为空 = 回到目标首行（Host 去掉 `title` 字段）。
  Future<RowReply?> rename(String taskId, String title) => writes.run(taskId,
      source: ActionSource.orkest,
      lockKey: 'task/$taskId',
      okText: '已重命名',
      call: () => slot.call((api) => api.setTaskTitle(taskId, title.trim())).then(replyOf));

  /// 恢复（每次点击一个新幂等键，与 web 一致）。
  Future<RowReply?> restore(String taskId) {
    final key = newIdempotencyKey();
    return writes.run(taskId,
        source: ActionSource.orkest,
        lockKey: 'task/$taskId',
        okText: '已恢复',
        call: () => slot.call((api) => api.restoreTask(taskId: taskId, idempotencyKey: key)).then(replyOf));
  }

  /// 归档弹层：预览在跑成员（只读，不经 ActionPolicy；与收件箱的批量预览同）。
  Future<Outcome<WindDownPreview>> previewArchive(String taskId) => slot.call((api) => api.previewWindDown({'taskId': taskId}, 'archive'));

  /// 归档弹层的确认：带预览的指纹与本次打开的幂等键。挡下抛 [ActionBlocked]，结果未知抛 RemoteFailure / NotLive。
  Future<RowReply> archive(String taskId, {required String fingerprint, required String idempotencyKey}) => policy.run(
        ActionRequest(ActionCategory.rowMenu, ActionSource.orkest, lockKey: 'task/$taskId'),
        () => slot.call((api) => api.archiveTask(taskId: taskId, fingerprint: fingerprint, idempotencyKey: idempotencyKey)).then(replyOf),
      );

  @override
  void dispose() {
    _disposed = true;
    _rows = const [];
    _loaded = false;
    writes.dispose();
    unawaited(_sub.cancel());
    super.dispose();
  }
}
