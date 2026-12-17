// 运行时面（AG-17，F044 T035，spec FR-017 / US-009 / AC-021 / UX-006）：web `views/runtime/` 的只读部分。
//
// 概览 = 本机一行 + 执行器（固定顺序 Claude Code → Codex → agy → dsh → OpenCode → zcode；状态与原因、版本、额度）+ 组合表
// （档次与来源、额度）；点执行器看详情：额度（读不出点一下看原因）、登录态、本机 / 成员用量、能力位、运行中。
// 额度一律经 `ui/format/quota.dart`（= web `quotaOf`）。只读：重新检查、改档次、换成员会话、刷新深度都不提供（留在桌面）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/common/list_page_row.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../api/orkest_api.dart';
import '../../state/host_registry.dart';
import '../../state/runtime.dart';
import '../../web_models/capability_copy.dart';
import '../../web_models/format.dart';
import '../adaptive/nav_scope.dart';
import '../adaptive/nav_state.dart';
import '../format/quota.dart';
import '../navigation.dart';
import '../style.dart';
import '../widgets/framed_page.dart';
import '../widgets/executor_mark.dart';

/// 执行器的固定顺序（spec Q-025 + F047 变更：agy 在 Codex 之后；外屏额度行同序）。不在表里的排在最后、按 Host 给的顺序。
const runtimeExecutorOrder = ['claude-code', 'codex', 'agy', dshNativeExecutorId, 'opencode', 'zcode'];

/// web core-domain `NATIVE_MEMBER_NOT_LOADED`。
const nativeMemberNotLoaded = 'dsh 成员执行器没有加载（插件行被停用或启动失败，原因见 dsh 启动日志）';

/// web contracts `CAP_LABELS`。
const capLabels = {
  'resume': '续接',
  'stream_events': '流式事件',
  'approvals': '审批转交',
  'approvals_active': '本机启用审批',
  'per_turn_model': '逐轮换模型',
  'per_turn_effort': '逐轮换深度',
  'structured_output': '结构化输出',
  'queue_followup': '排队追加',
  'steer_followup': '引导追加',
  'stop': '停止',
  'rate_limits': '额度读取',
};

/// 档次来源（交互稿 COMBOS 的写法）。
const tierSourceText = {'auto': '自动', 'import': '导入', 'user': '你改的'};

const runtimeReadOnlyNote = '重新检查、改档次、换成员会话请在桌面。';

enum ExecTone { online, offline, unknown }

/// 执行器的状态行（web `statusOf`）。
class ExecStatus {
  const ExecStatus(this.tone, this.text, {this.why});
  final ExecTone tone;
  final String text;
  final String? why;
}

ExecStatus execStatusOf(RuntimeExecutorView e) {
  if (e.online) return ExecStatus(ExecTone.online, e.version == null ? '在线' : '在线 · ${e.version}');
  final why = publicReason(e.reason ?? '原因未知');
  if (e.stateUnknown == true) return ExecStatus(ExecTone.unknown, '状态未知：${why.replaceFirst(RegExp(r'^状态未知[:：]\s*'), '')}', why: why);
  return ExecStatus(ExecTone.offline, '离线 · $why', why: why);
}

/// 概览的一行执行器。[executor] 为 null = dsh 成员执行器没有加载（web 照样列出「dsh」：宿主内置的协调载体）。
class ExecRow {
  const ExecRow({required this.key, required this.label, required this.status, required this.quota, this.executor, this.memberUnavailable});
  final String key;
  final String label;
  final ExecStatus status;
  final QuotaView quota;
  final RuntimeExecutorView? executor;

  /// dsh 成员派工不可用的原因（web `nativePageOf` 的 unavailable 态）。
  final String? memberUnavailable;
}

int _orderOf(String id) {
  final i = runtimeExecutorOrder.indexOf(id);
  return i < 0 ? runtimeExecutorOrder.length : i;
}

List<RuntimeExecutorView> orderedExecutors(RuntimeView view) {
  final indexed = view.executors.indexed.toList()
    ..sort((a, b) {
      final c = _orderOf(a.$2.executorId).compareTo(_orderOf(b.$2.executorId));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final (_, e) in indexed) e];
}

