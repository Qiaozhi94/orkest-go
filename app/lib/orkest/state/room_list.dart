// 会话面（F044 T033 / T038，spec FR-004 / FR-016 / FR-018，AG-15）。
//
// 数据：当前 Host 槽的 `watchRoomList`（整体替换）+ [DshSessionSource]（dsh 会话目录、归档 / 置顶集合、成员清单，T034）。
// 页签、分节、两种排序、归档视图的四种原因一律交给 web 移植的 `threadRailModel`；计数 = `roomCountsOf` + 通过判定的 dsh 会话
// （只在成员清单就绪时计入）；行控件与恢复计划交给 `rowControlsOf` / `restorePlanOf`。写全部经 ActionPolicy（`rowMenu`），
// 不乐观改写。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../security/action_policy.dart';
import '../security/cache.dart';
import '../web_models/native_model.dart';
import '../web_models/rail_sort.dart';
import '../web_models/surface_model.dart';
import '../web_models/thread_rail.dart';
import '../web_models/threads_model.dart';
import 'connection_machine.dart';
import 'host_registry.dart';
import 'row_writes.dart';
import 'dsh_source.dart';

class RoomListModel extends ChangeNotifier {
  RoomListModel(this.slot, this.policy, {this.cache, int Function()? now}) : now = now ?? _wall {
    writes = RowWrites(slot, policy, notifyListeners);
    native = dshSessionSourceFor(slot);
    native.addListener(notifyListeners);
    slot.state.addListener(_onConnection);
    _sub = slot.watch<List<RoomListRow>>('rooms', (api) => api.watchRoomList()).listen(_onFrame, onError: (_) {});
    final last = slot.lastOf<List<RoomListRow>>('rooms');
    if (last != null) {
      _rows = [for (final r in last) r.json];
      _loaded = true;
    } else if (cache != null) {
      unawaited(cache!.read(slot.profile.hostId).then((c) {
        if (_loaded || c['rooms'] == null || _disposed) return;
        _rows = c['rooms']!;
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
  late final DshSessionSource native;
  late final StreamSubscription<List<RoomListRow>> _sub;
  List<Map<String, Object?>> _rows = const [];
  List<Map<String, Object?>> _liveRows = const [];
  bool _loaded = false;
  bool _disposed = false;

  RoomCategory _category = RoomCategory.solo;
  RailSort _sort = RailSort.updated;
  bool _archived = false;

  RoomCategory get category => _category;
  RailSort get sort => _sort;
  bool get archived => _archived;
  set category(RoomCategory c) {
    _category = c;
    notifyListeners();
  }

  set sort(RailSort s) {
    _sort = s;
    notifyListeners();
  }

  set archived(bool a) {
    // 「已归档」页离开时异步关回（T063）：那时 Host 可能已经换掉、本模型已释放。
    if (_disposed || a == _archived) return;
    _archived = a;
    notifyListeners();
  }

  /// 推送来的 `RoomListRow` JSON（原样）。
  List<Map<String, Object?>> get rows => _rows;

  /// Only frames received over the current live connection.
  List<Map<String, Object?>> get liveRows => _liveRows;
  bool get loaded => _loaded || _rows.isNotEmpty;

  void _onConnection() {
    if (slot.state.value is Live || _liveRows.isEmpty) return;
    _liveRows = const [];
    notifyListeners();
  }

  void _onFrame(List<RoomListRow> v) {
    _rows = [for (final r in v) r.json];
    if (slot.state.value is Live) _liveRows = _rows;
    _loaded = true;
    unawaited(cache?.put(slot.profile.hostId, 'rooms', _rows));
    notifyListeners();
  }

  ThreadRailModel get model => threadRailModel(
        ThreadRailInput(
          rooms: _rows,
          list: native.list,
          workspaces: native.workspaces,
          member: native.member,
          category: _category,
          view: ThreadRailView(sort: _sort, archived: _archived, now: now()),
          nativeCreatedAt: native.nativeCreatedAt,
          profileDir: native.profileDir,
        ),
        clock: now,
      );

  /// 「独立」档下 dsh 会话的说明行（不得无声消失）。
  NativeNotice? get notice => nativeNoticeOf(category: _category, sessionsPresent: native.present, member: native.member);

  /// 通过判定、未归档的 dsh 会话（计数、搜索用；清单未就绪时为空）。
  List<NativeRow> get nativeRows => nativeRowsOf(native.list, native.workspaces, native.member, archived: false, profileDir: native.profileDir);

  /// 页签计数：Orkest 会话按 `roomCountsOf`，「独立」另加通过判定的 dsh 会话。
  int countOf(RoomCategory c) => roomCountsOf(_rows).of(c) + (c == RoomCategory.solo ? nativeRows.length : 0);

  RowControls controlsOf(ThreadRailRow row) => rowControlsOf(row, nativePin: native.actions != null);

  RestorePlan restorePlanFor(ThreadRailRow row) => restorePlanOf(row, _rows);

  // ---------------------------------------------------------------- 行菜单（FR-018）

  Future<RowReply?> setPinned(ThreadRailRow row) {
    final next = !row.pinned;
    final ok = next ? '已置顶' : '已取消置顶';
    if (row.kind == ThreadRailRowKind.native) {
      final actions = native.actions;
      if (actions == null) return Future.value();
      return writes.run(row.key, source: ActionSource.dshSession, lockKey: 'native/${row.key}', okText: ok, call: () => actions.pin(row.key, pinned: next));
    }
    return writes.run(row.key,
        source: ActionSource.orkest, lockKey: 'room/${row.key}', okText: ok, call: () => slot.call((api) => api.setRoomPinned(row.key, next)).then(replyOf));
  }

  Future<RowReply?> rename(String roomId, String title) => writes.run(roomId,
      source: ActionSource.orkest, lockKey: 'room/$roomId', okText: '已重命名', call: () => slot.call((api) => api.renameRoom(roomId, title)).then(replyOf));

  /// 已结束的 Orkest 会话归档；dsh 会话归档（回 `session-active` 时不写结果行，交给界面问「停止并归档」）。
  Future<RowReply?> archive(ThreadRailRow row, {bool stopActivity = false}) {
    if (row.kind == ThreadRailRowKind.native) {
      final actions = native.actions;
      if (actions == null) return Future.value();
      return writes.run(row.key,
          source: ActionSource.dshSession,
          lockKey: 'native/${row.key}',
          okText: stopActivity ? '已停止并归档' : '已归档',
          call: () => actions.archive(row.key, stopActivity: stopActivity),
          intercept: (r) => r.code == sessionActiveCode && !stopActivity);
    }
    return writes.run(row.key,
        source: ActionSource.orkest, lockKey: 'room/${row.key}', okText: '已归档', call: () => slot.call((api) => api.archiveRoom(row.key)).then(replyOf));
  }

  /// 归档视图的「恢复」：按 [plan]（`task` 的确认由界面先问）。
  Future<RowReply?> restore(ThreadRailRow row, RestorePlan plan) {
    switch (plan) {
      case RestoreNative():
        final actions = native.actions;
        if (actions == null) return Future.value();
        return writes.run(row.key, source: ActionSource.dshSession, lockKey: 'native/${row.key}', okText: '已恢复', call: () => actions.unarchive(row.key));
      case RestoreRoom():
        return writes.run(row.key,
            source: ActionSource.orkest, lockKey: 'room/${row.key}', okText: '已恢复', call: () => slot.call((api) => api.restoreRoom(row.key)).then(replyOf));
      case RestoreTask(:final taskId):
        final key = newIdempotencyKey();
        return writes.run(row.key,
            source: ActionSource.orkest,
            lockKey: 'task/$taskId',
            okText: '已恢复任务',
            call: () => slot.call((api) => api.restoreTask(taskId: taskId, idempotencyKey: key)).then(replyOf));
      case RestoreError(:final message):
        writes.note(row.key, RowResult(RowResultState.bad, message));
        return Future.value();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _rows = const [];
    _loaded = false;
    _liveRows = const [];
    writes.dispose();
    slot.state.removeListener(_onConnection);
    native.removeListener(notifyListeners);
    native.dispose();
    unawaited(_sub.cancel());
    super.dispose();
  }
}
