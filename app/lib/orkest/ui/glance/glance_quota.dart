// 外屏的额度（F044 FR-019 / AC-025，定稿交互稿 AG-19「额度」与 AG-28「额度详情」）：一个执行器一张卡，5H 与 Wk 两条细条，
// < 50% 绿、50–79% 黄、≥ 80% 红，最紧张的排前；按量计费写 `PAYG`、读不出写 `N/A`（原因只在无障碍标签与详情里）。额度详情照
// Claude Code `/usage`：各窗口横条 + `NN% used` + `Resets …`，下面是本机用量。数据只取 `watchRuntime` 的执行器视图（与运行时面
// 同一份，读数的分类同 web `quotaOf`）；每日 / 每周柱图、用量来源、技能、子代理在 Host 的运行时视图里没有对应字段，不画、不编。
import 'package:flutter/material.dart';

import '../../api/orkest_api.dart';
import '../../web_models/format.dart';
import '../format/quota.dart';
import 'glance_palette.dart';

/// 黄档起点与红档起点（交互稿 C2_LV：warn 50、hot 80）。
const quotaWarnPercent = 50;
const quotaHotPercent = 80;

enum QuotaLevel { green, yellow, red }

QuotaLevel quotaLevelOf(num used) => used >= quotaHotPercent ? QuotaLevel.red : (used >= quotaWarnPercent ? QuotaLevel.yellow : QuotaLevel.green);

Color quotaColorOf(CoverPalette p, QuotaLevel l) => switch (l) {
  QuotaLevel.green => p.green,
  QuotaLevel.yellow => p.yellow,
  QuotaLevel.red => p.red,
};

/// 执行器的全称（外屏不用缩写：agy → Antigravity）。
String executorFullName(String executorId, String displayName) => switch (executorId) {
  'claude-code' => 'Claude Code',
  'codex' => 'Codex',
  'agy' => 'Antigravity',
  dshNativeExecutorId => 'dsh',
  'opencode' => 'OpenCode',
  'zcode' => 'zcode',
  _ => displayName,
};

class QuotaWindow {
  const QuotaWindow({required this.label, required this.long, this.used, this.resetsAt});

  /// 卡片上的缩写：`5H`、`Wk`、`1D`…
  final String label;

  /// 详情里的写法：`Session · 5H`、`Week · all models`…
  final String long;
  final num? used;

  /// 重置时刻（毫秒）。
  final int? resetsAt;
}

class CoverQuota {
  const CoverQuota({required this.executorId, required this.name, this.windows = const [], this.payg = false, this.na, this.local, this.member});
  final String executorId;
  final String name;

  /// 5H 与 Wk 在前，其余窗口随后（观测窗口只进详情）。
  final List<QuotaWindow> windows;
  final bool payg;

  /// 读不出的原因（`N/A`）；null = 读得出。
  final String? na;

  /// 本机用量、成员用量（详情「本机」）。
  final Map<String, Object?>? local;
  final Map<String, Object?>? member;

  /// 卡片上的两条：单分组取 5H 与 Wk；多分组（如 agy 的 G·5H / G·Wk / C·5H / C·Wk）取最紧张的 2 条。
  List<QuotaWindow> get main {
    final known = [for (final w in windows) if (w.label != 'Obs') w];
    final pick = [for (final w in known) if (w.label == '5H' || w.label == 'Wk') w];
    if (pick.isNotEmpty) return pick.take(2).toList();
    if (known.length <= 2) return known;
    final indexed = known.indexed.toList()
      ..sort((a, b) {
        final ua = a.$2.used ?? -1;
        final ub = b.$2.used ?? -1;
        final c = ub.compareTo(ua);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final (_, w) in indexed.take(2)) w];
  }

  /// 最紧张的那个窗口的已用百分比；没有读数为 -1。
  num get max {
    num m = -1;
    for (final w in windows) {
      if (w.used != null && w.used! > m) m = w.used!;
    }
    return m;
  }

  bool get hasBars => na == null && !payg && main.isNotEmpty;
}

