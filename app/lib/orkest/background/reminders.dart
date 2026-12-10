// 多来源提醒汇总（F044 T022，design §2 接缝 ④）。
//
// 通知与实时活动只认「提醒来源」：每个来源给出一组「需处理」提醒（本 Feature 只有当前 Host 的 `watchActionInbox` 一个来源，
// [InboxReminderSource]）。汇总器按「来源 + sourceKey」识别一条提醒——两个来源的 sourceKey 相同也是两条，不互相去重；
// 「N 件事等你」是各来源之和。一个来源第一次就绪时现有的提醒只记作基线（守候开启前就在的事不补发通知），此后新出现的才通知，
// 消失的撤下通知。
import 'package:flutter/foundation.dart';

import '../state/inbox.dart';
import '../state/public_notice.dart';

enum ReminderKind {
  /// 普通审批：通知带「拒绝 / 允许本次」。
  approval,

  /// 命中红线的审批：通知不带动作，只能进 App 看清命令再处理。
  redLineApproval,
  input,
  recommendation,
}

class Reminder {
  const Reminder({
    required this.sourceKey,
    required this.kind,
    required this.publicNotice,
    required this.title,
    required this.body,
    required this.link,
  });

  /// 来源内唯一。
  final String sourceKey;
  final ReminderKind kind;

  /// 锁屏公开版本（类别、成员名、Host 名）。
  final PublicNotice publicNotice;

  /// 完整版（解锁后可见）。
  final String title;
  final String body;
  final String link;
}

/// 通知上点了「允许本次 / 拒绝」后，来源给的结果（写回通知的文字）。
class ReminderOutcome {
  const ReminderOutcome(this.text, {this.sent = false});
  final String text;

  /// 请求是否发出（拒发时为 false：如红线、表外动作、连接不在）。
  final bool sent;
}

abstract interface class ReminderSource implements Listenable {
  /// 来源 id（如 `atelier:<hostId>`）。
  String get id;

  /// 是否已拿到来源的真实数据（基线在第一次就绪时取）。
  bool get ready;

  List<Reminder> get reminders;

  /// 回应一条提醒（通知动作）。只有 [ReminderKind.approval] 可以；其余来源应拒发。
  Future<ReminderOutcome> answer(String sourceKey, {required bool allow});
}

String reminderTag(String sourceId, String sourceKey) => '$sourceId|$sourceKey';

class ReminderAggregator extends ChangeNotifier {
  ReminderAggregator({required this.onNew, required this.onGone});

  final void Function(String tag, ReminderSource source, Reminder reminder) onNew;
  final void Function(String tag) onGone;

  final Map<String, ReminderSource> _sources = {};
  final Map<String, VoidCallback> _listeners = {};

  /// 每个来源已见过的 sourceKey；没有条目 = 还没取基线。
  final Map<String, Set<String>> _seen = {};

  Iterable<ReminderSource> get sources => _sources.values;

  /// 换成这一组来源：去掉的来源撤下它的全部通知，新来的来源等它就绪后取基线。
  void setSources(Iterable<ReminderSource> list) {
    final next = {for (final s in list) s.id: s};
    for (final id in _sources.keys.toList()) {
      if (identical(next[id], _sources[id])) continue;
      _drop(id);
    }
    for (final s in next.values) {
      if (_sources.containsKey(s.id)) continue;
      _sources[s.id] = s;
      void l() => _refresh(s);
      _listeners[s.id] = l;
      s.addListener(l);
      _refresh(s);
    }
    notifyListeners();
  }

  void _drop(String id) {
    final s = _sources.remove(id);
    final l = _listeners.remove(id);
    if (s != null && l != null) s.removeListener(l);
    for (final key in _seen.remove(id) ?? const <String>{}) {
      onGone(reminderTag(id, key));
    }
  }

  void _refresh(ReminderSource s) {
    if (!identical(_sources[s.id], s)) return;
    if (s.ready) {
      final now = {for (final r in s.reminders) r.sourceKey: r};
      final prev = _seen[s.id];
      if (prev != null) {
        for (final e in now.entries) {
          if (!prev.contains(e.key)) onNew(reminderTag(s.id, e.key), s, e.value);
        }
        for (final key in prev) {
          if (!now.containsKey(key)) onGone(reminderTag(s.id, key));
        }
      }
      _seen[s.id] = now.keys.toSet();
    }
    notifyListeners();
  }

