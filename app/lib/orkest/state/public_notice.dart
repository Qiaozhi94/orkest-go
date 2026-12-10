// 锁屏公开版本的裁剪（F044 FR-009，design §2「后台守候（P3）」；DOC-047：外屏锁着时的会话卡用同一个函数、同一口径）。
//
// 只留三样：提醒类别、成员名、Host 名（「Claude Code 等你审批 · 我的主机」）。命令、工具参数、提问内容、任务标题与回答正文
// 一律不进来——它们只在解锁后的完整版里。成员名只取结构化字段（审批的组合快照 `combo_label`）或按 Core 固定句式从摘要里
// 严格截出（`attention-derive.ts` 的「<成员> 在等你回答」「等待确认派工：<成员>（<模式>）」）；对不上句式就写「成员」，宁缺不漏。
import 'inbox.dart';

class PublicNotice {
  const PublicNotice({required this.category, required this.member, required this.host});

  /// 「等你审批」「等你审批 · 红线」「在等你回答」「等你采纳」。
  final String category;
  final String member;
  final String host;

  String get text => '$member $category · $host';

  @override
  String toString() => text;
}

const _fallbackMember = '成员';
final _inputSummary = RegExp(r'^(.+) 在等你回答$');
final _recommendationSummary = RegExp(r'^等待确认派工：(.+)（[^（）]*）$');

String _clean(String s) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  // 成员名是组合标签（「Claude Code · opus」），过长多半不是它：退回占位。
  return t.isEmpty || t.length > 40 ? _fallbackMember : t;
}

/// [it] 的成员名（只来自结构化字段或固定句式）。
String publicMemberOf(InboxItem it) {
  final combo = it.approval?.combo?['combo_label'];
  if (combo is String) return _clean(combo);
  final summary = it.entry.summary;
  final m = switch (it.code) {
    'waiting_input' => _inputSummary.firstMatch(summary),
    'recommendation_pending' => _recommendationSummary.firstMatch(summary),
    _ => null,
  };
  return m == null ? _fallbackMember : _clean(m.group(1)!);
}

/// 提醒类别（只对「需处理」三类有意义）。
String publicCategoryOf(InboxItem it) => switch (it.code) {
      'waiting_approval' => it.redLine ? '等你审批 · 红线' : '等你审批',
      'waiting_input' => '在等你回答',
      'recommendation_pending' => '等你采纳',
      _ => '有新提醒',
    };

/// 锁屏公开版本（通知的 `setPublicVersion`；外屏锁着时的会话卡）。
PublicNotice publicNoticeOf(InboxItem it, {required String hostName}) =>
    PublicNotice(category: publicCategoryOf(it), member: publicMemberOf(it), host: hostName);
