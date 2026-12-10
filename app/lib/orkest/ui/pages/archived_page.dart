// 抽屉「列表选项」（F044 T063）：dsh-go 抽屉搜索条右侧的同一个键与弹层——排序（最近更新 / 创建时间）+「已归档」；
// 「已归档」= 原任务面 / 会话面的归档视图：列出已归档的任务与 Orkest 会话，点开看，「恢复」照旧（会话按归档原因给恢复方式）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/common/app_sheet.dart' show SheetGroup, groupTitleStyle, showAppSheet;
import '../../../ui/common/empty_view.dart';
import '../../../ui/common/list_page_row.dart';
import '../../../ui/common/segmented_pill.dart';
import '../../../ui/common/sheet_title_bar.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../state/surface_lists.dart';
import '../../web_models/format.dart' show agoText;
import '../../web_models/rail_sort.dart';
import '../../web_models/surface_model.dart' show RestoreTask;
import '../../web_models/thread_rail.dart';
import '../adaptive/nav_scope.dart';
import '../navigation.dart';
import '../rows/row_actions.dart' show reportRowWrite;
import '../rows/row_menu.dart' show archiveReasonText, confirmRestoreTask, restoreLabelOf;
import 'room_entry.dart';

const _groupMargin = EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12);

/// 「列表」弹层：排序即时生效（任务与会话同一个排序，存偏好照旧），点「已归档」推出 [ArchivedPage]。
Future<void> openListOptions(BuildContext context, SurfaceLists lists, {required VoidCallback onClose, required NavigatorState? navigator}) async {
  final archived = await showAppSheet<bool>(context, builder: (_) => _ListSheet(lists: lists));
  if (archived != true) return;
  onClose();
  unawaited(navigator?.push(MaterialPageRoute<void>(builder: (_) => ArchivedPage(lists: lists))));
}

class _ListSheet extends StatelessWidget {
  const _ListSheet({required this.lists});
  final SurfaceLists lists;
  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: lists.tasks,
          builder: (context, _) => Column(key: const Key('list-options'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SheetTitleBar('列表'),
            Padding(
              padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 8, 0, SheetTitleBar.inset, 8),
              child: Semantics(header: true, child: Text('排序', style: groupTitleStyle(context))),
            ),
            Padding(
              padding: _groupMargin.copyWith(bottom: 16),
              child: SegmentedPill<RailSort>(
                key: const Key('list-sort'),
                segments: const [PillSegment(RailSort.updated, '最近更新'), PillSegment(RailSort.created, '创建时间')],
                selected: lists.tasks.sort,
                onChanged: (s) {
                  lists.tasks.sort = s;
                  lists.rooms.sort = s;
                },
              ),
            ),
            SheetGroup(margin: _groupMargin, children: [
              ListPageRow(
                key: const Key('list-archived'),
                icon: AppIcons.archive,
                title: '已归档',
                onTap: () => Navigator.of(context).pop(true),
              ),
            ]),
            const SizedBox(height: 4),
          ]),
        ),
      );
}

/// 已归档的任务、Orkest 会话与 dsh 会话（原会话面的「已归档」开关同样列 dsh 会话，AC-020）。会话的归档视图借列表模型的 `archived`（与旧会话面同一个开关），离开时关回去。
class ArchivedPage extends StatefulWidget {
  const ArchivedPage({super.key, required this.lists});
  final SurfaceLists lists;
  @override
  State<ArchivedPage> createState() => _ArchivedPageState();
}

class _ArchivedPageState extends State<ArchivedPage> {
  @override
  void initState() {
    super.initState();
    // 切视图会通知抽屉里的列表：不在构建 / 卸载的同一步里做。
    final rooms = widget.lists.rooms;
    scheduleMicrotask(() {
      if (mounted) rooms.archived = true;
    });
  }

