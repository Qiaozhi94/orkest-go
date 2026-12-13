// 外屏卡片的入选、状态与排序（F044 FR-019 / AC-025，定稿交互稿 AG-18 / AG-20 / AG-21）。纯函数，只用列表级数据：
// 任务 / 会话列表行（`watchTaskList` / `watchRoomList` 的标题、编号、项目、`inFlight`、`state`、最近活动时刻）+ 收件箱条目
// （`watchActionInbox` 按 room / task 归属）+ dsh 会话的只读模型（`DshCardModel`）+ 外屏本机的标记（[CoverMarks]：刚发出、已停止、
// 待归档）。所以首页、任务页、会话页的卡都能排序上色，不读 Room。
//
// 候选：未归档未关闭任务的主 Room、未归档的独立会话、通过成员判定的 dsh 会话（由 DshCardModel 给出）。状态：
//   刚发出（外屏刚派出、Host 还没开始跑）→ 等你（挂着需处理项；红线在前）→ 出错（挂着失败提醒）→ 无法确认（挂着「状态未知」
//   提醒：派工 submitted 而执行状态读不到，不算运行中，DOC-053）→ 运行中（会话仍打开且 `inFlight`、或 dsh 在跑；已结束的会话即使
//   还有 submitted 派工也不算，DOC-055）→ 已停止（外屏上停过、之后没有新的等你）→ 已完成（以上都不是）。
// 同档按最近活动时刻倒序。首页只取「没完成的 + 当天完成的」；任务 / 会话卡片页列全部（含更早完成的）。
import '../../dsh_sessions/dsh_cards.dart';
import '../../state/inbox.dart';

enum GlanceTone { start, wait, error, unknown, run, stopped, done }

extension GlanceToneX on GlanceTone {
  /// 状态的字样：卡片上不写（颜色与形状优先），只进无障碍标签（交互稿 C2_ARIA）。
  String get text => switch (this) {
    GlanceTone.start => '刚发出，可停止',
    GlanceTone.wait => '等你处理',
    GlanceTone.error => '出错',
    GlanceTone.unknown => '无法确认',
    GlanceTone.run => '运行中',
    GlanceTone.stopped => '已停止',
    GlanceTone.done => '已完成',
  };

  /// 进行中（卡片左滑露出「停止」）；其余为已结束（露出「归档」）。
  bool get live => this == GlanceTone.start || this == GlanceTone.wait || this == GlanceTone.unknown || this == GlanceTone.run;
}

enum GlanceKind { task, solo, dsh }

/// 失败提醒的码（「出错」档）。
const glanceFailureCodes = {'failed', 'coordinator_failed'};

class GlanceCard {
  const GlanceCard({
    required this.id,
    required this.kind,
    required this.title,
    required this.tone,
    required this.lastActivityAt,
    this.taskId,
    this.taskKey,
    this.project,
    this.goal,
    this.redLine = false,
    this.pending = const [],
    this.failure,
    this.unknown,
    this.open = true,
    this.comboLabel,
    this.dsh,
    this.startedDispatchId,
    this.latestDispatchId,
  });

  /// Orkest 会话为 `roomId`，dsh 会话为 `sessionId`。
  final String id;
  final GlanceKind kind;
  final String title;
  final GlanceTone tone;

  /// 最近活动时刻（毫秒）。
  final int lastActivityAt;
  final String? taskId;

  /// 任务编号（`ATL-12`）；独立会话与 dsh 会话为 null。
  final String? taskKey;

  /// 所属项目的名字（列表行的 `projectTitle`）。
  final String? project;

  /// 任务目标（详情里没有回答时的退路）。
  final String? goal;
  final bool redLine;

  /// 挂在这个会话上的需处理项（红线在前，其余按时间倒序）。
  final List<InboxItem> pending;
  final InboxItem? failure;
  final InboxItem? unknown;

  /// 会话仍打开（`RoomListRow.state = active`）。
  final bool open;

  /// 列表行的最近组合标签。
  final String? comboLabel;
  final DshCard? dsh;

  /// 外屏刚派出的那次派工（「停止」即取消它）。
  final String? startedDispatchId;
  final String? latestDispatchId;

  bool get isDsh => kind == GlanceKind.dsh;
  bool get isTask => kind == GlanceKind.task;

  /// 编号位：任务编号；独立会话写「会话」，dsh 会话写「dsh」（交互稿 key）。
  String get keyText => taskKey ?? (isDsh ? 'dsh' : '会话');

  /// 审批与提问（首页「等你」卡与详情「等你的事」）；推荐在详情的「推荐」块里处理。
  List<InboxItem> get asks => [for (final i in pending) if (i.code != 'recommendation_pending') i];

  /// 待采纳的推荐。
  List<InboxItem> get recommendations => [for (final i in pending) if (i.code == 'recommendation_pending') i];

