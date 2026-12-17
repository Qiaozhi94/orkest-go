// 移植自 Orkest `packages/core-ui/src/client/copy.ts` 的额度与时间格式化（Orkest commit 50607004；spec UX-006）：
// `quotaOf` / `windowName` / `elapsedText` / `agoText`，及它们用到的 `when` / `pad`、`OBSERVED_WINDOW_LABEL`（core-domain
// `observed-quota.ts`）与 `publicReason`（contracts，见 capability_copy.dart）。
//
// 时区：web 用浏览器本地时区，夹具钉在 Asia/Shanghai——这里缺省按固定 UTC+8 换算（[orkestUtcOffset]，Asia/Shanghai 无夏令时），
// 可经 `utcOffset` 换。夹具确实依赖时区：额度重置时刻（`20:00`、`9/25 20:00`）与超过一天的相对时间（`M/D`）都是本地时刻。
// 必须与 test/orkest/fixtures/web/format.json 同步（lockstep）。
import 'capability_copy.dart';
import 'js_compat.dart';

/// core-domain `OBSERVED_WINDOW_LABEL`：撞限额时 CLI 报告恢复时刻的观测窗口名。
const observedWindowLabel = '观测';

/// 观测窗口的提示（FR-008）。
const observedWindowNote = '本次派工撞到额度上限时 CLI 报告的恢复时刻';

/// 窗口打满时的后果句（只提示，不拦派工、不换组合）。
const quotaExhaustedCopy = '⚠ 提交将以失败告终 · 不自动更换组合';

/// 额度的一段（一个窗口）。
class QuotaSegment {
  const QuotaSegment(this.text, {required this.full});
  final String text;

  /// 该窗口已打满（已用 ≥ 100）。
  final bool full;

  Map<String, Object?> toJson() => {'text': text, 'full': full};
}

/// web `QuotaView`：`readable` / `unknown` / `unavailable` / `offline` 四态。
sealed class QuotaView {
  const QuotaView(this.text, this.title);

  /// wire 值：`readable` / `unknown` / `unavailable` / `offline`。
  String get state;
  final String text;
  final String title;

  Map<String, Object?> toJson() => {'state': state, 'text': text, 'title': title};
}

/// 窗口列表（`∞` = 可读但没有窗口）。
final class QuotaReadable extends QuotaView {
  const QuotaReadable(super.text, super.title, {required this.segments, required this.exhausted});
  final List<QuotaSegment> segments;
  final bool exhausted;

  @override
  String get state => 'readable';

  @override
  Map<String, Object?> toJson() => {...super.toJson(), 'segments': [for (final s in segments) s.toJson()], 'exhausted': exhausted};
}

/// `text`：「—」读不出、「状态未知」探测无结论。
final class QuotaUnknown extends QuotaView {
  const QuotaUnknown(super.text, super.title);
  @override
  String get state => 'unknown';
}

/// 执行器明确不提供额度：`text` 为它给的那句话。
final class QuotaUnavailable extends QuotaView {
  const QuotaUnavailable(super.text, super.title);
  @override
  String get state => 'unavailable';
}

final class QuotaOffline extends QuotaView {
  const QuotaOffline(super.text, super.title);
  @override
  String get state => 'offline';
}

final _fiveHour = RegExp(r'five_hour|\b5h\b|^5h');
final _sevenDay = RegExp(r'seven_day|weekly|7d');
final _oneDay = RegExp(r'daily|24h|1d');
final _generic = RegExp(r'(\d+)\s*(min|h|d)');

/// web `windowName`：窗口名取规范缩写 5H / 7D / 1D…；带 ` · ` 分组前缀时保留组名；认不出的原样大写。
String windowName(String label) {
  final sep = label.indexOf(' · ');
  if (sep > 0) return '${label.substring(0, sep)} ${windowName(label.substring(sep + 3))}';
  final l = label.toLowerCase();
  if (_fiveHour.hasMatch(l)) return '5H';
  if (_sevenDay.hasMatch(l)) return '7D';
  if (_oneDay.hasMatch(l)) return '1D';
  final m = _generic.firstMatch(l);
  if (m != null) return '${m[1]}${m[2] == 'min' ? 'M' : m[2]!.toUpperCase()}';
  return label.toUpperCase();
}