  @override
  void dispose() {
    final rooms = widget.lists.rooms;
    scheduleMicrotask(() => rooms.archived = false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lists = widget.lists;
    return ListenableBuilder(
      listenable: Listenable.merge([lists.tasks, lists.rooms, lists.tasks.slot.state]),
      builder: (context, _) {
        final blocked = lists.tasks.writes.blocked;
        // 顺序同 web 归档视图：按列表选项里的排序（最近更新 / 创建时间）。
        final tasks = sortRailRows(
          [for (final r in lists.tasks.rows) if (r['lifecycle'] == 'archived') r],
          lists.tasks.sort,
          (r) => (key: r['taskId'] as String, lastActivityAt: r['lastActivityAt'] as String? ?? '', createdAt: r['createdAt'] as String?),
        );
        final rooms = [
          for (final s in lists.rooms.model.sections)
            for (final r in s.rows)
              if (r.archiveReason != null) r,
        ];
        return AppPage.list(
          key: const Key('archived-page'),
          title: '已归档',
          children: [
            if (tasks.isEmpty && rooms.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 48), child: EmptyView(icon: AppIcons.archive, title: '没有归档的任务或会话')),
            if (tasks.isNotEmpty)
              ListPageCard(title: '任务', children: [for (final r in tasks) _task(context, r, blocked)]),
            if (tasks.isNotEmpty && rooms.isNotEmpty) const SizedBox(height: 16),
            if (rooms.isNotEmpty)
              ListPageCard(title: '会话', children: [for (final r in rooms) _room(context, r, blocked)]),
          ],
        );
      },
    );
  }

  Widget _task(BuildContext context, Map<String, Object?> row, String? blocked) {
    final lists = widget.lists;
    final id = row['taskId'] as String;
    final roomId = row['roomId'] as String?;
    final key = row['key'] as String?;
    final title = '${key == null ? '' : '$key '}${row['title'] ?? ''}';
    return ListPageRow(
      key: Key('archived-task:$id'),
      icon: AppIcons.archive,
      title: title,
      subtitle: '已归档 · ${agoText(row['lastActivityAt'] as String? ?? '', now: lists.tasks.now())}',
      chevron: false,
      trailing: TextButton(
        key: Key('row-restore:$id'),
        onPressed: blocked == null ? () => unawaited(reportRowWrite(ScaffoldMessenger.maybeOf(context), lists.tasks.writes, id, lists.tasks.restore(id))) : null,
        child: const Text('恢复'),
      ),
      onTap: roomId == null ? null : () => _go(context, () => openRoom(context, roomId, row['title'] as String? ?? '', rowKey: 'task-row:$id')),
    );
  }

  Widget _room(BuildContext context, ThreadRailRow row, String? blocked) {
    final rooms = widget.lists.rooms;
    final reason = row.archiveReason!;
    return ListPageRow(
      key: Key('archived-room:${row.key}'),
      icon: AppIcons.chat,
      title: row.title,
      subtitle: archiveReasonText[reason],
      chevron: false,
      trailing: TextButton(
        key: Key('row-restore:${row.key}'),
        onPressed: blocked == null
            ? () async {
                final messenger = ScaffoldMessenger.maybeOf(context);
                final plan = rooms.restorePlanFor(row);
                if (plan is RestoreTask && !await confirmRestoreTask(context, plan)) return;
                unawaited(reportRowWrite(messenger, rooms.writes, row.key, rooms.restore(row, plan)));
              }
            : null,
        child: Text(restoreLabelOf(reason)),
      ),
      // dsh 会话先用最新清单重判再打开（FR-016，与抽屉同一入口）。
      onTap: () => _go(
          context,
          row.kind == ThreadRailRowKind.native
              ? () => openDshSession(context, row.key, row.title, rowKey: 'session-row:${row.key}')
              : () => openRoom(context, row.key, row.title, surface: Surface.sessions, rowKey: 'session-row:${row.key}')),
    );
  }

  /// 在主壳之下：先收起本页，再在所在面里打开（同搜索页）。
  void _go(BuildContext context, VoidCallback open) {
    if (NavScope.navOf(context) != null) Navigator.of(context).pop();
    open();
  }
}