  /// 「N 件事等你」：各来源之和（来源之间不去重；来源内按 sourceKey 计一次）。
  int get count {
    var n = 0;
    for (final s in _sources.values) {
      n += {for (final r in s.reminders) r.sourceKey}.length;
    }
    return n;
  }

  /// 按 tag 找回提醒与它的来源（通知动作用）。
  (ReminderSource, Reminder)? lookup(String tag) {
    for (final s in _sources.values) {
      final prefix = '${s.id}|';
      if (!tag.startsWith(prefix)) continue;
      final key = tag.substring(prefix.length);
      for (final r in s.reminders) {
        if (r.sourceKey == key) return (s, r);
      }
    }
    return null;
  }

  @override
  void dispose() {
    for (final id in _sources.keys.toList()) {
      final s = _sources[id]!;
      s.removeListener(_listeners[id]!);
    }
    _sources.clear();
    _listeners.clear();
    _seen.clear();
    super.dispose();
  }
}

/// 当前 Host 的收件箱作为提醒来源：「需处理」的每张卡一条提醒，sourceKey 用卡 id（审批 / 提问按 (executionId, requestId)，
/// 推荐按 Core 的 sourceKey），所以同一派工新出现的一条审批也会单独通知（design §2「后台守候（P3）」）。
class InboxReminderSource implements ReminderSource {
  InboxReminderSource(this.model, {required this.hostId, required this.hostName});
  final InboxModel model;
  final String hostId;
  final String hostName;

  @override
  String get id => 'atelier:$hostId';

  @override
  bool get ready => model.hasLiveFrame;

  @override
  void addListener(VoidCallback listener) => model.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => model.removeListener(listener);

  @override
  List<Reminder> get reminders => [for (final it in model.need) _of(it)];

  Reminder _of(InboxItem it) {
    final notice = publicNoticeOf(it, hostName: hostName);
    final kind = switch (it.code) {
      'waiting_approval' => it.redLine ? ReminderKind.redLineApproval : ReminderKind.approval,
      'waiting_input' => ReminderKind.input,
      _ => ReminderKind.recommendation,
    };
    final detail = switch (kind) {
      ReminderKind.approval || ReminderKind.redLineApproval => _commandOf(it),
      ReminderKind.input => it.input?.message ?? (it.questions.firstOrNull?['question'] as String?) ?? it.entry.summary,
      ReminderKind.recommendation => it.entry.summary,
    };
    final lines = [
      if (detail.isNotEmpty) detail,
      if (it.title.isNotEmpty) it.title,
      if (kind == ReminderKind.redLineApproval) '命中红线 ${it.approval?.redLineLabel ?? ''}：需要在 App 里验证后处理'.trim(),
    ];
    return Reminder(
      sourceKey: it.id,
      kind: kind,
      publicNotice: notice,
      title: '${notice.member} ${notice.category}',
      body: lines.join('\n'),
      link: inboxLink(hostId, it.id),
    );
  }

  static String _commandOf(InboxItem it) {
    final s = it.approval?.subject;
    final cmd = s?['command'];
    if (cmd is String && cmd.isNotEmpty) return cmd;
    final tool = s?['tool'];
    return tool is String ? tool : '';
  }

  @override
  Future<ReminderOutcome> answer(String sourceKey, {required bool allow}) async {
    final it = model.byId(sourceKey);
    if (it == null || !it.need) return const ReminderOutcome('这条已处理');
    // 红线、提问、推荐只能进 App 处理（FR-009）；批量本就不出通知。
    if (it.approval == null || it.redLine) return const ReminderOutcome('请在 App 里处理');
    await model.answerApproval(it, allow ? 'allow' : 'deny');
    final r = model.results[it.id];
    if (r == null) return const ReminderOutcome('未送达');
    return ReminderOutcome(r.text, sent: r.state == ResultState.ok || r.state == ResultState.warn);
  }
}

/// 收件箱某一条的深链（`app/links.dart` 解析）。
String inboxLink(String hostId, String itemId) => Uri(scheme: 'orkestgo', host: 'inbox', queryParameters: {'host': hostId, 'item': itemId}).toString();
