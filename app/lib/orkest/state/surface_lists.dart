// 任务面与会话面的模型（F044 T033），随当前 Host 槽重建（CurrentHost 持有，切换 Host 时整组销毁）。
// 排序选择记在本机（design §5「任务面」：与 web 记在 localStorage 同义），重启 App 后沿用。
import 'dart:convert';

import '../app/services.dart';
import '../security/action_policy.dart';
import '../security/cache.dart';
import '../web_models/rail_sort.dart';
import 'host_registry.dart';
import 'room_list.dart';
import 'task_list.dart';

const railSortPrefKey = 'rail-sort';

class SurfaceLists {
  SurfaceLists(HostSlot slot, ActionPolicy policy, {ListCache? cache, int Function()? now, KeyValueStore? prefs})
      : tasks = TaskListModel(slot, policy, cache: cache, now: now),
        rooms = RoomListModel(slot, policy, cache: cache, now: now),
        _prefs = prefs {
    if (prefs != null) _restore(prefs);
  }
  final TaskListModel tasks;
  final RoomListModel rooms;
  final KeyValueStore? _prefs;
  bool _disposed = false;
  RailSort? _savedTasks;
  RailSort? _savedRooms;

  static RailSort? _parse(Object? v) => RailSort.values.where((s) => s.name == v).firstOrNull;

  Future<void> _restore(KeyValueStore prefs) async {
    try {
      final text = await prefs.read(railSortPrefKey);
      if (_disposed || text == null) return;
      final j = jsonDecode(text) as Map<String, Object?>;
      _savedTasks = _parse(j['tasks']);
      _savedRooms = _parse(j['rooms']);
      // 读回之前用户已经改过的，以用户为准。
      if (_savedTasks != null && tasks.sort == RailSort.values.first) tasks.sort = _savedTasks!;
      if (_savedRooms != null && rooms.sort == RailSort.values.first) rooms.sort = _savedRooms!;
    } on Object {
      // 偏好文件坏了：按缺省排序，下次改选时覆盖。
    } finally {
      _savedTasks ??= tasks.sort;
      _savedRooms ??= rooms.sort;
      if (!_disposed) {
        tasks.addListener(_save);
        rooms.addListener(_save);
      }
    }
  }

  void _save() {
    if (tasks.sort == _savedTasks && rooms.sort == _savedRooms) return;
    _savedTasks = tasks.sort;
    _savedRooms = rooms.sort;
    _prefs?.write(railSortPrefKey, jsonEncode({'tasks': tasks.sort.name, 'rooms': rooms.sort.name}));
  }

  void dispose() {
    _disposed = true;
    tasks.removeListener(_save);
    rooms.removeListener(_save);
    tasks.dispose();
    rooms.dispose();
  }
}
