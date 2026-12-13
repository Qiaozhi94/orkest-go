// 收件箱的卡片（AG-03 / AG-04 / AG-05 共用）。F044 T063：外壳是 dsh-go 的 `ChatCard`，命令井是 dsh-go 审批卡的 `CommandWell`，
// 按钮与 dsh-go 审批卡同尺寸（等宽两键 44 高、更宽的授权降为文字按钮）；动作仍是 Orkest 的五种（含红线、派工总是允许、记住规则、切自动档）。
import 'package:dsh_app/ui/common/app_dialog.dart';
import 'package:dsh_app/ui/common/app_sheet.dart';
import 'package:dsh_app/ui/common/sheet_title_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/chat/widgets/approval_card.dart' show CommandWell;
import '../../../ui/chat/widgets/chat_card.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../api/orkest_api.dart';
import '../../app/services.dart';
import '../../security/action_policy.dart';
import '../../state/inbox.dart';
import '../style.dart';

String ago(DateTime at, [DateTime? now]) {
  final d = (now ?? DateTime.now()).difference(at);
  if (d.inSeconds < 60) return '刚刚';
  if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
  if (d.inHours < 24) return '${d.inHours} 小时前';
  if (d.inDays == 1) return '昨天';
  return '${d.inDays} 天前';
}

String askReasonText(String? reason, {String? redLineLabel}) => switch (reason) {
      'no_rule' => '没有匹配的规则',
      'strict' => '严格档逐次来问',
      'red_line' => '命中红线「${redLineLabel ?? ''}」',
      'missing_subject' => '缺少调用详情',
      'target_unknown' => '目标位置未知',
      'unparseable' => '命令解析不了',
      null => '',
      _ => '原因未知',
    };

String tierText(String tier) => switch (tier) {
      'strict' => '严格档',
      'standard' => '标准档',
      'auto' => '自动档',
      _ => tier,
    };

String subjectText(Map<String, Object?>? subject, String fallback) {
  if (subject == null) return fallback;
  final cmd = subject['command'];
  if (cmd is String && cmd.isNotEmpty) return '\$ $cmd';
  final tool = subject['tool'] as String? ?? '';
  final domain = subject['domain'];
  final paths = (subject['paths'] as List?)?.cast<String>() ?? const [];
  return [tool, if (domain is String) domain, ...paths].where((s) => s.isNotEmpty).join(' ');
}

const watchLabel = {
  'waiting_approval': '待批准',
  'waiting_input': '待作答',
  'recommendation_pending': '推荐',
  'failed': '失败',
  'unknown': '无法确认',
  'coordinator_failed': '协调失败',
  'verify_no_verdict': '待核对',
  'verify_needs_user': '待核对',
  'execute_awaiting_check': '待核对',
};

class ResultRow extends StatelessWidget {
  const ResultRow(this.result, {super.key});
  final ItemResult result;
  @override
  Widget build(BuildContext context) {
    final tone = switch (result.state) {
      ResultState.ok => 'ok',
      ResultState.warn => 'warn',
      ResultState.bad => 'bad',
      ResultState.sending => 'wait',
    };
    final mark = switch (result.state) {
      ResultState.ok => '✓',
      ResultState.warn => '↺',
      ResultState.bad => '!',
      ResultState.sending => '…',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(children: [
        Expanded(child: Text('$mark ${result.text}', key: const Key('result-row'), style: TextStyle(color: toneColor(context, tone)))),
        if (result.retry != null) TextButton(onPressed: result.retry, child: const Text('重试')),
      ]),
    );
  }
}

class _CardShell extends StatelessWidget {
  const _CardShell({required this.icon, required this.title, required this.tone, required this.children, this.at});
  final IconData icon;
  final String title;
  final ChatCardTone tone;
  final List<Widget> children;

  /// 右上角的时间（「3 分钟前」）。
  final DateTime? at;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        // 双栏展开动画里卡片会被挤到很窄：放不下时不带右上角的时间，标题行不横向溢出。
        builder: (context, c) => ChatCard(
        icon: icon,
        title: title,
        tone: tone,
        titleMaxLines: 3,
        trailing: at == null || c.maxWidth < 160 ? null : Text(ago(at!, ProviderScope.containerOf(context, listen: false).read(servicesProvider).clock()), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ],
      ),
      );
}

