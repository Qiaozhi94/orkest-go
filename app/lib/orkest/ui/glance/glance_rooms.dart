// 外屏详情要读 Room 的部分（F044 FR-019 / AC-025，定稿交互稿 AG-22「详情」）：只对当前与左右各一张订阅 `watchRoom`（至多 3 个，
// 随左右切换增减；离开外屏即全部取消）。详情各块的数据都取自 RoomView 与执行事件（RoomModel 已在订阅），
// 外屏不另外推导：
//   顶行 = 编号（列表行）· 项目（列表行）· 行为（最近一次派工的 `mode`，名字取 RoomView 的 `behaviors`）· 时长（本轮已运行 / 用时）；
//   成员与模型 = RoomModel.members + 该成员最近一次派工的 `combo_snapshot.model`；正在做什么 = 在跑的执行的最后一步 + 步数；
//   进度要点 = 交付件数（RoomView.outputs）——测试 x / y、改动 +N −M 在 RoomView 里没有字段，不画（T048 交付说明的缺口）；
//   最近 3 条 = 用户消息与成员回答按时间合排。
import 'package:flutter/foundation.dart';

import '../../api/orkest_api.dart';
import '../../security/action_policy.dart';
import '../../state/host_registry.dart';
import '../../state/room.dart';
import '../../web_models/format.dart';
import 'glance_deck.dart';

/// 当前卡左右各几张也订阅。
const glanceRoomWindow = 1;

class GlanceRooms extends ChangeNotifier {
  GlanceRooms(this.slot, this.policy);
  final HostSlot slot;
  final ActionPolicy policy;
  final Map<String, RoomModel> _models = {};
  bool _disposed = false;

  RoomModel? of(String roomId) => _models[roomId];

  Iterable<String> get watching => _models.keys;

  /// 只留 [roomIds] 的订阅（当前卡与左右各一张里的 Orkest 会话）。
  void keep(Iterable<String> roomIds) {
    if (_disposed) return;
    final want = roomIds.toSet();
    var changed = false;
    for (final id in [..._models.keys]) {
      if (want.contains(id)) continue;
      final m = _models.remove(id)!;
      m.removeListener(notifyListeners);
      m.dispose();
      changed = true;
    }
    for (final id in want) {
      if (_models.containsKey(id)) continue;
      _models[id] = RoomModel(slot, policy, id)..addListener(notifyListeners);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final m in _models.values) {
      m.removeListener(notifyListeners);
      m.dispose();
    }
    _models.clear();
    super.dispose();
  }
}

/// 当前卡与左右各一张的 Orkest 会话（dsh 卡不订阅 Room）。
List<String> roomWindowOf(List<GlanceCard> cards, int index) => [
  for (var i = index - glanceRoomWindow; i <= index + glanceRoomWindow; i++)
    if (i >= 0 && i < cards.length && !cards[i].isDsh) cards[i].id,
];

int _ms(Object? iso) => iso is String ? (DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0) : 0;

Map<String, Object?>? _latest(RoomModel? room, bool Function(Map<String, Object?> d) test) {
  if (room == null) return null;
  Map<String, Object?>? best;
  for (final d in room.dispatches) {
    if (!test(d)) continue;
    if (best == null || _ms(d['created_at']) > _ms(best['created_at'])) best = d;
  }
  return best;
}

/// 顶行的时长（UX-006 写法）：运行中与等你为本轮已运行时长（`12m30s`），已完成 / 已停止为 `用时 18m00s`，出错为 `1 小时前`，
/// 无法确认为 `无更新 6m00s`（列表级字段，DOC-054）。要读 Room 的几项在读到之前为空。
String glanceTimeOf(GlanceCard c, RoomModel? room, int now) {
  switch (c.tone) {
    case GlanceTone.unknown:
      return '无更新 ${elapsedText(now - c.lastActivityAt)}';
    case GlanceTone.error:
      final at = c.failure?.entry.at;
      return at == null ? '' : agoText(at, now: now);
    case GlanceTone.run || GlanceTone.wait || GlanceTone.start:
      if (c.isDsh) return '';
      final d = _latest(room, (d) => d['state'] == 'submitted' && d['submitted_at'] != null);
      return d == null ? '' : elapsedText(now - _ms(d['submitted_at']));
    case GlanceTone.done || GlanceTone.stopped:
      if (c.isDsh) return agoText(DateTime.fromMillisecondsSinceEpoch(c.lastActivityAt, isUtc: true).toIso8601String(), now: now);
      final d = _latest(room, (d) => d['settled_at'] != null && d['submitted_at'] != null);
      return d == null ? '' : '用时 ${elapsedText(_ms(d['settled_at']) - _ms(d['submitted_at']))}';
  }
}

