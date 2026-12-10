// 任务行与会话行的行菜单（F044 T038，spec FR-018 / UX-002 / UX-003，design §2「行菜单」，交互稿 `taskMenu` / `sessionMenu` /
// `rowMenuSheet` / `windDownSheet` / `confirmSheet` / `renameRow` / `rowRes`）。
//
// 条目与顺序逐条取 web 移植的 `rowMenuOf`（任务行）与 `rowControlsOf`（会话行）；手机只把下拉菜单换成底部弹层。置灰项写明归属、
// 点了零请求；连接不在 live 时写条目置灰并写原因（交互稿 LOCKED）。归档任务的确认弹层照 web `wind-down-dialog.tsx`：打开即预览、
// 带指纹与本次打开的幂等键确认、`scope_changed` 重新预览换新键、`stop_failed` 就地写明、停止进行中不能关。
import 'dart:async';

import 'package:dsh_app/ui/common/app_sheet.dart';
import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../api/orkest_api.dart';
import '../../api/remote_channel.dart';
import '../../security/action_policy.dart';
import '../../state/dsh_source.dart';
import '../../state/host_registry.dart';
import '../../state/row_writes.dart';
import '../../state/task_list.dart';
import '../../state/wind_down.dart';
import '../../web_models/row_menu.dart';
import '../../web_models/surface_model.dart';
import '../../web_models/thread_rail.dart';
import '../style.dart';

/// 弹层里的一项。
class MenuItemSpec {
  const MenuItemSpec(this.id, this.label, {this.disabledReason, this.danger = false, this.separatorBefore = false});

  /// `pinned` / `tag` / `rename` / `archive` / `delete`（任务行，同 `RowMenuAction`）或 `pin` / `rename` / `archive`（会话行）。
  final String id;
  final String label;

  /// 置灰的原因（归属或连接状态）；null = 可点。
  final String? disabledReason;
  final bool danger;
  final bool separatorBefore;
}

/// 任务行菜单 = web `rowMenuOf`；写条目（置顶 / 重命名 / 归档或恢复）在 [blocked] 时置灰并写原因，打标签 / 删除照旧写各自的归属。
List<MenuItemSpec> taskMenuOf(Map<String, Object?> row, {String? blocked}) => [
      for (final e in rowMenuOf(row))
        MenuItemSpec(
          e.id.name,
          e.label,
          disabledReason: e.disabledReason ?? blocked,
          danger: e.danger == true,
          separatorBefore: e.separatorBefore == true,
        ),
    ];

/// dsh 会话的写还不能用时（来源没有 [DshSessionActions]）的置灰原因。
const nativeActionsUnavailable = 'dsh 会话服务未就绪';

/// 会话行菜单 = web `rowControlsOf`（+ Orkest 会话的「重命名」，web `ThreadRowMenu.onRename`）：置顶（置顶能力缺席时置灰）、
/// 重命名（只 Orkest 会话）、归档（已结束的 Orkest 会话、dsh 会话）。归档视图的行（`pin = none`）没有菜单，只给行上「恢复」。
List<MenuItemSpec> sessionMenuOf(ThreadRailRow row, RowControls controls, {String? blocked, bool nativeWritable = true}) {
  final native = row.kind == ThreadRailRowKind.native;
  final nativeBlocked = native && !nativeWritable ? nativeActionsUnavailable : null;
  return [
    if (controls.pin != 'none')
      MenuItemSpec('pin', row.pinned ? '取消置顶' : '置顶', disabledReason: controls.pin == 'unavailable' ? nativeActionsUnavailable : blocked),
    if (!native && controls.pin != 'none') MenuItemSpec('rename', '重命名', disabledReason: blocked),
    if (controls.archive) MenuItemSpec('archive', '归档', disabledReason: nativeBlocked ?? blocked),
  ];
}