/// 卡里标题下的一行说明（次级色）。
Widget _line(BuildContext context, String text) => Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    );

/// dsh-go 审批卡的等宽两键：左边描边、右边实心（[danger] 时实心键用错误色）。卡片与作答页共用。
Widget cardKeys(BuildContext context, {required Widget left, required VoidCallback? onLeft, required Widget right, required VoidCallback? onRight, bool danger = false, bool tonal = false}) {
  final colors = Theme.of(context).colorScheme;
  const size = Size(0, 44);
  return Row(children: [
    Expanded(
      child: OutlinedButton(
        onPressed: onLeft,
        style: OutlinedButton.styleFrom(minimumSize: size, tapTargetSize: MaterialTapTargetSize.shrinkWrap, side: BorderSide(color: colors.outline.withValues(alpha: 0.5))),
        child: left,
      ),
    ),
    const SizedBox(width: 12),
    Expanded(
      child: tonal
          ? FilledButton.tonal(onPressed: onRight, style: FilledButton.styleFrom(minimumSize: size, tapTargetSize: MaterialTapTargetSize.shrinkWrap), child: right)
          : FilledButton(
              onPressed: onRight,
              style: FilledButton.styleFrom(
                minimumSize: size,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: danger ? colors.error : null,
                foregroundColor: danger ? colors.onError : null,
              ),
              child: right,
            ),
    ),
  ]);
}

/// dsh-go 审批卡底下的文字按钮（「本对话都允许」那一种）。
Widget _quiet(BuildContext context, String text, VoidCallback? onPressed) {
  final theme = Theme.of(context);
  return TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: theme.colorScheme.onSurfaceVariant,
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      textStyle: theme.textTheme.labelMedium?.copyWith(fontSize: 13),
    ),
    child: Text(text),
  );
}

class ApprovalCard extends StatelessWidget {
  const ApprovalCard({super.key, required this.model, required this.item, required this.blocked, this.full = false, this.onDetails, this.onRemember});
  final InboxModel model;
  final InboxItem item;

  /// 写不可发的原因（连接不在 live）；null = 可写。
  final String? blocked;
  final bool full;
  final VoidCallback? onDetails;
  final VoidCallback? onRemember;

  @override
  Widget build(BuildContext context) {
    final a = item.approval!;
    final info = model.cardInfo[item.id];
    final r = model.results[item.id];
    final busy = r != null && r.state != ResultState.bad;
    final disabled = blocked != null || busy || model.policy.isInFlight('${a.executionId}/${a.requestId}');
    final red = item.redLine || info?.redLineId != null;
    final reason = [
      askReasonText(info?.askReason ?? a.askReason, redLineLabel: info?.redLineLabel ?? a.redLineLabel),
      if (info != null) tierText(info.tier),
    ].where((s) => s.isNotEmpty).join(' · ');
    void go(String decision, {Map<String, Object?>? action, String okKey = 'allow'}) => model.answerApproval(item, decision, action: action, okKey: okKey);
    final subject = info?.subject ?? a.subject;
    final command = subject?['command'];
    final isCommand = command is String && command.isNotEmpty;
    final who = [if (item.member.isNotEmpty) item.member, item.title].where((x) => x.isNotEmpty).join(' · ');
    return _CardShell(
      icon: AppIcons.approval,
      title: red ? '这条命令命中红线，允许运行吗？' : '允许运行这条命令？',
      tone: ChatCardTone.attention,
      at: item.at,
      children: [
        if (who.isNotEmpty) _line(context, who),
        if (item.entry.summary.isNotEmpty && item.entry.summary != command) ...[const SizedBox(height: 4), _line(context, item.entry.summary)],
        const SizedBox(height: 8),
        CommandWell(text: isCommand ? command : subjectText(subject, item.entry.summary), isCommand: isCommand),
        if (reason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(reason, maxLines: 3, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
        ],
        const SizedBox(height: 16),
        cardKeys(
          context,
          left: const Text('拒绝'),
          onLeft: disabled ? null : () => go('deny'),
          right: const Text('允许本次'),
          onRight: disabled ? null : () => go('allow'),
          danger: red,
        ),
        const SizedBox(height: 4),
        Wrap(alignment: WrapAlignment.center, children: [
          if (info == null || !info.hideGrantDispatch)
            _quiet(context, '本次派工总是允许', disabled ? null : () => go('allow', action: const {'kind': 'grant_dispatch'}, okKey: 'grant')),
          _quiet(context, '记住此规则…', disabled ? null : onRemember),
          if (info == null || !info.hideUpgrade)
            _quiet(context, '允许并切到自动档', disabled ? null : () => go('allow', action: const {'kind': 'upgrade_task_to_auto'}, okKey: 'upgrade')),
          if (!full) _quiet(context, '详情', onDetails),
        ]),
        if (r != null) ResultRow(r),
      ],
    );
  }
}

class InputCard extends StatelessWidget {
  const InputCard({super.key, required this.model, required this.item, required this.blocked, this.onAnswer});
  final InboxModel model;
  final InboxItem item;
  final String? blocked;
  final VoidCallback? onAnswer;