const _modeLabels = {
  'implement': '实现',
  'discuss': '讨论',
  'verify': '检视',
  'plan': '规划',
  'research': '调研',
  'execute': '执行',
  'rework': '返工',
};

/// 行为：最近一次派工的 `mode`；名字取 RoomView 的 `behaviors`（与主屏同一份），没有时按固定译名。
String? behaviorOf(RoomModel? room) {
  final d = _latest(room, (d) => d['mode'] is String);
  final mode = d?['mode'] as String?;
  if (mode == null) return null;
  for (final b in room?.view?.behaviors ?? const <BehaviorView>[]) {
    if (b.mode == mode) return b.label;
  }
  return _modeLabels[mode] ?? mode;
}

/// 成员最近一次派工的模型名（`combo_snapshot.model`）。
String? modelOf(RoomModel room, String participantId) {
  final d = _latest(room, (d) => d['target_participant_id'] == participantId && (d['combo_snapshot'] as Map?)?['model'] is String);
  return (d?['combo_snapshot'] as Map?)?['model'] as String?;
}

/// 正在做什么：在跑（或等你）的执行的最后一步与步数；没有在跑的执行为 null。
({String text, int steps})? nowOf(RoomModel? room) {
  if (room == null) return null;
  for (final e in room.executions.reversed) {
    final state = e['observed_state'] as String?;
    if (!const {'running', 'starting', 'waiting_approval', 'waiting_input'}.contains(state)) continue;
    final trace = room.traces[e['execution_id'] as String];
    final last = trace?.steps.lastOrNull;
    final steps = trace?.steps.length ?? 0;
    final label = switch (state) {
      'waiting_approval' => '等你审批',
      'waiting_input' => '提问 · 等你回答',
      _ => last == null ? '思考中' : '${last.name}${last.detail.isEmpty ? '' : ' · ${_head(last.detail, 80)}'}',
    };
    return (text: label, steps: steps);
  }
  return null;
}

String _head(String text, int max) {
  final one = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return one.length <= max ? one : '${one.substring(0, max)}…';
}

/// 进度要点：交付件数（RoomView.outputs）。
int outputsOf(RoomModel? room) => room?.view?.outputs?.length ?? 0;

/// 一条最近的消息：用户消息或成员回答。
class GlanceMessage {
  const GlanceMessage({required this.mine, required this.who, required this.text, required this.at});
  final bool mine;
  final String who;
  final String text;
  final int at;
}

/// 最近 [n] 条：用户消息与成员回答按时间合排（回答取执行回答的正文，读到之前不列）。
List<GlanceMessage> recentOf(RoomModel? room, {int n = 3}) {
  if (room == null) return const [];
  final out = <GlanceMessage>[];
  for (final m in room.messages) {
    final body = '${m['body'] ?? ''}'.trim();
    if (body.isEmpty) continue;
    final mine = room.isUserMessage(m);
    final author = m['author_participant_id'] as String?;
    out.add(GlanceMessage(mine: mine, who: mine ? '你' : (author == null ? '成员' : room.memberLabel(author)), text: body, at: _ms(m['created_at'])));
  }
  for (final e in room.executions) {
    final text = room.answers[e['execution_id'] as String]?.text?.trim();
    if (text == null || text.isEmpty) continue;
    final d = room.dispatches.where((x) => x['dispatch_id'] == e['dispatch_id']).firstOrNull;
    final p = d?['target_participant_id'] as String?;
    out.add(GlanceMessage(mine: false, who: p == null ? '成员' : room.memberLabel(p), text: text, at: _ms(e['last_observed_at'] ?? d?['settled_at'] ?? d?['created_at'])));
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out.length <= n ? out : out.sublist(out.length - n);
}
