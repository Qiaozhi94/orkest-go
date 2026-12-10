// 移植自 Orkest `packages/core-ui/src/client/views/rail/rail-view-state.ts`（Orkest commit 50607004；F038 T010）。
//
// 任务面与会话面两个左栏共用的视图状态与排序：更新时间倒序（缺省）；创建时间倒序、缺创建时间的排末尾（AC-004）；同值按稳定键。
// 本机记忆（`readRailSort` / `writeRailSort`，localStorage）不移植——App 自己决定存哪里。
// 必须与 test/orkest/fixtures/web/{task-rail,thread-rail}.json 同步（lockstep）：web 改了排序，夹具变红，这里跟着改。
import 'js_compat.dart';

/// 排序方式（wire 值 `updated` / `created`）。
enum RailSort {
  updated('updated'),
  created('created');

  const RailSort(this.wire);
  final String wire;

  /// 读 wire 值；不认识的按缺省 `updated`（与 web `readRailSort` 的坏值处理一致）。
  static RailSort parse(Object? wire) => wire == 'created' ? RailSort.created : RailSort.updated;
}

/// 左栏视图状态：排序 + 是否在归档视图。
class RailViewState {
  const RailViewState({this.sort = RailSort.updated, this.archived = false});
  final RailSort sort;
  final bool archived;
}

/// web `DEFAULT_RAIL_VIEW`。
const defaultRailView = RailViewState();

/// 排序要读的行字段：稳定 id（同值时确定性次序）、最近活动时刻、创建时刻（null = 未知）。
typedef RailSortKeys = ({String key, String lastActivityAt, String? createdAt});

int _cmpDesc(String a, String b) => a.compareTo(b) < 0 ? 1 : a.compareTo(b) > 0 ? -1 : 0;
int _cmpKey(String a, String b) => a.compareTo(b).sign;

/// web `sortRailRows`：返回新列表，不改原列表。比较用 UTF-16 码元（web 用 `<` / `>`，同一语义）。
List<T> sortRailRows<T>(Iterable<T> rows, RailSort sort, RailSortKeys Function(T row) keysOf) {
  if (sort == RailSort.updated) {
    return stableSorted(rows, (a, b) {
      final ka = keysOf(a), kb = keysOf(b);
      final d = _cmpDesc(ka.lastActivityAt, kb.lastActivityAt);
      return d != 0 ? d : _cmpKey(ka.key, kb.key);
    });
  }
  return stableSorted(rows, (a, b) {
    final ka = keysOf(a), kb = keysOf(b);
    final aUnknown = ka.createdAt == null, bUnknown = kb.createdAt == null;
    if (aUnknown || bUnknown) return aUnknown && bUnknown ? _cmpKey(ka.key, kb.key) : aUnknown ? 1 : -1;
    final d = _cmpDesc(ka.createdAt!, kb.createdAt!);
    return d != 0 ? d : _cmpKey(ka.key, kb.key);
  });
}