  @override
  Widget build(BuildContext context) {
    final r = model.results[item.id];
    final busy = r != null && r.state != ResultState.bad;
    final disabled = blocked != null || busy;
    final qs = item.questions;
    final question = qs.isNotEmpty ? (qs.first['question'] as String? ?? '') : (item.input?.message ?? item.entry.summary);
    final nOptions = qs.isNotEmpty ? ((qs.first['options'] as List?)?.length ?? 0) : 0;
    return _CardShell(
      icon: AppIcons.question,
      title: question,
      tone: ChatCardTone.ask,
      at: item.at,
      children: [
        if (item.title.isNotEmpty) _line(context, item.title),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(qs.length > 1 ? '${qs.length} 道题' : (nOptions > 0 ? '$nOptions 个选项' : '自由作答'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
        ),
        const SizedBox(height: 16),
        cardKeys(
          context,
          left: const Text('跳过'),
          onLeft: disabled ? null : () => model.answerInput(item, skip: true),
          right: const Text('回答'),
          onRight: disabled || item.input?.answerable == false ? null : onAnswer,
          tonal: true,
        ),
        if (r != null) ResultRow(r),
      ],
    );
  }
}

class RecommendationCard extends StatelessWidget {
  const RecommendationCard({super.key, required this.model, required this.item, required this.blocked});
  final InboxModel model;
  final InboxItem item;
  final String? blocked;

  @override
  Widget build(BuildContext context) {
    final r = model.results[item.id];
    final busy = r != null && r.state != ResultState.bad;
    final disabled = blocked != null || busy || item.dispatchId == null;
    return _CardShell(
      icon: AppIcons.toConfirm,
      title: '推荐：${item.title}',
      tone: ChatCardTone.ask,
      at: item.at,
      children: [
        _line(context, item.entry.summary),
        const SizedBox(height: 16),
        cardKeys(
          context,
          left: const Text('拒绝'),
          onLeft: disabled ? null : () => model.answerRecommendation(item, adopt: false),
          right: const Text('采纳'),
          onRight: disabled ? null : () => model.answerRecommendation(item, adopt: true),
        ),
        if (r != null) ResultRow(r),
      ],
    );
  }
}

class WatchCard extends StatelessWidget {
  const WatchCard({super.key, required this.item});
  final InboxItem item;
  @override
  Widget build(BuildContext context) => _CardShell(
        icon: item.code == 'failed' ? AppIcons.securityWarning : AppIcons.toConfirm,
        title: item.title,
        tone: item.code == 'failed' ? ChatCardTone.attention : ChatCardTone.neutral,
        at: item.at,
        children: [
          Row(children: [_Pill(watchLabel[item.code] ?? '等你决定', tone: item.code == 'failed' ? 'bad' : 'warn')]),
          const SizedBox(height: 6),
          _line(context, item.entry.summary),
        ],
      );
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {this.tone = 'info'});
  final String text;
  final String tone;
  @override
  Widget build(BuildContext context) {
    final c = tone == 'info' ? Theme.of(context).colorScheme.primary : toneColor(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: c, fontSize: 12)),
    );
  }
}