  /// 最急的那件。
  InboxItem? get top => asks.firstOrNull ?? pending.firstOrNull;

  /// 档位序（越小越靠前）。
  double get rank => switch (tone) {
    GlanceTone.start => -1,
    GlanceTone.wait => redLine ? 0 : 1,
    GlanceTone.error => 2,
    GlanceTone.unknown => 3,
    GlanceTone.run => 4,
    GlanceTone.stopped => 4.5,
    GlanceTone.done => 5,
  };
}

/// 外屏本机的标记：列表级数据里没有「刚发出」「已停止」两种状态，也不该等 Host 归档完才把卡拿走（4 s 可撤销）。
class CoverMarks {
  /// 外屏刚派出的：roomId → (派工 id, 标题, 是任务, 时刻毫秒)。Host 开始跑（`inFlight`）或出现别的状态即不再算「刚发出」。
  final Map<String, ({String? dispatchId, String title, bool task, int at})> started = {};

  /// 外屏上停过的：id → 时刻毫秒。之后出现的等你 / 出错照常显示；外屏再发消息即清除。
  final Map<String, int> stopped = {};
  final Map<String, String> stoppedDispatch = {};

  /// 左滑归档、还在 4 s 撤销窗口里的（先从列表里拿走，到点才发给 Host）。
  final Set<String> hidden = {};
}

int _ms(Object? iso) => iso is String ? (DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0) : 0;

int _needOrder(InboxItem a, InboxItem b) {
  if (a.redLine != b.redLine) return a.redLine ? -1 : 1;
  return b.at.compareTo(a.at);
}

class _Acc {
  final pending = <InboxItem>[];
  InboxItem? failure;
  InboxItem? unknown;
}

/// 同一天（本机时区）。
bool sameDay(int a, int b) {
  final x = DateTime.fromMillisecondsSinceEpoch(a);
  final y = DateTime.fromMillisecondsSinceEpoch(b);
  return x.year == y.year && x.month == y.month && x.day == y.day;
}

