// 额度、用量的界面写法（F044 T035，spec UX-006 / FR-017）：一律经 web 移植的 `quotaOf`（lib/web_models/format.dart），
// 这里只做「取哪个执行器 / 哪组窗口喂给它」与呈现，不重新推导任何格式。
//
// - 执行器行：web `adapterRowsOf` 的 `quotaOf(e)`；dsh 成员执行器行是 web `PAYG_QUOTA`（按量计费，`∞`）。
// - 执行器详情：web adapter 页的 `adapterQuotaOf`——执行器明确不提供额度（agy 的 `rateLimitsUnavailable`）时在线离线都写它给的那句话。
// - 组合行：web `executorComboRow` 的 `quotaOf({...e, rateLimits: c.windows ?? e.rateLimits})`。
// - 用量：web adapter 页「用量」两行的写法（窗口在前；读不出写「—」）。
import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../api/orkest_api.dart';
import '../../web_models/format.dart';
import '../../web_models/js_compat.dart';
import '../style.dart';

/// web `NATIVE_TAB_KEY` / contracts `DSH_NATIVE_EXECUTOR_ID`：dsh 成员执行器在 `executors` 里的 id。
const dshNativeExecutorId = 'dsh-native';

/// web `PAYG_QUOTA`（runtime-basics.ts）：dsh 按量计费，没有额度窗口。
const paygQuota = QuotaReadable('∞', '按量计费', segments: [QuotaSegment('∞', full: false)], exhausted: false);

/// 执行器行的额度（web `adapterRowsOf`）：[e] 为 null = 执行器未加载。
QuotaView executorQuotaOf(RuntimeExecutorView? e, {int? now}) {
  if (e != null && e.executorId == dshNativeExecutorId) return paygQuota;
  return quotaOf(e?.json, now: now);
}

/// 执行器详情页的额度（web `adapterQuotaOf`）。
QuotaView adapterQuotaOf(RuntimeExecutorView e, {int? now}) {
  if (e.executorId == dshNativeExecutorId) return paygQuota;
  final unavailable = e.rateLimitsUnavailable;
  if (unavailable != null && e.json['rateLimits'] == null) return QuotaUnavailable(unavailable, unavailable);
  return quotaOf(e.json, now: now);
}

/// 组合行的额度（web `executorComboRow`；dsh 成员组合按量计费）。
QuotaView comboQuotaOf(RuntimeCombo c, RuntimeExecutorView e, {int? now}) {
  if (e.executorId == dshNativeExecutorId) return paygQuota;
  final windows = c.json['windows'];
  return quotaOf({...e.json, 'rateLimits': ?windows}, now: now);
}

/// 本机用量（web adapter 页「本机」行，不含前缀标签）：`7d · 1200 tokens · 96 轮`；没有读数写「—」。
String localUsageText(Map<String, Object?>? usage) {
  if (usage == null) return '—';
  final tokens = usage['totalTokens'] as num?;
  final turns = usage['turns'] as num?;
  return [
    usage['window'] as String,
    if (tokens != null) '${jsNumberText(tokens)} tokens',
    if (turns != null) '${jsNumberText(turns)} 轮',
  ].join(' · ');
}

/// 成员用量（web adapter 页「成员」行）：读不出的会话数写「N 个会话不可读」；没有读数写「—」。
String memberUsageText(Map<String, Object?>? usage) {
  if (usage == null) return '—';
  final unreadable = usage['unreadable'] as num?;
  return [
    usage['window'] as String,
    '${jsNumberText(usage['totalTokens'] as num)} tokens',
    '${jsNumberText(usage['turns'] as num)} 轮',
    if (unreadable != null) '${jsNumberText(unreadable)} 个会话不可读',
  ].join(' · ');
}

/// 点额度看原因：web 的悬停提示在手机上是一次轻提示。
void showQuotaReason(BuildContext context, String reason) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(content: Text(reason, key: const Key('quota-reason'))));
}

/// 额度文本（web `QuotaText`）：可读时逐段、打满的段用错误色；读不出 / 不提供 / 离线 / 状态未知写 `quotaOf` 的那句话，
/// 带原因的点一下弹出原因（[QuotaView.title]）。
class QuotaText extends StatelessWidget {
  const QuotaText(this.quota, {super.key, this.style});
  final QuotaView quota;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final base = style ?? Theme.of(context).textTheme.bodyMedium;
    final muted = base?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final Widget text = switch (quota) {
      QuotaReadable(:final segments) => Text.rich(
          TextSpan(children: [
            for (final (i, s) in segments.indexed) ...[
              if (i > 0) const TextSpan(text: ' '),
              TextSpan(text: s.text, style: s.full ? const TextStyle(color: AgColors.danger, fontWeight: FontWeight.w600) : null),
            ],
          ]),
          style: base,
        ),
      QuotaOffline() => Text(quota.text, style: base?.copyWith(color: AgColors.warning)),
      _ => Text(quota.text, style: muted),
    };
    final why = quota.title;
    if (why.isEmpty) return KeyedSubtree(key: ValueKey('quota-${quota.state}'), child: text);
    return InkWell(
      key: ValueKey('quota-${quota.state}'),
      onTap: () => showQuotaReason(context, why),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: text),
          const SizedBox(width: 4),
          Icon(AppIcons.info, size: 14, semanticLabel: '原因', color: Theme.of(context).colorScheme.onSurfaceVariant),
        ]),
      ),
    );
  }
}

/// 「交给谁」弹层里执行器的额度一行（Orkest BUG-20261206001）：运行时还没到、或额度读不出时不写这一行。
String? comboSheetQuotaOf(RuntimeView? runtime, String executorId) {
  final e = runtime?.executors.where((x) => x.executorId == executorId).firstOrNull;
  if (e == null) return null;
  final q = executorQuotaOf(e);
  return q is QuotaReadable ? q.text : null;
}
