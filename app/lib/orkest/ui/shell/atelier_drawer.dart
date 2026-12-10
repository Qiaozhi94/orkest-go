// F044 T062（用户 2026-12-05：以 dsh-go 为底做减法与局部替换）：Orkest 在 dsh-go 抽屉里的列表与筛选。
//
// 只换数据：行、文件夹、日期分组、筛选胶囊都是 dsh-go 的组件（`SessionTile`、`DrawerFolderHeader`、`DrawerEyebrow`、
// `CapsuleChoiceChip`），排布与 dsh-go 的对话列表相同：置顶 → 项目（文件夹）→ 今天 / 昨天 / 本周 / 更早。
// 任务与独立会话（含通过成员判定的 dsh 会话）合在一条列表里；「待确认」= 收件箱里等你处理的事（IR-001）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../state/drawer_view_state.dart' show DrawerFolder, SessionDay, sessionDayLabels, sessionDayOf;
import '../../../state/session_attention_state.dart' show PendingKind;
import '../../../ui/common/capsule_chip.dart';
import '../../../ui/common/empty_view.dart';
import '../../../ui/shell/drawer/folder_header.dart';
import '../../../ui/shell/drawer/session_tile.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../state/current_host.dart';
import '../../state/inbox.dart';
import '../../state/task_list.dart' show batchAllMinTasks;
import '../../web_models/rail_sort.dart';
import '../../web_models/thread_rail.dart';
import '../adaptive/nav_state.dart';
import '../navigation.dart';
import '../pages/inbox_cards.dart' show runBatch, watchLabel;
import '../pages/room_entry.dart' show openDshSession;
import 'native_lease.dart';
import '../rows/row_actions.dart';

enum OrkestDrawerFilter {
  all('全部'),
  running('运行中'),
  pending('待确认');

  const OrkestDrawerFilter(this.label);
  final String label;
}

/// 抽屉的本机状态：当前筛选、收起的项目文件夹。
class OrkestDrawerState extends ChangeNotifier {
  OrkestDrawerFilter _filter = OrkestDrawerFilter.all;
  final Set<String> _collapsed = {};

  OrkestDrawerFilter get filter => _filter;
  set filter(OrkestDrawerFilter f) {
    if (f == _filter) return;
    _filter = f;
    notifyListeners();
  }

  /// 各筛选的列表滚到哪里：侧栏折成窄条再展开、窄屏抽屉与宽屏侧栏互换时列表是新建的，从这里接着（AC-024）。
  final Map<OrkestDrawerFilter, double> _offsets = {};
  double offsetOf(OrkestDrawerFilter f) => _offsets[f] ?? 0;
  void rememberOffset(OrkestDrawerFilter f, double px) => _offsets[f] = px;

  bool collapsed(String projectId) => _collapsed.contains(projectId);
  void toggle(String projectId) {
    if (!_collapsed.remove(projectId)) _collapsed.add(projectId);
    notifyListeners();
  }
}

/// 列表里的一行：任务、独立会话或 dsh 会话。
class DrawerRow {
  const DrawerRow({
    required this.id,
    required this.title,
    required this.at,
    required this.selection,
    required this.surface,
    this.projectId,
    this.projectTitle,
    this.pinned = false,
    this.running = false,
    this.pending,
    this.task,
    this.session,
  });

  final String id;
  final String title;
  final DateTime at;
  final NavSelection selection;
  final Surface surface;
  final String? projectId;
  final String? projectTitle;
  final bool pinned;
  final bool running;
  final PendingKind? pending;

  /// 长按的行菜单用：任务行的原始数据，或会话行（独立会话 / dsh 会话）。
  final Map<String, Object?>? task;
  final ThreadRailRow? session;
}

DateTime _time(String? iso) => DateTime.tryParse(iso ?? '')?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0);

PendingKind? _taskPending(Map<String, Object?> r) => switch (r['status']) {
      'waiting_approval' => PendingKind.approval,
      'waiting_input' => PendingKind.question,
      _ when r['needsAttention'] == true && r['status'] != 'failed' => PendingKind.approval,
      _ => null,
    };