/// web `when`：同一本地日只写 `HH:MM`，否则 `M/D HH:MM`。
String _when(int ms, int now, Duration utcOffset) {
  final d = jsLocalParts(ms, utcOffset: utcOffset);
  final n = jsLocalParts(now, utcOffset: utcOffset);
  final hm = '${jsPad2(d.hour)}:${jsPad2(d.minute)}';
  final sameDay = d.year == n.year && d.month == n.month && d.day == n.day;
  return sameDay ? hm : '${d.month}/${d.day} $hm';
}

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

/// web `quotaOf(executor, now)`：[executor] 是 `ExecutorStatus` 的 JSON（null = 执行器未加载）；[now] 缺省取当前时刻。
QuotaView quotaOf(Map<String, Object?>? executor, {int? now, Duration utcOffset = orkestUtcOffset}) {
  final at = now ?? _nowMs();
  if (executor == null) return const QuotaOffline('离线', '执行器未加载');
  if (executor['online'] != true) {
    final reason = publicReason(executor['reason'] as String? ?? '原因未知');
    // 探测没拿到结论 ≠ 离线（三态）。
    if (executor['stateUnknown'] == true) return QuotaUnknown('状态未知', reason);
    return QuotaOffline('离线 · $reason', reason);
  }
  final windows = (executor['rateLimits'] as List?)?.cast<Map<String, Object?>>();
  final rawNote = executor['rateLimitsNote'] as String?;
  final note = rawNote == null ? null : publicReason(rawNote);
  final unavailable = executor['rateLimitsUnavailable'] as String?;
  if (windows == null && unavailable != null) return QuotaUnavailable(unavailable, note ?? unavailable);
  if (windows == null) return QuotaUnknown('—', note == null ? '执行器没有提供额度读数' : '额度读不出：$note');
  if (windows.isEmpty) return QuotaReadable('∞', note ?? '', segments: const [QuotaSegment('∞', full: false)], exhausted: false);
  final segments = [
    for (final w in windows)
      () {
        final used = w['usedPercent'] as num?;
        final resetsAt = w['resetsAt'] as num?;
        final reset = resetsAt == null ? '' : '(${_when(resetsAt.truncate(), at, utcOffset)})';
        return QuotaSegment('${windowName(w['label'] as String)}:${used == null ? '?' : jsNumberText(used)}%$reset', full: (used ?? 0) >= 100);
      }(),
  ];
  final observed = windows.any((w) => w['label'] == observedWindowLabel) ? observedWindowNote : null;
  return QuotaReadable(segments.map((s) => s.text).join(' '), observed ?? note ?? '', segments: segments, exhausted: segments.any((s) => s.full));
}

/// web `elapsedText`：耗时 46s / 1m03s / 1h02m（负数按 0）。
String elapsedText(int ms) {
  final rounded = jsRound(ms / 1000);
  final s = rounded < 0 ? 0 : rounded;
  if (s < 60) return '${s}s';
  final m = s ~/ 60;
  if (m < 60) return '${m}m${jsPad2(s % 60)}s';
  return '${m ~/ 60}h${jsPad2(m % 60)}m';
}

/// web `agoText(iso, now)`：刚刚（不到 45 秒、未来时刻或读不出）/ N 分钟前 / N 小时前 / 本地 M/D。
String agoText(String iso, {int? now, Duration utcOffset = orkestUtcOffset}) {
  final at = now ?? _nowMs();
  final parsed = jsDateParse(iso, utcOffset: utcOffset);
  if (parsed == null) return '刚刚';
  final diff = at - parsed;
  if (diff < 45000) return '刚刚';
  final m = jsRound(diff / 60000);
  if (m < 60) return '$m 分钟前';
  final h = jsRound(m / 60);
  if (h < 24) return '$h 小时前';
  final d = jsLocalParts(parsed, utcOffset: utcOffset);
  return '${d.month}/${d.day}';
}