/// 二次确认弹层（交互稿 `confirmSheet`）：返回是否确认。
Future<bool> showConfirmSheet(BuildContext context, {required String title, required String text, required String ok, Key? key}) async {
  final go = await showAppSheet<bool>(
    context,
    builder: (context) => SafeArea(
      child: Padding(
        key: key,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(text),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消'))),
            const SizedBox(width: 10),
            Expanded(child: FilledButton(key: const Key('confirm-ok'), onPressed: () => Navigator.of(context).pop(true), child: Text(ok))),
          ]),
        ]),
      ),
    ),
  );
  return go == true;
}

// ---------------------------------------------------------------- 归档任务（先停再关）

/// 打开归档确认弹层；成功（Host 接受）返回 true。弹层自己处理预览、`scope_changed` 与 `stop_failed`。
Future<bool> showArchiveTaskSheet(BuildContext context, {required TaskListModel model, required Map<String, Object?> row}) async {
  final done = await showAppSheet<bool>(
    context,
    isScrollControlled: true,
    // 归档确认自己有「取消」；进行中不许拖下或点背景关掉。
    dismissal: SheetDismissal.button,
    builder: (_) => WindDownSheet(model: model, taskId: row['taskId'] as String, name: (row['key'] as String?) ?? (row['title'] as String? ?? '')),
  );
  return done == true;
}

class WindDownSheet extends StatefulWidget {
  const WindDownSheet({super.key, required this.model, required this.taskId, required this.name});
  final TaskListModel model;
  final String taskId;
  final String name;

  @override
  State<WindDownSheet> createState() => _WindDownSheetState();
}

class _WindDownSheetState extends State<WindDownSheet> {
  WindDownPreview? _preview;
  String? _loadError;
  WindDownPhase _phase = WindDownPhase.preview;
  WindDownFailure? _failure;
  String? _notice;
  late int _now;

  /// 本次打开的幂等键；`scope_changed` 后换新键。
  String _key = newIdempotencyKey();

  HostSlot get _slot => widget.model.slot;