CoverQuota coverQuotaOf(RuntimeExecutorView e) {
  final json = e.json;
  final name = executorFullName(e.executorId, e.displayName);
  final local = (json['localUsage'] as Map?)?.cast<String, Object?>();
  final member = (json['memberUsage'] as Map?)?.cast<String, Object?>();
  CoverQuota na(String why) => CoverQuota(executorId: e.executorId, name: name, na: why, local: local, member: member);
  if (e.executorId == dshNativeExecutorId) return CoverQuota(executorId: e.executorId, name: name, payg: true, local: local, member: member);
  final unavailable = e.rateLimitsUnavailable;
  if (unavailable != null && json['rateLimits'] == null) return na(unavailable);
  if (json['online'] != true) {
    if (json['stateUnknown'] == true) return na('状态未知（探测没有结论）');
    return na((json['reason'] as String?) ?? '执行器离线');
  }
  final raw = (json['rateLimits'] as List?)?.cast<Map<String, Object?>>();
  if (raw == null) return na((json['rateLimitsNote'] as String?) ?? '读不出额度');
  if (raw.isEmpty) return CoverQuota(executorId: e.executorId, name: name, payg: true, local: local, member: member);
  final windows = <QuotaWindow>[];
  for (final w in raw) {
    final label = w['label'] as String? ?? '';
    final used = w['usedPercent'] as num?;
    final resets = (w['resetsAt'] as num?)?.toInt();
    if (label == observedWindowLabel) {
      windows.add(QuotaWindow(label: 'Obs', long: 'Observed limit', used: used, resetsAt: resets));
      continue;
    }
    final sep = label.indexOf(' · ');
    if (sep > 0) {
      final group = label.substring(0, sep).trim();
      final winRaw = label.substring(sep + 3).trim();
      final wn = windowName(winRaw);
      final winShort = wn == '7D' ? 'Wk' : wn;
      final tag = _groupTagOf(group);
      final short = '$tag·$winShort';
      final long = '$group · ${winShort == 'Wk' ? 'Week' : winShort}';
      windows.add(QuotaWindow(label: short, long: long, used: used, resetsAt: resets));
      continue;
    }
    final n = windowName(label);
    final short = n == '7D' ? 'Wk' : n;
    final long = switch (short) {
      '5H' => 'Session · 5H',
      'Wk' => 'Week · all models',
      _ => label.isEmpty ? short : '$short · $label',
    };
    windows.add(QuotaWindow(label: short, long: long, used: used, resetsAt: resets));
  }
  int order(QuotaWindow w) => switch (w.label) {
    '5H' => 0,
    'Wk' => 1,
    'Obs' => 9,
    _ => 2,
  };
  windows.sort((a, b) => order(a).compareTo(order(b)));
  return CoverQuota(executorId: e.executorId, name: name, windows: windows, local: local, member: member);
}

String _groupTagOf(String group) {
  final lower = group.toLowerCase();
  if (lower.startsWith('gemini')) return 'G';
  if (lower.startsWith('claude') || lower.contains('gpt')) return 'C';
  return group.isEmpty ? '?' : group.substring(0, group.length >= 2 ? 2 : 1).toUpperCase();
}

/// 最紧张的在前：有读数的按最高已用倒序 → 按量计费 → 读不出（交互稿 c2quota）。
List<CoverQuota> coverQuotasOf(List<RuntimeExecutorView> executors) {
  final all = [for (final e in executors) coverQuotaOf(e)];
  int group(CoverQuota q) => q.hasBars ? 0 : (q.payg ? 1 : 2);
  final indexed = all.indexed.toList()
    ..sort((a, b) {
      final g = group(a.$2).compareTo(group(b.$2));
      if (g != 0) return g;
      final m = b.$2.max.compareTo(a.$2.max);
      return m != 0 ? m : a.$1.compareTo(b.$1);
    });
  return [for (final (_, q) in indexed) q];
}

/// 距重置多久（`↻2h10m`）。
String resetInText(int resetsAt, int now) {
  final ms = resetsAt - now;
  if (ms <= 0) return '↻0m';
  final m = ms ~/ 60000;
  if (m < 60) return '↻${m}m';
  final h = m ~/ 60;
  if (h < 24) return '↻${h}h${(m % 60).toString().padLeft(2, '0')}m';
  return '↻${h ~/ 24}d';
}

/// 重置时刻（当天 `HH:MM`，跨天 `M/D HH:MM`，本机时区）。
String resetAtText(int resetsAt, int now) {
  final t = DateTime.fromMillisecondsSinceEpoch(resetsAt);
  final n = DateTime.fromMillisecondsSinceEpoch(now);
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  return t.year == n.year && t.month == n.month && t.day == n.day ? hm : '${t.month}/${t.day} $hm';
}

/// 一条细条。
class QuotaBar extends StatelessWidget {
  const QuotaBar({super.key, required this.used, this.height = 6});
  final num? used;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final u = used;
    final frac = u == null ? 0.0 : (u.toDouble().clamp(2, 100) / 100);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: p.track),
            if (u != null)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: frac,
                child: ColoredBox(color: quotaColorOf(p, quotaLevelOf(u))),
              ),
          ],
        ),
      ),
    );
  }
}

/// 额度页的卡高（按字号放大，额度页按它放满一屏）。
double quotaCardHeight(BuildContext context, CoverQuota q) {
  final s = MediaQuery.textScalerOf(context).scale(14) / 14;
  if (!q.hasBars) return 38 * s;
  return (36 + 24 * q.main.length) * s;
}