/// 当前 Host 的任务与独立会话，合成抽屉的行（不含已归档）。
List<DrawerRow> drawerRowsOf(CurrentHost current) {
  final lists = current.lists;
  if (lists == null) return const [];
  // 「列表选项」的排序（任务与会话同一个）：按创建时间时行的时刻与日期分组都取创建时间。
  final created = lists.tasks.sort == RailSort.created;
  final rows = <DrawerRow>[];
  for (final r in lists.tasks.rows) {
    if (r['lifecycle'] == 'archived') continue;
    final roomId = r['roomId'] as String?;
    final taskId = r['taskId'] as String;
    final title = (r['title'] as String?) ?? '';
    rows.add(DrawerRow(
      id: 'task:$taskId',
      title: title,
      at: _time(r[created ? 'createdAt' : 'lastActivityAt'] as String?),
      selection: RoomSelection(roomId ?? '', title: title, rowKey: 'task-row:$taskId'),
      surface: Surface.tasks,
      projectId: r['projectId'] as String?,
      projectTitle: r['projectTitle'] as String?,
      pinned: r['pinned'] == true,
      running: r['status'] == 'running',
      pending: _taskPending(r),
      task: r,
    ));
  }
  for (final section in lists.rooms.model.sections) {
    for (final r in section.rows) {
      // 「已归档」页开着时会话模型切在归档视图上：归档的不进抽屉。
      if (r.archiveReason != null || rows.any((x) => x.id == 'room:${r.key}')) continue;
      final native = r.kind == ThreadRailRowKind.native;
      rows.add(DrawerRow(
        id: 'room:${r.key}',
        title: r.title,
        at: _time(created ? r.createdAt : r.lastActivityAt),
        selection: native
            ? DshSelection(r.key, title: r.title, rowKey: 'session-row:${r.key}')
            : RoomSelection(r.key, title: r.title, rowKey: 'session-row:${r.key}'),
        surface: Surface.sessions,
        projectId: r.projectId,
        projectTitle: r.projectTitle,
        pinned: r.pinned,
        running: r.running == true,
        session: r,
      ));
    }
  }
  rows.sort((a, b) => b.at.compareTo(a.at));
  return rows;
}

/// 筛选胶囊（dsh-go `DrawerFilterBar` 的排布）：全部 / 运行中 / 待确认 N。
class OrkestDrawerFilters extends StatelessWidget {
  const OrkestDrawerFilters({super.key, required this.state, required this.current});