/// 执行器行（web `adapterRowsOf` 的只读部分；dsh 一行恒在）。
List<ExecRow> execRowsOf(RuntimeView view, {int? now}) {
  final rows = <ExecRow>[];
  for (final e in orderedExecutors(view)) {
    if (e.executorId == dshNativeExecutorId) {
      final usable = e.online || e.stateUnknown == true;
      rows.add(usable
          ? ExecRow(key: e.executorId, label: 'dsh', status: execStatusOf(e), quota: paygQuota, executor: e)
          : ExecRow(
              key: e.executorId,
              label: 'dsh',
              status: const ExecStatus(ExecTone.online, '在线'),
              quota: paygQuota,
              executor: e,
              memberUnavailable: publicReason(e.reason ?? '原因未知').replaceFirst(RegExp(r'^[a-z_]+：'), ''),
            ));
      continue;
    }
    rows.add(ExecRow(key: e.executorId, label: e.displayName, status: execStatusOf(e), quota: executorQuotaOf(e, now: now), executor: e));
  }
  if (!view.executors.any((e) => e.executorId == dshNativeExecutorId)) {
    final at = rows.indexWhere((r) => _orderOf(r.key) > _orderOf(dshNativeExecutorId));
    rows.insert(
      at < 0 ? rows.length : at,
      const ExecRow(key: dshNativeExecutorId, label: 'dsh', status: ExecStatus(ExecTone.online, '在线'), quota: paygQuota, memberUnavailable: nativeMemberNotLoaded),
    );
  }
  return rows;
}

/// 组合表的一行（web `ComboRow` 的只读部分）。
class ComboLine {
  const ComboLine({required this.comboRef, required this.label, required this.tierText, required this.quota, required this.dispatchable, required this.coordinatorOnly, this.reason});
  final String comboRef;
  final String label;
  final String tierText;
  final QuotaView quota;
  final bool dispatchable;
  final bool coordinatorOnly;
  final String? reason;
}

String tierTextOf(Map<String, Object?>? tier) {
  if (tier == null) return '未标';
  final source = tier['source'] as String;
  return '${tier['value']} · ${tierSourceText[source] ?? source}';
}

/// 组合表（web `comboRowsOf`）：可派工 → 不可派工 → 仅协调；dsh 成员执行器不可用时，dsh 的模型路由只作协调载体。
List<ComboLine> comboLinesOf(RuntimeView view, {int? now}) {
  final rows = <ComboLine>[];
  var nativeUsable = false;
  for (final e in orderedExecutors(view)) {
    if (e.executorId == dshNativeExecutorId) {
      nativeUsable = e.online || e.stateUnknown == true;
      if (!nativeUsable) continue;
    }
    for (final c in e.combos) {
      rows.add(ComboLine(
        comboRef: c.comboRef,
        label: c.label,
        tierText: tierTextOf(c.tier),
        quota: comboQuotaOf(c, e, now: now),
        dispatchable: c.availability != 'unavailable',
        coordinatorOnly: false,
        reason: c.reason == null ? null : publicReason(c.reason!),
      ));
    }
  }
  if (!nativeUsable) {
    for (final r in view.native.routes) {
      rows.add(ComboLine(
        comboRef: r['comboRef'] as String,
        label: r['label'] as String,
        tierText: tierTextOf(r['tier'] as Map<String, Object?>?),
        quota: paygQuota,
        dispatchable: false,
        coordinatorOnly: true,
      ));
    }
  }
  return [
    ...rows.where((r) => r.dispatchable),
    ...rows.where((r) => !r.dispatchable && !r.coordinatorOnly),
    ...rows.where((r) => r.coordinatorOnly),
  ];
}

/// web `authTextOf`。
String authTextOf(RuntimeExecutorView e) {
  final auth = e.auth;
  if (auth == null) return '—';
  final state = switch (auth['state']) {
    'signed_in' => '已登录',
    'signed_out' => '未登录',
    _ => '读不出登录态',
  };
  return '${auth['mode'] == 'api_key' ? 'API key' : 'CLI 登录'} · $state';
}

const inflightStateText = {
  'starting': '启动中',
  'running': '运行中',
  'waiting_approval': '等你审批',
  'waiting_input': '等你回答',
  'unknown': '无法确认',
  'completed': '已完成',
  'failed': '失败',
  'interrupted': '已中断',
  'stopped': '已停止',
};

Color execToneColor(BuildContext context, ExecTone t) => switch (t) {
      ExecTone.online => AgColors.success,
      ExecTone.offline => AgColors.warning,
      ExecTone.unknown => AgColors.warning,
    };

class RuntimePage extends StatefulWidget {
  const RuntimePage({super.key, required this.slot, this.model});
  final HostSlot slot;

  /// 主壳持有的模型（列表与双栏的执行器详情共用一份订阅）；null 时本页自己建、自己关。
  final RuntimeModel? model;

  @override
  State<RuntimePage> createState() => _RuntimePageState();
}

class _RuntimePageState extends State<RuntimePage> with WidgetsBindingObserver {
  RuntimeModel? _own;