/// 额度页的一张卡：有读数的画两条细条，按量计费 / 读不出写 `PAYG` / `N/A`。
class QuotaCard extends StatelessWidget {
  const QuotaCard({super.key, required this.quota, required this.now, required this.onTap});
  final CoverQuota quota;
  final int now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final q = quota;
    final label = q.hasBars
        ? '${q.name} 额度：${[for (final w in q.main) '${w.label} ${w.used == null ? '未知' : '${w.used!.round()}%'}'].join('，')}'
        : '${q.name} 额度：${q.payg ? '按量计费' : '读不出 · ${q.na}'}';
    return Semantics(
      key: Key('glance-qcard:${q.executorId}'),
      container: true,
      button: true,
      label: label,
      value: q.hasBars ? quotaLevelOf(q.max < 0 ? 0 : q.max).name : (q.payg ? 'payg' : 'na'),
      child: ExcludeSemantics(
        child: Material(
          color: p.card,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: SizedBox(
              height: quotaCardHeight(context, q),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: q.hasBars ? _bars(p) : _mini(p),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _mini(CoverPalette p) => Row(
    children: [
      Expanded(
        child: Text(quota.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: p.ink)),
      ),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: p.card2, borderRadius: BorderRadius.circular(999)),
        child: Text(quota.payg ? 'PAYG' : 'N/A', style: coverMono.copyWith(fontSize: 11, fontWeight: FontWeight.w700, color: p.mute)),
      ),
    ],
  );

  Widget _bars(CoverPalette p) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(quota.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: p.ink)),
          ),
          if (quota.max >= 0)
            Text('${quota.max.round()}%', style: coverMono.copyWith(fontSize: 12.5, fontWeight: FontWeight.w700, color: quotaColorOf(p, quotaLevelOf(quota.max)))),
        ],
      ),
      for (final w in quota.main)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            key: Key('glance-qwin:${quota.executorId}:${w.label}'),
            children: [
              SizedBox(
                width: quota.main.any((x) => x.label.length > 2) ? 38 : 28,
                child: Text(w.label, maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: coverMono.copyWith(fontSize: 11, color: p.mute)),
              ),
              Expanded(child: QuotaBar(used: w.used)),
              SizedBox(
                width: 38,
                child: Text(w.used == null ? '—' : '${w.used!.round()}%', maxLines: 1, softWrap: false, textAlign: TextAlign.right, style: coverMono.copyWith(fontSize: 11, color: p.ink)),
              ),
              SizedBox(
                width: 50,
                child: Text(
                  w.resetsAt == null ? '' : resetInText(w.resetsAt!, now),
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  style: coverMono.copyWith(fontSize: 10.5, color: p.faint),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

/// 额度详情（AG-28，照 `/usage`）：窗口横条 + `NN% used` + `Resets …`，下面是本机用量。可上下滚动（独立页面，上下只滚动）。
class QuotaDetail extends StatelessWidget {
  const QuotaDetail({super.key, required this.quota, required this.now});
  final CoverQuota quota;
  final int now;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final q = quota;
    Widget section(String? title, List<Widget> children) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink))),
          ...children,
        ],
      ),
    );
    Widget kv(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 64, child: Text(k, style: TextStyle(fontSize: 12, color: p.mute))),
          Expanded(child: Text(v, style: coverMono.copyWith(fontSize: 12, color: p.ink))),
        ],
      ),
    );
    final windows = q.hasBars || q.windows.isNotEmpty
        ? [
            for (final w in q.windows)
              Padding(
                key: Key('glance-usage-win:${w.label}'),
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(w.long, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.ink)),
                    const SizedBox(height: 4),
                    QuotaBar(used: w.used, height: 8),
                    const SizedBox(height: 4),
                    Text(w.used == null ? '— used' : '${w.used!.round()}% used', style: coverMono.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: p.ink)),
                    if (w.resetsAt != null)
                      Text('Resets ${resetAtText(w.resetsAt!, now)} · ${resetInText(w.resetsAt!, now)}', style: coverMono.copyWith(fontSize: 11.5, color: p.mute)),
                  ],
                ),
              ),
          ]
        : [kv('Limits', q.payg ? 'PAYG · 没有额度窗口' : 'N/A · ${q.na ?? ''}')];
    return ListView(
      key: const Key('glance-usage'),
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
      children: [
        section(null, windows),
        if (q.local != null || q.member != null)
          section('本机', [
            if (q.local != null) kv((q.local!['label'] as String?) ?? 'Local', localUsageText(q.local)),
            if (q.member != null) kv((q.member!['label'] as String?) ?? 'Members', memberUsageText(q.member)),
          ]),
        Text('只读 · 改设置请在桌面', style: TextStyle(fontSize: 10.5, color: p.faint)),
      ],
    );
  }
}
