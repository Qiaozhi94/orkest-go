// 抽屉里长按任务 / 会话的行菜单（F044 T063）：条目与写入沿用旧外壳任务面 / 会话面的 `_menu`（web `rowMenuOf` / `rowControlsOf`），
// 只把行内改名换成 dsh-go 抽屉同一个改名对话框（`showTextPrompt`）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/common/app_sheet.dart' show SheetGroup, SheetHeader, showAppSheet;
import '../../../ui/theme/app_icons.dart';
import '../../../ui/workspace/text_prompt.dart';
import '../../state/dsh_source.dart';
import '../../state/room_list.dart';
import '../../state/row_writes.dart';
import '../../state/task_list.dart';
import '../../web_models/native_model.dart';
import '../../web_models/thread_rail.dart';
import 'row_menu.dart';

/// 任务行：置顶 / 重命名 / 归档或恢复（打标签、删除置灰写归属）。
Future<void> taskRowMenu(BuildContext context, TaskListModel model, Map<String, Object?> row) async {
  final id = row['taskId'] as String;
  final key = row['key'] as String?;
  final title = '${key == null ? '' : '$key '}${row['title'] ?? ''}';
  final messenger = ScaffoldMessenger.maybeOf(context);
  final pick = await _sheet(context, title: title, items: taskMenuOf(row, blocked: model.writes.blocked));
  if (!context.mounted) return;
  switch (pick) {
    case 'pinned':
      unawaited(reportRowWrite(messenger, model.writes, id, model.setPinned(row)));
    case 'rename':
      final next = await _askTitle(context, row['title'] as String? ?? '', allowEmpty: true);
      if (next != null) unawaited(reportRowWrite(messenger, model.writes, id, model.rename(id, next)));
    case 'archive':
      if (row['lifecycle'] == 'archived') {
        unawaited(reportRowWrite(messenger, model.writes, id, model.restore(id)));
      } else {
        // 弹层自己处理预览、scope_changed 与 stop_failed；成功后说一声「已归档」（行等推送才移走）。
        if (await showArchiveTaskSheet(context, model: model, row: row)) _announce(messenger, model.writes, id);
      }
  }
}

/// 会话行（独立会话与 dsh 会话）：置顶 / 重命名（仅独立会话）/ 归档；没有可做的就不弹。返回是否有菜单。
bool sessionRowHasMenu(RoomListModel model, ThreadRailRow row) {
  final c = model.controlsOf(row);
  return c.pin != 'none' || c.archive;
}

Future<void> sessionRowMenu(BuildContext context, RoomListModel model, ThreadRailRow row) async {
  final items = sessionMenuOf(row, model.controlsOf(row), blocked: model.writes.blocked, nativeWritable: model.native.actions != null);
  if (items.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final pick = await _sheet(context, title: row.title, items: items);
  if (!context.mounted) return;
  switch (pick) {
    case 'pin':
      unawaited(reportRowWrite(messenger, model.writes, row.key, model.setPinned(row)));
    case 'rename':
      final next = await _askTitle(context, row.title);
      if (next != null) unawaited(reportRowWrite(messenger, model.writes, row.key, model.rename(row.key, next)));
    case 'archive':
      final reply = await reportRowWrite(messenger, model.writes, row.key, model.archive(row));
      if (!context.mounted) return;
      if (reply is RowRefused && reply.code == sessionActiveCode) {
        final go = await showConfirmSheet(context, key: const Key('confirm:stop-archive'), title: '这个会话正在运行', text: NativeCopy.archiveActive, ok: '停止并归档');
        if (go) unawaited(reportRowWrite(messenger, model.writes, row.key, model.archive(row, stopActivity: true)));
      }
  }
}

/// 写完把结果（成功 / 拒绝原因 / 未送达）用 SnackBar 说一声：抽屉里没有旧列表行下的结果行，dsh-go 抽屉的操作也是这样回报。
Future<RowReply?> reportRowWrite(ScaffoldMessengerState? messenger, RowWrites writes, String id, Future<RowReply?> write) async {
  final reply = await write;
  _announce(messenger, writes, id);
  return reply;
}

void _announce(ScaffoldMessengerState? messenger, RowWrites writes, String id) {
  final r = writes.results[id];
  if (messenger != null && r != null && r.state != RowResultState.sending) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(key: Key('row-result:$id'), content: Text(r.text), persist: false));
  }
}

/// [allowEmpty]：任务留空 = 回到目标首行（FR-018，提交空标题）；会话留空不提交。
Future<String?> _askTitle(BuildContext context, String initial, {bool allowEmpty = false}) async {
  final next = await showTextPrompt(
    context,
    title: '重命名',
    initial: initial,
    hint: '标题',
    caption: allowEmpty ? '留空 = 用目标首行' : null,
    maxLength: 80,
  );
  final t = next?.trim();
  if (t == null || t == initial) return null;
  return t.isEmpty && !allowEmpty ? null : t;
}

/// 行菜单弹层：与 dsh-go 抽屉里长按对话的弹层同一套（`showAppSheet` + `SheetHeader` + `SheetGroup`，每项带图标）；
/// 返回选中项的 id（点置灰项不返回、零请求）。
Future<String?> _sheet(BuildContext context, {required String title, required List<MenuItemSpec> items}) => showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(key: const Key('row-menu'), mainAxisSize: MainAxisSize.min, children: [
            SheetHeader(title),
            SheetGroup(children: [
              for (final i in items)
                ListTile(
                  key: Key('menu-item:${i.id}'),
                  enabled: i.disabledReason == null,
                  leading: Icon(_iconOf(i.id), color: i.danger && i.disabledReason == null ? Theme.of(sheet).colorScheme.error : null),
                  title: Text(i.label, style: i.danger && i.disabledReason == null ? TextStyle(color: Theme.of(sheet).colorScheme.error) : null),
                  subtitle: i.disabledReason == null ? null : Text(i.disabledReason!),
                  onTap: () => Navigator.pop(sheet, i.id),
                ),
            ]),
          ]),
        ),
      ),
    );

IconData _iconOf(String id) => switch (id) {
      'pin' || 'pinned' => AppIcons.pin,
      'rename' => AppIcons.rename,
      'archive' => AppIcons.archive,
      'delete' => AppIcons.delete,
      _ => AppIcons.more,
    };