  RuntimeModel get _model => widget.model ?? (_own ??= RuntimeModel(widget.slot));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_model.refreshIfStale());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_model.refreshIfStale());
    }
  }

  @override
  void didUpdateWidget(RuntimePage old) {
    super.didUpdateWidget(old);
    if (old.slot != widget.slot || widget.model != null) {
      _own?.dispose();
      _own = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _model,
        builder: (context, _) {
          final view = _model.view;
          if (view == null) {
            return Center(
              child: Text(_model.error ?? '正在读取运行时…', key: const Key('runtime-loading'), style: Theme.of(context).textTheme.bodyMedium),
            );
          }
          return _Overview(model: _model, view: view);
        },
      );
}

class _Overview extends StatelessWidget {
  const _Overview({required this.model, required this.view});
  final RuntimeModel model;
  final RuntimeView view;

  @override
  Widget build(BuildContext context) {
    final machine = view.machine;
    final rows = execRowsOf(view);
    final combos = comboLinesOf(view);
    final recycled = machine['recycledCount'] as num;
    final theme = Theme.of(context);
    return ListView(key: const Key('runtime-list'), padding: const EdgeInsets.fromLTRB(12, 4, 12, 24), children: [
      if (model.snapshot) const _SnapshotTag(),
      // F044 T063：dsh-go 的卡片行，不用 Material 的 Card / ListTile。
      ListPageCard(margin: EdgeInsets.zero, children: [
        ListPageRow(
          key: const Key('runtime-machine'),
          icon: AppIcons.computer,
          title: '本机 · ${machine['hostname']}${machine['state'] == 'offline' ? ' · 离线' : ''}',
          subtitle: '成员进程 ${machine['processCount']}${recycled == 0 ? '' : ' · 空闲回收 $recycled'}',
        ),
      ]),
      _Section('执行器 · ${rows.length}', trailing: view.probing ? '检查中…' : '只读'),
      if (rows.isNotEmpty)
        ListPageCard(margin: EdgeInsets.zero, children: [
          for (final r in rows)
            _CardRow(
              key: ValueKey('exec-${r.key}'),
              leading: _ExecMark(r: r),
              title: r.label,
              meta: r.status.text,
              chevron: true,
              onTap: () => openDetail(context, Surface.runtime, ExecutorSelection(r.key),
                  fallback: () => RuntimeExecutorPage(model: model, executorKey: r.key)),
              below: [QuotaText(r.quota, style: theme.textTheme.bodySmall)],
            ),
        ]),
      const _Section('组合', trailing: '档次 · 来源'),
      if (combos.isEmpty)
        const Padding(padding: EdgeInsets.all(8), child: Text('没有可列出的执行组合'))
      else
        ListPageCard(margin: EdgeInsets.zero, children: [
          for (final c in combos)
            _CardRow(
              key: ValueKey('combo-${c.comboRef}'),
              title: c.label,
              trailing: _Pill(c.tierText, muted: c.tierText == '未标'),
              below: [
                if (c.coordinatorOnly) Text('仅协调', style: theme.textTheme.bodySmall),
                if (!c.dispatchable && !c.coordinatorOnly)
                  Text('不可派工${c.reason == null ? '' : ' · ${c.reason}'}', style: theme.textTheme.bodySmall?.copyWith(color: AgColors.warning)),
                if (!c.coordinatorOnly) QuotaText(c.quota, style: theme.textTheme.bodySmall),
              ],
            ),
        ]),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
        child: Text('$runtimeReadOnlyNote点执行器看本机与成员用量。', style: theme.textTheme.bodySmall),
      ),
    ]);
  }
}