  @override
  void initState() {
    super.initState();
    _now = widget.model.now();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loadError = null);
    try {
      final out = await widget.model.previewArchive(widget.taskId);
      if (!mounted) return;
      setState(() {
        switch (out) {
          case Ok(:final value):
            _preview = value;
            _now = widget.model.now();
          case Rejected(:final rejection):
            _preview = null;
            _loadError = rejection.message;
        }
      });
    } on Object {
      if (mounted) setState(() => _loadError = rowUndelivered);
    }
  }

  void _close([bool done = false]) {
    if (_phase == WindDownPhase.stopping) return;
    Navigator.of(context).pop(done);
  }

  Future<void> _confirm() async {
    final p = _preview;
    if (p == null) return;
    if (_phase == WindDownPhase.failed) return _close();
    setState(() {
      _phase = WindDownPhase.stopping;
      _notice = null;
    });
    RowReply reply;
    try {
      reply = await widget.model.archive(widget.taskId, fingerprint: p.fingerprint, idempotencyKey: _key);
    } on ActionBlocked {
      reply = const RowRefused('undelivered', rowUndelivered);
    } on NotLive {
      reply = const RowRefused('undelivered', rowUndelivered);
    } on RemoteFailure {
      reply = const RowRefused('undelivered', rowUndelivered);
    }
    if (!mounted) return;
    switch (reply) {
      case RowOk():
        widget.model.writes.note(widget.taskId, const RowResult(RowResultState.ok, '已归档'));
        _phase = WindDownPhase.preview;
        Navigator.of(context).pop(true);
      case RowRefused r:
        final f = windDownFailureOf(r);
        if (f is ScopeChanged) {
          setState(() {
            _key = newIdempotencyKey();
            _phase = WindDownPhase.preview;
            _notice = f.text;
          });
          await _load();
          return;
        }
        setState(() {
          _failure = f;
          _phase = WindDownPhase.failed;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    final view = p == null ? null : windDownViewOf(name: widget.name, preview: p, now: _now, phase: _phase, failure: _failure);
    final blocked = writeBlockedLabel(_slot.state.value);
    final stopping = _phase == WindDownPhase.stopping;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12);
    final warn = TextStyle(color: AgColors.warning, fontSize: 12);
    return PopScope(
      canPop: !stopping,
      child: ListenableBuilder(
        listenable: _slot.state,
        builder: (context, _) => SafeArea(
          child: Padding(
            key: Key('wind-down:${_phase.name}'),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(view?.title ?? '归档任务 ${widget.name}？', style: Theme.of(context).textTheme.titleMedium)),
                IconButton(key: const Key('wind-down-close'), tooltip: '关闭', icon: const Icon(AppIcons.close, size: 18), onPressed: stopping ? null : _close),
              ]),
              if (view != null) Text(view.kind, style: muted),
              const SizedBox(height: 8),
              if (_loadError != null) Text(_loadError!, key: const Key('wind-down-error'), style: warn),
              if (view == null && _loadError == null) Text('正在读取在跑的成员…', style: muted),
              if (view != null) ...[
                if (_notice != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(_notice!, key: const Key('wind-down-notice'), style: warn)),
                Text(view.lead),
                if (view.members.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('在跑的成员', style: muted.copyWith(fontWeight: FontWeight.w600)),
                  for (final m in view.members)
                    Padding(
                      key: Key('wind-down-member:${m.id}'),
                      padding: const EdgeInsets.only(top: 4),
                      child: Text.rich(TextSpan(children: [
                        TextSpan(text: m.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                        TextSpan(text: '  ${m.mode}  ', style: muted),
                        TextSpan(text: m.note, style: m.warn ? warn : muted),
                      ])),
                    ),
                ],
                if (view.voids.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('将作废', style: muted.copyWith(fontWeight: FontWeight.w600)),
                  for (final v in view.voids) Text('· $v'),
                ],
                if (view.keep.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('保留', style: muted.copyWith(fontWeight: FontWeight.w600)),
                  for (final k in view.keep) Text('· $k', style: muted),
                ],
                if (view.failed != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(view.failed!, key: const Key('wind-down-failed'), style: warn)),
                if (view.confirm.title != null && view.confirm.disabled) Padding(padding: const EdgeInsets.only(top: 6), child: Text(view.confirm.title!, style: warn)),
              ],
              if (blocked != null && _phase != WindDownPhase.failed) Padding(padding: const EdgeInsets.only(top: 6), child: Text(blocked, style: warn)),
              const SizedBox(height: 16),
              Row(children: [
                if (_phase != WindDownPhase.failed) ...[
                  Expanded(child: OutlinedButton(key: const Key('wind-down-cancel'), onPressed: stopping ? null : _close, child: const Text('取消'))),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton(
                    key: const Key('wind-down-confirm'),
                    style: view?.confirm.danger == true ? FilledButton.styleFrom(backgroundColor: AgColors.danger) : null,
                    onPressed: view == null || view.confirm.disabled || (blocked != null && _phase != WindDownPhase.failed) ? null : () => unawaited(_confirm()),
                    child: Text(view?.confirm.label ?? '正在读取…'),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 归档视图里行上「恢复」的文案（交互稿：随任务归档的写「恢复任务」）。
String restoreLabelOf(ThreadArchiveReason reason) => reason == ThreadArchiveReason.task || reason == ThreadArchiveReason.both ? '恢复任务' : '恢复';

/// 归档视图里该行的原因字样（交互稿 ARCH_REASON）。
const archiveReasonText = {
  ThreadArchiveReason.room: '会话已归档',
  ThreadArchiveReason.task: '所属任务已归档',
  ThreadArchiveReason.both: '会话与任务都已归档',
  ThreadArchiveReason.native: 'dsh 会话已归档',
};

/// 恢复所属任务的确认（spec FR-018：随任务归档的确认后恢复整个任务）。
Future<bool> confirmRestoreTask(BuildContext context, RestoreTask plan) =>
    showConfirmSheet(context, key: const Key('confirm:restore-task'), title: '恢复所属任务？', text: plan.confirm, ok: '恢复任务');