/// 按 FR-019 的规则排出全部外屏卡片。[tasks] / [rooms] 是列表行的 JSON；[inbox] 是收件箱展开的卡；[dsh] 是通过判定的
/// dsh 会话（清单未就绪时传空）；[now] 毫秒。
List<GlanceCard> glanceCardsOf({
  required List<Map<String, Object?>> tasks,
  required List<Map<String, Object?>> rooms,
  required List<InboxItem> inbox,
  List<DshCard> dsh = const [],
  CoverMarks? marks,
  required int now,
}) {
  final roomById = {for (final r in rooms) r['roomId'] as String: r};
  final taskRoom = <String, String>{};
  final candidates =
      <String, ({GlanceKind kind, String title, int last, String? taskId, String? key, String? project, String? goal, bool open, bool inFlight, String? combo})>{};

  for (final t in tasks) {
    if (t['lifecycle'] != 'open') continue;
    final roomId = t['roomId'] as String?;
    if (roomId == null) continue;
    final room = roomById[roomId];
    taskRoom[t['taskId'] as String] = roomId;
    final last = [_ms(t['lastActivityAt']), _ms(room?['lastActivityAt'])].reduce((a, b) => a > b ? a : b);
    candidates[roomId] = (
      kind: GlanceKind.task,
      title: (t['title'] as String?) ?? (room?['title'] as String?) ?? '',
      last: last,
      taskId: t['taskId'] as String,
      key: t['key'] as String?,
      project: (t['projectTitle'] as String?) ?? (room?['projectTitle'] as String?),
      goal: t['goal'] as String?,
      open: room == null || room['state'] != 'ended',
      inFlight: room == null ? t['status'] == 'running' : room['inFlight'] == true,
      combo: ((room?['lastCombo'] as Map?)?['label']) as String?,
    );
  }
  for (final r in rooms) {
    if (r['taskId'] != null || r['archivedAt'] != null) continue;
    final roomId = r['roomId'] as String;
    candidates[roomId] = (
      kind: GlanceKind.solo,
      title: (r['title'] as String?) ?? '',
      last: _ms(r['lastActivityAt']),
      taskId: null,
      key: null,
      project: r['projectTitle'] as String?,
      goal: null,
      open: r['state'] != 'ended',
      inFlight: r['inFlight'] == true,
      combo: ((r['lastCombo'] as Map?)?['label']) as String?,
    );
  }
  // 外屏刚派出、列表里还没有的那张（Host 推下一帧列表之前）；列表里已有（含已归档 / 已关闭）的以列表为准。
  final known = {...roomById.keys, for (final t in tasks) ?t['roomId'] as String?};
  marks?.started.forEach((roomId, s) {
    if (known.contains(roomId)) return;
    candidates.putIfAbsent(
      roomId,
      () => (
        kind: s.task ? GlanceKind.task : GlanceKind.solo,
        title: s.title,
        last: s.at,
        taskId: null,
        key: null,
        project: null,
        goal: s.title,
        open: true,
        inFlight: false,
        combo: null,
      ),
    );
  });

  final acc = <String, _Acc>{};
  for (final it in inbox) {
    var roomId = it.entry.roomId;
    if (!candidates.containsKey(roomId)) {
      final byTask = it.entry.taskId == null ? null : taskRoom[it.entry.taskId];
      if (byTask == null) continue;
      roomId = byTask;
    }
    final a = acc.putIfAbsent(roomId, _Acc.new);
    if (it.need) {
      a.pending.add(it);
    } else if (glanceFailureCodes.contains(it.code)) {
      if (a.failure == null || it.at.isAfter(a.failure!.at)) a.failure = it;
    } else if (it.code == 'unknown') {
      if (a.unknown == null || it.at.isAfter(a.unknown!.at)) a.unknown = it;
    }
  }

  final out = <GlanceCard>[];
  for (final e in candidates.entries) {
    if (marks != null && marks.hidden.contains(e.key)) continue;
    final c = e.value;
    final a = acc[e.key];
    final latestDispatchId = roomById[e.key]?['latestDispatchId'] as String?;
    final stoppedDispatchId = marks?.stoppedDispatch[e.key];
    final stoppedAt = latestDispatchId == null || latestDispatchId == stoppedDispatchId ? marks?.stopped[e.key] : null;
    // 停过之后：此前的等你 / 出错 / 状态未知随这一轮作废，只认之后出现的。
    bool after(InboxItem? i) => i != null && (stoppedAt == null || i.at.millisecondsSinceEpoch > stoppedAt);
    final pending = [...?a?.pending.where(after)]..sort(_needOrder);
    final started = known.contains(e.key) ? null : marks?.started[e.key];
    final GlanceTone tone;
    if (pending.isNotEmpty) {
      tone = GlanceTone.wait;
    } else if (after(a?.failure)) {
      tone = GlanceTone.error;
    } else if (after(a?.unknown)) {
      tone = GlanceTone.unknown;
    } else if (stoppedAt != null && (!c.inFlight || c.last <= stoppedAt)) {
      tone = GlanceTone.stopped;
    } else if (started != null && !c.inFlight) {
      tone = GlanceTone.start;
    } else if (c.open && c.inFlight) {
      tone = GlanceTone.run;
    } else {
      tone = GlanceTone.done;
    }
    out.add(
      GlanceCard(
        id: e.key,
        kind: c.kind,
        title: c.title,
        tone: tone,
        lastActivityAt: c.last,
        taskId: c.taskId,
        taskKey: c.key,
        project: c.project,
        goal: c.goal,
        redLine: pending.any((i) => i.redLine),
        pending: pending,
        failure: a?.failure,
        unknown: a?.unknown,
        open: c.open,
        comboLabel: c.combo,
        startedDispatchId: started?.dispatchId,
        latestDispatchId: latestDispatchId,
      ),
    );
  }
  for (final d in dsh) {
    if (marks != null && marks.hidden.contains(d.id)) continue;
    final stoppedAt = marks?.stopped[d.id];
    final tone = stoppedAt != null && d.lastActivityAt <= stoppedAt
        ? GlanceTone.stopped
        : (d.running ? GlanceTone.run : GlanceTone.done);
    out.add(GlanceCard(id: d.id, kind: GlanceKind.dsh, title: d.title, tone: tone, lastActivityAt: d.lastActivityAt, dsh: d));
  }
  out.sort((a, b) {
    final r = a.rank.compareTo(b.rank);
    return r != 0 ? r : b.lastActivityAt.compareTo(a.lastActivityAt);
  });
  return out;
}

/// 首页的「全部进行中」：没完成的 + 当天完成的（AG-18）。
List<GlanceCard> homeCardsOf(List<GlanceCard> all, int now) => [
  for (final c in all)
    if (c.tone != GlanceTone.done || sameDay(c.lastActivityAt, now)) c,
];

/// 任务卡片页（AG-20）：全部任务。
List<GlanceCard> taskCardsOf(List<GlanceCard> all) => [for (final c in all) if (c.isTask) c];

/// 会话卡片页（AG-21）：独立会话与 dsh 会话。
List<GlanceCard> sessionCardsOf(List<GlanceCard> all) => [for (final c in all) if (!c.isTask) c];

/// 一张卡的无障碍标签：编号 标题，状态，时间（交互稿 c2aria）。
String glanceAriaOf(GlanceCard c, String time) => [
  '${c.keyText} ${c.title}',
  c.tone.text,
  if (time.isNotEmpty) time,
].join('，');