/// 执行器详情（交互稿 `rtDetail`）：状态、登录态、额度（读不出点 ⓘ 看原因）、本机 / 成员用量、能力位、运行中。随推送实时更新。
class RuntimeExecutorPage extends StatelessWidget {
  const RuntimeExecutorPage({super.key, required this.model, required this.executorKey});
  final RuntimeModel model;
  final String executorKey;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: model,
        builder: (context, _) {
          final view = model.view;
          final row = view == null ? null : execRowsOf(view).where((r) => r.key == executorKey).firstOrNull;
          final theme = Theme.of(context);
          // dsh-go 的二级页：大标题是执行器名，下一行是状态。
          return AppPage(
            title: row?.label ?? '执行器',
            leading: noBackLeading(context),
            subtitle: row == null ? null : Text(row.status.text, key: const Key('exec-status')),
            slivers: [SliverList.list(children: [
              if (row == null)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('这个执行器已不在运行时视图里')))
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (model.snapshot) const _SnapshotTag(),
                    ..._detail(context, row),
                    Padding(padding: const EdgeInsets.fromLTRB(8, 12, 8, 0), child: Text(runtimeReadOnlyNote, style: theme.textTheme.bodySmall)),
                  ]),
                ),
            ])],
          );
        },
      );

  List<Widget> _detail(BuildContext context, ExecRow row) {
    final e = row.executor;
    final theme = Theme.of(context);
    Widget kv(String k, Widget v, {Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 76, child: Text(k, style: theme.textTheme.bodySmall)),
            Expanded(child: v),
          ]),
        );
    final card = ListPageCard(
      margin: EdgeInsets.zero,
      children: [
        Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (row.memberUnavailable != null) kv('成员派工', Text('不可用 · ${row.memberUnavailable}'), key: const Key('exec-member-unavailable')),
          if (e != null && e.executorId != dshNativeExecutorId) kv('登录态', Text(authTextOf(e))),
          kv('额度', QuotaText(e == null ? paygQuota : adapterQuotaOf(e)), key: const Key('exec-quota')),
          kv('本机用量', Text(localUsageText(e?.localUsage), key: const Key('usage-local'))),
          kv('成员用量', Text(memberUsageText(e?.memberUsage), key: const Key('usage-member'))),
        ]),
      ),
      ],
    );
    if (e == null) return [card];
    return [
      card,
      if (e.inflight.isNotEmpty) ...[
        _Section('运行中 · ${e.inflight.length}'),
        ListPageCard(margin: EdgeInsets.zero, children: [
          for (final f in e.inflight)
            ListPageRow(
              title: f.title.isEmpty ? '未命名' : f.title,
              subtitle: [f.comboLabel, if (f.startedAt != null) '开始于 ${agoText(f.startedAt!)}'].join(' · '),
              meta: inflightStateText[f.observedState] ?? f.observedState,
            ),
        ]),
      ],
      if (e.capabilityTable.isNotEmpty) ...[
        const _Section('能力位'),
        ListPageCard(margin: EdgeInsets.zero, children: [
          for (final c in e.capabilityTable)
            ListPageRow(
              leading: Center(child: Text(c.value == true ? '✓' : c.value == false ? '✗' : '?', style: theme.textTheme.titleSmall)),
              title: capLabels[c.id] ?? c.id,
              subtitleMaxLines: 3,
              subtitle: c.value == 'unknown'
                  ? '尚未探测 · 这台机器上还没跑过'
                  : c.value == false && c.reason != null
                      ? publicReason(c.reason!)
                      : null,
            ),
        ]),
      ],
    ];
  }
}

class _SnapshotTag extends StatelessWidget {
  const _SnapshotTag();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Container(
            key: const Key('runtime-snapshot'),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: AgColors.warning.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
            child: const Text('快照'),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text('连接断开前的读数，重连后自动更新', style: Theme.of(context).textTheme.bodySmall)),
        ]),
      );
}

class _Section extends StatelessWidget {
  const _Section(this.text, {this.trailing});
  final String text;
  final String? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
        child: Row(children: [
          Expanded(child: Text(text, style: Theme.of(context).textTheme.labelLarge)),
          if (trailing != null) Text(trailing!, style: Theme.of(context).textTheme.bodySmall),
        ]),
      );
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {this.muted = false});
  final String text;
  final bool muted;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: muted ? scheme.surfaceContainerHighest : scheme.primaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
  }
}

/// 卡片里的一行：与 dsh-go 的 `ListPageRow` 同样的边距与按压，但标题下能放组件（额度、不可派工原因）。
class _CardRow extends StatelessWidget {
  const _CardRow({super.key, required this.title, this.leading, this.meta, this.trailing, this.below = const [], this.chevron = false, this.onTap});
  final String title;
  final Widget? leading;
  final String? meta;
  final Widget? trailing;
  final List<Widget> below;
  final bool chevron;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(children: [
        if (leading != null) ...[leading!, const SizedBox(width: 12)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              // 窄栏里名称与状态都可截断，不横向溢出。
              Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge)),
              if (meta != null) ...[
                const SizedBox(width: 8),
                Expanded(child: Text(meta!, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant))),
              ],
            ]),
            if (below.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: below)),
          ]),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        if (chevron) Icon(AppIcons.disclosure, size: 18, color: theme.colorScheme.onSurfaceVariant),
      ]),
    );
    return onTap == null ? row : InkWell(onTap: onTap, child: row);
  }
}

/// 执行器标志 + 右下角的状态点（与 Room 的成员图标同一套标志）。
class _ExecMark extends StatelessWidget {
  const _ExecMark({required this.r});
  final ExecRow r;
  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: 32,
        child: Stack(children: [
          Center(child: ExecutorMark(executorBrandOf(r.executor?.executorId ?? r.key, label: r.label), size: 22)),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: execToneColor(context, r.status.tone),
                border: Border.all(color: Theme.of(context).colorScheme.surface, width: 1.5),
              ),
            ),
          ),
        ]),
      );
}