/// 「记住此规则…」弹层：勾选候选规则，确认后允许并记住；Host 返回写入的规则 id。
Future<void> showRememberSheet(BuildContext context, InboxModel model, InboxItem item) async {
  final info = model.cardInfo[item.id] ?? await model.loadCardInfo(item);
  if (!context.mounted) return;
  final cands = info?.rememberCandidates ?? const <Map<String, Object?>>[];
  final picked = <int>{if (cands.isNotEmpty) 0};
  await showAppSheet<void>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('记住此规则（本项目）', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (cands.isEmpty) const Text('这条调用没有可记住的规则候选'),
            for (var n = 0; n < cands.length; n++)
              CheckboxListTile(
                value: picked.contains(n),
                onChanged: (v) => setState(() => v == true ? picked.add(n) : picked.remove(n)),
                title: Text('${cands[n]['tool']} ${cands[n]['pattern']}', style: const TextStyle(fontFamily: 'monospace')),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
              ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: picked.isEmpty
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        model.answerApproval(item, 'allow',
                            action: {'kind': 'remember', 'rules': [for (final n in picked) {'tool': cands[n]['tool'], 'pattern': cands[n]['pattern']}]}, okKey: 'remember');
                      },
                child: const Text('允许并记住'),
              ),
            ),
          ]),
        ),
      ),
    ),
  );
}

/// 「全部允许」：先预览快照，确认框逐项列出（红线单列），确认后批量发出。
Future<void> runBatch(BuildContext context, InboxModel model) async {
  final messenger = ScaffoldMessenger.of(context);
  Outcome<ApprovalBatchPreview> preview;
  try {
    preview = await model.previewBatch();
  } on Object {
    messenger.showSnackBar(const SnackBar(content: Text('未送达：没有连上 Host')));
    return;
  }
  if (preview is! Ok<ApprovalBatchPreview>) {
    messenger.showSnackBar(SnackBar(content: Text(rejectionText((preview as Rejected).rejection))));
    return;
  }
  final p = preview.value;
  if (!context.mounted) return;
  final normal = p.items.where((i) => i.redLineId == null).toList();
  final red = p.items.where((i) => i.redLineId != null).toList();
  String line(ApprovalBatchItem i) => subjectText(i.subject, i.requestId);
  final go = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('全部允许 ${p.items.length} 条？'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Column(key: const Key('batch-items'), crossAxisAlignment: CrossAxisAlignment.start, children: [for (final i in normal) Text('· ${line(i)}')]),
          if (red.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('命中红线', style: TextStyle(color: AgColors.danger, fontWeight: FontWeight.w600)),
            Column(
              key: const Key('batch-redlines'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final i in red) Text('· ${line(i)}（${i.redLineLabel ?? ''}）')],
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('全部允许')),
      ],
    ),
  );
  if (go != true) return;
  final err = await model.answerBatch(p);
  if (err != null) {
    messenger.showSnackBar(SnackBar(content: Text(err)));
    return;
  }
  // 结果按六值逐项显示（US-001 场景 7）：抽屉一行一条、不写结果，批量发完在弹层里逐项列出。
  final shown = [
    for (final i in p.items)
      if (model.results['a:${i.executionId}/${i.requestId}'] case final r?) (line(i), r),
  ];
  if (shown.isEmpty || !context.mounted) return;
  await showAppSheet<void>(
    context,
    builder: (context) => SafeArea(
      child: Column(key: const Key('batch-results'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SheetTitleBar('全部允许 · 结果'),
        Flexible(
          child: SingleChildScrollView(
            child: SheetGroup(children: [
              for (final (text, r) in shown)
                ListTile(
                  title: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(r.text, style: TextStyle(color: switch (r.state) {
                    ResultState.ok => AgColors.success,
                    ResultState.bad => AgColors.danger,
                    _ => AgColors.warning,
                  })),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
      ]),
    ),
  );
}

/// 写不可发时卡片下方的说明（交互稿 LOCKED）。
String? blockedOf(InboxModel model) => writeBlockedLabel(model.slot.state.value);