  final OrkestDrawerState state;
  final CurrentHost current;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([state, current, ?current.inbox]),
      builder: (context, _) {
        final need = current.inbox?.needCount ?? 0;
        String label(OrkestDrawerFilter f) => f == OrkestDrawerFilter.pending && need > 0 ? '${f.label} $need' : f.label;
        return Theme(
          data: theme.copyWith(canvasColor: Colors.transparent),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
            child: Row(
              children: [
                for (final (i, f) in OrkestDrawerFilter.values.indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  CapsuleChoiceChip(
                    key: Key('drawer-filter:${f.name}'),
                    label: label(f),
                    selected: f == state.filter,
                    onSelected: () => state.filter = f,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 抽屉列表：固定的「项目」「运行时」两行，然后置顶 → 项目文件夹 → 按日期分组（dsh-go 的对话列表排布）。
class OrkestDrawerList extends StatelessWidget {
  const OrkestDrawerList({
    super.key,
    required this.state,
    required this.current,
    required this.nav,
    required this.onClose,
    this.now,
  });

  final OrkestDrawerState state;
  final CurrentHost current;
  final NavState nav;
  final VoidCallback onClose;
  final DateTime? now;

  static const padding = EdgeInsets.fromLTRB(10, 4, 10, 16);

  @override
  Widget build(BuildContext context) => NativeLease(current: current, child: _list(context));

  Widget _list(BuildContext context) {
    final lists = current.lists;
    return ListenableBuilder(
      listenable: Listenable.merge([state, nav, current, ?current.inbox, ?lists?.tasks, ?lists?.rooms]),
      builder: (context, _) {
        final children = switch (state.filter) {
          OrkestDrawerFilter.pending => _pending(context),
          OrkestDrawerFilter.running => _running(context),
          OrkestDrawerFilter.all => _all(context),
        };
        return _RememberedList(key: ValueKey(state.filter), state: state, filter: state.filter, children: children);
      },
    );
  }

  bool _isCurrent(DrawerRow r) {
    final sel = nav.current;
    return switch ((sel, r.selection)) {
      (RoomSelection(:final roomId), RoomSelection(roomId: final id)) => roomId == id && roomId.isNotEmpty,
      (DshSelection(:final sessionId), DshSelection(sessionId: final id)) => sessionId == id,
      _ => false,
    };
  }

  void _open(NavSelection sel, Surface surface, [BuildContext? context]) {
    // dsh 会话先用最新清单重判（FR-016、#39）：不通过时写明原因、抽屉留在原处。
    if (sel is DshSelection && context != null) {
      unawaited(openDshSession(context, sel.sessionId, sel.title, rowKey: sel.rowKey).then((opened) {
        if (opened) onClose();
      }));
      return;
    }
    nav.select(surface, sel);
    onClose();
  }

  Widget _tile(DrawerRow r, {bool inFolder = false}) => Builder(builder: (context) => SessionTile(
        key: Key('drawer-row:${r.id}'),
        title: r.title.isEmpty ? '未命名' : r.title,
        running: r.running,
        pending: r.pending,
        pinned: inFolder && r.pinned,
        indent: inFolder ? SessionTile.folderIndent : 0,
        current: _isCurrent(r),
        onTap: () => _open(r.selection, r.surface, context),
        // 长按：行菜单（置顶 / 重命名 / 归档），与旧外壳任务面 / 会话面的「⋯」同一套（T063）。
        onLongPress: _menuOf(context, r),
      ));

  VoidCallback? _menuOf(BuildContext context, DrawerRow r) {
    final lists = current.lists;
    if (lists == null) return null;
    if (r.task case final row?) return () => unawaited(taskRowMenu(context, lists.tasks, row));
    if (r.session case final row? when sessionRowHasMenu(lists.rooms, row)) return () => unawaited(sessionRowMenu(context, lists.rooms, row));
    return null;
  }

  List<Widget> _all(BuildContext context) {
    final rows = drawerRowsOf(current);
    final out = <Widget>[
      _FixedRow(key: const Key('drawer-projects'), icon: AppIcons.folder, title: '项目', onTap: () => _surface(Surface.project)),
      _FixedRow(key: const Key('drawer-runtime'), icon: AppIcons.engine, title: '运行时', onTap: () => _surface(Surface.runtime)),
      // dsh 会话清单读不出 / 成员判定不可用时的说明（原会话面顶部那一条）。
      if (current.lists?.rooms.notice case final notice?)
        Padding(
          key: const Key('native-notice'),
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(notice.text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
        ),
    ];
    if (rows.isEmpty) {
      out.add(_empty(AppIcons.todo, current.lists == null ? '正在读取任务…' : '还没有任务'));
      return out;
    }
    final pinned = rows.where((r) => r.pinned).toList();
    if (pinned.isNotEmpty) {
      out.add(const DrawerEyebrow('置顶', key: ValueKey('pinned-label')));
      out.addAll(pinned.map(_tile));
    }
    final rest = rows.where((r) => !r.pinned).toList();
    final projects = <String, List<DrawerRow>>{};
    final titles = <String, String>{};
    for (final r in rest) {
      final id = r.projectId;
      if (id == null) continue;
      projects.putIfAbsent(id, () => []).add(r);
      titles[id] = r.projectTitle ?? titles[id] ?? '项目';
    }
    if (projects.isNotEmpty) {
      out.add(const DrawerEyebrow('项目', key: ValueKey('folders-label')));
      for (final MapEntry(key: id, value: items) in projects.entries) {
        final folder = DrawerFolder(id: id, name: titles[id]!, collapsed: state.collapsed(id));
        out.add(DrawerFolderHeader(
          key: ValueKey('folder-$id'),
          folder: folder,
          count: items.length,
          onTap: () => state.toggle(id),
          onLongPress: () => _surface(Surface.project),
        ));
        out.add(DrawerFolderBody(
          key: ValueKey('folder-body-$id'),
          open: !folder.collapsed,
          childrenBuilder: () => [for (final r in items) _tile(r, inFolder: true)],
        ));
      }
    }
    final today = now ?? DateTime.now();
    SessionDay? day;
    for (final r in rest.where((r) => r.projectId == null)) {
      final d = sessionDayOf(r.at, today);
      if (d != day) {
        day = d;
        out.add(DrawerEyebrow(sessionDayLabels[d]!, key: ValueKey('day-${d.name}')));
      }
      out.add(_tile(r));
    }
    return out;
  }

  List<Widget> _running(BuildContext context) {
    final rows = drawerRowsOf(current).where((r) => r.running).toList();
    if (rows.isEmpty) return [_empty(AppIcons.running, '没有在跑的任务')];
    return rows.map(_tile).toList();
  }

  List<Widget> _pending(BuildContext context) {
    final inbox = current.inbox;
    final items = inbox?.need ?? const <InboxItem>[];
    if (items.isEmpty) return [_empty(AppIcons.toConfirm, inbox == null ? '正在读取…' : '没有等你确认的事')];
    final approvals = items.where((i) => i.approval != null).length;
    return [
      // 跨任务「全部允许」（原收件箱 / 任务面的批量条，≥ 2 条审批时）：预览、逐项确认照旧。
      if (inbox != null && approvals >= batchAllMinTasks)
        _FixedRow(
          key: const Key('drawer-batch-allow'),
          icon: AppIcons.completed,
          title: '全部允许 $approvals',
          onTap: () => unawaited(runBatch(context, inbox)),
        ),
      for (final i in items)
        SessionTile(
          key: Key('drawer-inbox:${i.id}'),
          title: [if (i.title.isNotEmpty) i.title, if (i.member.isNotEmpty) i.member].join(' · '),
          running: false,
          pending: i.id.startsWith('i:') ? PendingKind.question : PendingKind.approval,
          current: switch (nav.current) {
            InboxSelection(:final itemId) => itemId == i.id,
            _ => false,
          },
          onTap: () => _open(InboxSelection(i.id, answer: i.id.startsWith('i:')), Surface.inbox),
          onLongPress: null,
        ),
      ..._watch(context),
    ];
  }

  /// 「需要留意」（原收件箱下半：失败 / 无法确认 / 协调失败等，手机上不处理）：点开所在 Room。
  List<Widget> _watch(BuildContext context) {
    final items = current.inbox?.watch ?? const <InboxItem>[];
    if (items.isEmpty) return const [];
    return [
      const DrawerEyebrow('需要留意', key: ValueKey('watch-label')),
      for (final i in items)
        SessionTile(
          key: Key('drawer-watch:${i.id}'),
          title: [watchLabel[i.entry.code] ?? '等你决定', if (i.title.isNotEmpty) i.title].join(' · '),
          running: false,
          current: false,
          onTap: () => _open(RoomSelection(i.entry.roomId, title: i.title), Surface.tasks),
          onLongPress: null,
        ),
    ];
  }

  void _surface(Surface s) {
    nav.surface = s;
    onClose();
  }

  Widget _empty(IconData icon, String title) => Padding(
        key: const ValueKey('drawer-empty'),
        padding: const EdgeInsets.only(top: 56),
        child: EmptyView(compact: true, icon: icon, title: title),
      );
}

/// 列表上方的固定入口（dsh-go 抽屉里「DS Bot」那一行的样子：20 的字形在 20 的文字线上、44 高）。
class _FixedRow extends StatelessWidget {
  const _FixedRow({super.key, required this.icon, required this.title, required this.onTap});

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        customBorder: Squircle.border(AppShape.md),
        child: SizedBox(
          height: SessionTile.height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(children: [
              Icon(icon, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.4, color: scheme.onSurface, fontWeight: FontWeight.w500),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 抽屉列表：滚动位置记在 [OrkestDrawerState] 里，列表重建（换布局）后从记下的位置开始。
class _RememberedList extends StatefulWidget {
  const _RememberedList({super.key, required this.state, required this.filter, required this.children});
  final OrkestDrawerState state;
  final OrkestDrawerFilter filter;
  final List<Widget> children;

  @override
  State<_RememberedList> createState() => _RememberedListState();
}

class _RememberedListState extends State<_RememberedList> {
  late final ScrollController _scroll = ScrollController(initialScrollOffset: widget.state.offsetOf(widget.filter))
    ..addListener(() => widget.state.rememberOffset(widget.filter, _scroll.offset));

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ListView(controller: _scroll, padding: OrkestDrawerList.padding, children: widget.children);
}
