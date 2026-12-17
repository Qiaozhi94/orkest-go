// 外屏（F044 FR-019 / US-011 / AC-025，定稿交互稿 AG-18–AG-30，用户 2026-11-29 确认）：手表式四向翻页（[CoverPager]）——
// 首页居中，手指下滑 → 额度、左滑 → 任务、右滑 → 会话、上滑 → 新建。
// · 首页：按屏幕高度放满进行中的卡片（[homeCardsOf]：没完成的 + 当天完成的，排序见 glance_deck.dart），放不下的进「+N ›」
//   （可滚动的独立列表）；最前一张若是「等你」则放大、完整显示问题与「拒绝 / 允许」或「回答 ›」；刚发出的卡带「停止」。
// · 任务 / 会话卡片页：上下滚动；卡片上左滑露出「停止」（先确认）或「归档」（4 s 内可撤销，到点才发给 Host）；页头「‹ 首页」。
// · 额度页：一个执行器一张卡，放不下进「+N ›」；点卡看额度详情。
// · 新建页：切任务 / 会话，项目、行为、成员三枚胶囊，输入框约占半屏；发出后首页最前一张新卡带「停止」。
// 系统锁屏时外屏只有系统锁屏（App 不在锁屏上显示，用户 2026-12-02），解锁后即本界面。写操作都经 `action_policy` 与连接状态闸（断线时页头写原因、按钮置灰）。外屏停在哪件事写进接续目标（开盖后主屏打开它，
// NFR-007）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/services.dart';
import '../../dsh_sessions/dsh_cards.dart';
import '../../security/action_policy.dart';
import '../../state/connection_machine.dart';
import '../../state/current_host.dart';
import '../../state/inbox.dart';
import '../../state/runtime.dart';
import '../../state/start.dart';
import '../../voice/voice_input.dart';
import '../adaptive/nav_state.dart';
import 'cover_actions.dart';
import 'cover_archive_queue.dart';
import 'cover_gate.dart';
import 'cover_pager.dart';
import 'glance_cards.dart';
import 'glance_deck.dart';
import 'glance_detail.dart';
import 'glance_layout.dart';
import 'glance_palette.dart';
import 'glance_quota.dart';
import 'glance_rooms.dart';
import 'glance_voice.dart';
import 'glance_widgets.dart';

/// 外屏各页共用的东西（模型、订阅、语音、写操作）。
class GlanceContext {
  GlanceContext({
    required this.current,
    required this.services,
    required this.rooms,
    required this.voice,
    required this.dsh,
    required this.runtime,
    required this.marks,
    required this.actions,
    required this.archives,
  });
  final CurrentHost current;
  final AppServices services;
  final GlanceRooms rooms;
  final CoverVoice voice;
  final DshCardModel dsh;
  final RuntimeModel runtime;
  final CoverMarks marks;
  final CoverActions actions;
  final CoverArchiveQueue archives;

  InboxModel? get inbox => current.inbox;
  ActionPolicy get policy => current.policy;
  int get now => services.clock().millisecondsSinceEpoch;
  String get hostName => current.slot?.profile.name ?? '';

  /// 写按钮置灰的原因（连接不在 live）；null = 可写。
  String? get blocked => current.slot == null ? '没有连上 Host' : writeBlockedLabel(current.slot!.state.value);

  /// 冷启动 / 恢复前台建连宽限期内（BUG-20261216001）：外屏转圈提示「连接中…」，不报离线告警。
  bool get connecting => current.slot?.state.value is Connecting;

  /// 外屏界面要跟着变的一切。
  Listenable get listenable {
    final lists = current.lists;
    return Listenable.merge([current.slot!.state, ?current.inbox, ?lists?.tasks, ?lists?.rooms, dsh, runtime, rooms, voice, archives]);
  }

  /// 全部外屏卡片（排序见 glance_deck.dart）。
  List<GlanceCard> cards() {
    final lists = current.lists;
    if (lists == null) return const [];
    return glanceCardsOf(tasks: lists.tasks.rows, rooms: lists.rooms.rows, inbox: inbox?.items ?? const [], dsh: dsh.cards, marks: marks, now: now)
        .where((card) => !archives.hidden.contains(card.id)).toList();
  }
}

class GlanceHome extends StatefulWidget {
  const GlanceHome({super.key, required this.current, required this.services});
  final CurrentHost current;
  final AppServices services;

  @override
  State<GlanceHome> createState() => _GlanceHomeState();
}

class _GlanceHomeState extends State<GlanceHome> with WidgetsBindingObserver {
  late final GlanceContext _g;
  late final CoverContinuation _holder;
  late final StartModel _start;
  late final Listenable _surfaceLists;
  CoverPage _page = CoverPage.home;

  /// 用户在外屏上选过（翻页、点卡）：之前接续目标只在首页最前一张上，不覆盖主屏原本停的位置。
  bool _chosen = false;
  bool _detailOpen = false;
  bool _startLoaded = false;

  String? _toast;
  Timer? _toastTimer;

  // 新建页。
  bool _newTask = true;
  String? _projectId;
  final Map<bool, String> _behavior = {true: 'implement', false: 'discuss'};
  final Set<String> _overviewAsked = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final container = ProviderScope.containerOf(context, listen: false);
    _holder = container.read(coverContinuationProvider);
    final slot = widget.current.slot!;
    final policy = widget.current.policy;
    final session = container.read(startSessionsProvider).forHost(slot.profile.hostId);
    final dsh = DshCardModel(slot);
    _g = GlanceContext(
      current: widget.current,
      services: widget.services,
      rooms: GlanceRooms(slot, policy),
      voice: CoverVoice(
        container.read(voiceInputProvider),
        drafts: session.drafts,
        clock: widget.services.clock,
      ),
      dsh: dsh,
      runtime: RuntimeModel(slot, clock: widget.services.clock),
      marks: CoverMarks(),
      actions: CoverActions(slot, policy, dsh),
      archives: container.read(coverArchiveQueueProvider(slot.profile.hostId)),
    );
    _start = StartModel(slot, policy, session);
    final lists = widget.current.lists;
    _surfaceLists = Listenable.merge([?lists?.tasks, ?lists?.rooms]);
    _surfaceLists.addListener(_reconcileMarks);
  }

  void _reconcileMarks() {
    final lists = _g.current.lists;
    if (lists == null) return;
    final marks = _g.marks;
    final roomIds = {
      for (final row in lists.tasks.rows) ?row['roomId'] as String?,
      for (final row in lists.rooms.rows) ?row['roomId'] as String?,
    };
    marks.started.removeWhere((roomId, _) => roomIds.contains(roomId));
    for (final row in lists.rooms.rows) {
      final roomId = row['roomId'];
      final dispatchId = row['latestDispatchId'];
      if (dispatchId != null && marks.stoppedDispatch[roomId] != null && marks.stoppedDispatch[roomId] != dispatchId) {
        marks.stoppedDispatch.remove(roomId);
        marks.stopped.remove(roomId);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _page == CoverPage.quota) {
      unawaited(_g.runtime.refreshIfStale());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _toastTimer?.cancel();
    _surfaceLists.removeListener(_reconcileMarks);
    _g.rooms.dispose();
    // 停在 dsh 卡上离开外屏：开盖时主壳要用最新清单重判，dsh 会话清单的订阅交给接续目标，主壳重判完再释放。
    if (_g.current.snapshotsRevoked) {
      _holder.take();
      _holder.releaseKeepAlive();
      _g.dsh.dispose();
    } else if (_holder.target is CoverDshTarget) {
      _holder.keepAlive = _g.dsh.dispose;
    } else {
      _g.dsh.dispose();
    }
    _g.runtime.dispose();
    _g.voice.dispose();
    _start.dispose();
    super.dispose();
  }

  void _toastOf(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  void _go(CoverPage p) {
    if (_g.voice.recording) return;
    setState(() {
      _page = p;
      _chosen = true;
    });
    if (p == CoverPage.quota) {
      unawaited(_g.runtime.refreshIfStale());
    }
    if (p == CoverPage.compose && !_startLoaded) {
      _startLoaded = true;
      unawaited(_start.load());
    }
  }

  /// 接续目标：首页最前一张（用户没选过时标记为未选）。详情开着时由详情写；原来那张从外屏上消失了（结束、被判为成员会话…）
  /// 时保留原目标，开盖由主壳重判。
  void _target(List<GlanceCard> home) {
    if (_detailOpen || home.isEmpty) return;
    final had = _holder.target;
    if (_chosen && had != null) return;
    final hadId = switch (had) {
      CoverRoomTarget(:final roomId) => roomId,
      CoverDshTarget(:final sessionId) => sessionId,
      _ => null,
    };
    if (hadId != null && !home.any((c) => c.id == hadId)) return;
    final c = home.first;
    _holder.target = c.isDsh
        ? CoverDshTarget(c.id, title: c.title, chosen: _chosen)
        : CoverRoomTarget(c.id, title: c.title, task: c.isTask, chosen: _chosen);
  }

  Future<void> _open(GlanceCard c, List<GlanceCard> Function() scope) async {
    _chosen = true;
    _detailOpen = true;
    try {
      await Navigator.of(context).push(glanceRoute<void>('detail', (_) => GlanceDetail(g: _g, scope: scope, initialId: c.id, onTarget: (t) => _holder.target = t)));
    } finally {
      _detailOpen = false;
    }
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- 停止与归档

  Future<void> _swipeAction(GlanceCard c) async {
    if (c.tone.live) {
      final ok = await Navigator.of(context).push<bool>(glanceRoute<bool>('confirm', (_) => _StopConfirm(card: c)));
      if (ok == true) await _stop(c);
    } else {
      _archive(c);
    }
  }

  Future<void> _stop(GlanceCard c) async {
    final r = await _g.actions.stop(c);
    if (!mounted) return;
    if (r.ok) {
      setState(() {
        if (c.tone == GlanceTone.start) {
          _g.marks.started.remove(c.id);
        }
        if (r.stopped) {
          _g.marks.stopped[c.id] = _g.now;
          final id = c.latestDispatchId ?? c.startedDispatchId;
          if (id != null) _g.marks.stoppedDispatch[c.id] = id;
        }
      });
    }
    _toastOf(r.text);
  }

  void _archive(GlanceCard c) => _g.archives.schedule(c, _g.actions.archive);

  // ---------------------------------------------------------------- 新建

  Future<bool> _create(String text) async {
    _start.goal = text;
    if (_newTask) {
      _start.behavior = _behavior[true]!;
      _start.projectId = _projectId;
    } else {
      _start.roomMode = _behavior[false];
    }
    final out = await _start.submit(task: _newTask, onAccepted: _g.voice.drafts.clearOnAccepted('new'));
    if (!mounted) return out is Started || out is StartedWithoutDispatch;
    switch (out) {
      case Started(:final roomId, :final title, :final dispatchId, :final task):
        setState(() {
          _g.marks.started[roomId] = (dispatchId: dispatchId, title: title, task: task, at: _g.now);
          _page = CoverPage.home;
        });
        _toastOf('已发送');
        return true;
      case StartedWithoutDispatch(:final reason):
        setState(() => _page = CoverPage.home);
        _toastOf('已建好，但没有派出：$reason');
        return true;
      default:
        return false;
    }
  }

  // ---------------------------------------------------------------- 构建

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final composeKeyboardOpen = _page == CoverPage.compose && MediaQuery.viewInsetsOf(context).bottom > 0;
    return ColoredBox(
      key: const Key('glance-home'),
      color: p.bg,
      child: GlanceFrame(
        avoidKeyboard: composeKeyboardOpen,
        child: ListenableBuilder(
          listenable: Listenable.merge([_g.listenable, _start]),
          builder: (context, _) {
            final all = _g.cards();
            final home = homeCardsOf(all, _g.now);
            _target(home);
            for (final c in home.take(6)) {
              if (c.isDsh && _overviewAsked.add(c.id)) unawaited(_g.dsh.loadOverview(c.id));
            }
            return Stack(
              children: [
                Positioned.fill(
                  child: CoverPager(
                    page: _page,
                    locked: _g.voice.recording || composeKeyboardOpen,
                    onPage: _go,
                    builder: (context, page) => switch (page) {
                      CoverPage.home => _homePage(home),
                      CoverPage.quota => _quotaPage(),
                      CoverPage.tasks => _listPage(taskCardsOf(all), '任务', () => taskCardsOf(_g.cards())),
                      CoverPage.sessions => _listPage(sessionCardsOf(all), '会话', () => sessionCardsOf(_g.cards())),
                      CoverPage.compose => _composePage(keyboardOpen: composeKeyboardOpen),
                    },
                  ),
                ),
                Positioned(left: 8, right: 8, bottom: 8, child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (_toast != null) _bottomBar(p),
                  CoverArchiveNotices(queue: _g.archives),
                ])),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _bottomBar(CoverPalette p) {
    return Material(
      key: const Key('glance-toast'),
      color: p.dark ? p.card2 : p.ink,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(_toast!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: p.dark ? p.ink : p.bg)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _blockedPill(CoverPalette p) {
    if (_g.connecting) {
      return Container(
        key: const Key('glance-connecting'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(999)),
        child: Text('连接中…', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.mute)),
      );
    }
    final b = _g.blocked;
    if (b == null) return const SizedBox.shrink();
    return Container(
      key: const Key('glance-offline'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: p.errBg, borderRadius: BorderRadius.circular(999)),
      child: Text(b, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.amber)),
    );
  }

  // ---------------------------------------------------------------- 首页（AG-18）

  Widget _homePage(List<GlanceCard> home) {
    final p = CoverPalette.of(context);
    final need = home.where((c) => c.tone == GlanceTone.wait).length;
    final loaded = widget.current.lists?.tasks.loaded == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 34,
          child: Row(
            children: [
              const SizedBox(width: 10),
              if (_g.connecting)
                SizedBox(
                  key: const Key('glance-connecting-spinner'),
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: p.mute),
                )
              else
                Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: _g.blocked == null ? p.green : p.faint)),
              const SizedBox(width: 6),
              Flexible(
                child: Text(_g.hostName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: p.ink)),
              ),
              if (need > 0) ...[
                const SizedBox(width: 6),
                Semantics(
                  label: '$need 件等你处理',
                  excludeSemantics: true,
                  child: Container(
                    key: const Key('glance-need'),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: p.amber, borderRadius: BorderRadius.circular(999)),
                    child: Text('$need', style: coverMono.copyWith(fontSize: 11, fontWeight: FontWeight.w800, color: p.on)),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Flexible(child: _blockedPill(p)),
              const SizedBox(width: 8),
            ],
          ),
        ),
        Expanded(
          child: home.isEmpty
              ? Center(child: Text(loaded ? '没有进行中的任务或会话' : '正在读取…', style: TextStyle(color: p.mute)))
              : LayoutBuilder(builder: (context, box) => _fit(home, box.maxHeight)),
        ),
        SizedBox(
          height: 16,
          child: Center(child: Text('↑ 新建', style: TextStyle(fontSize: 10.5, color: p.faint))),
        ),
      ],
    );
  }

  /// 按高度放满：最前一张「等你」放大，其余紧凑；放不下的进「+N ›」。
  Widget _fit(List<GlanceCard> home, double height) {
    const gap = 6.0;
    final more = 34 * glanceScale(context);
    final items = <Widget>[];
    var used = 0.0;
    var shown = 0;
    for (final (i, c) in home.indexed) {
      final big = i == 0 && c.tone == GlanceTone.wait && c.top != null;
      var h = big ? bigCardHeight(context) : (c.tone == GlanceTone.start ? startCardHeight(context) : compactCardHeight(context));
      final rest = home.length - i - 1;
      // 每张卡下面都带 gap；放不下时最后还要留「+N ›」。
      final need = used + h + gap + (rest > 0 ? more : 0);
      if (need > height) {
        if (big && used + compactCardHeight(context) + gap + (rest > 0 ? more : 0) <= height) {
          h = compactCardHeight(context);
        } else {
          break;
        }
      }
      items.add(Padding(
        padding: EdgeInsets.only(bottom: gap, left: 8, right: 8),
        child: _tile(c, () => homeCardsOf(_g.cards(), _g.now), big: big && h == bigCardHeight(context), height: h),
      ));
      used += h + gap;
      shown++;
    }
    final rest = home.length - shown;
    return ClipRect(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...items,
          if (rest > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                height: more,
                child: GlanceBtn(
                  key: const Key('glance-more'),
                  label: '+$rest ›',
                  onPressed: () => Navigator.of(context).push(glanceRoute<void>('all', (_) => _AllList(home: this))),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tile(GlanceCard c, List<GlanceCard> Function() scope, {bool big = false, double? height}) {
    final inbox = _g.inbox;
    final ask = big ? c.top : null;
    return GlanceTile(
      card: c,
      now: _g.now,
      height: height,
      onTap: () => _open(c, scope),
      onStop: _g.blocked != null ? null : () => _stop(c),
      ask: ask == null
          ? null
          : GlanceAsk(
              item: ask,
              onCard: true,
              blocked: _g.blocked,
              result: inbox?.results[ask.id],
              onAllow: () => inbox?.answerApproval(ask, 'allow'),
              onDeny: () => inbox?.answerApproval(ask, 'deny'),
              onAnswer: () => _open(c, scope),
            ),
    );
  }

  // ---------------------------------------------------------------- 任务 / 会话卡片页（AG-20 / AG-21）

  Widget _listPage(List<GlanceCard> cards, String title, List<GlanceCard> Function() scope) {
    final p = CoverPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlanceHeader(
          title: title,
          back: () => _go(CoverPage.home),
          backLabel: '‹ 首页',
          trailing: Text('${cards.length}', style: coverMono.copyWith(fontSize: 12, color: p.mute)),
        ),
        Expanded(
          child: cards.isEmpty
              ? Center(child: Text('没有$title', style: TextStyle(color: p.mute)))
              : ListView.builder(
                  key: Key('glance-list:$title'),
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                  itemCount: cards.length,
                  itemBuilder: (context, i) {
                    final c = cards[i];
                    return Padding(
                      key: ValueKey(c.id),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: GlanceSwipeCard(
                        card: c,
                        enabled: _g.blocked == null,
                        onAction: () => _swipeAction(c),
                        child: _tile(c, scope),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- 额度（AG-19）

  Widget _quotaPage() {
    final p = CoverPalette.of(context);
    final view = _g.runtime.view;
    final quotas = view == null ? const <CoverQuota>[] : coverQuotasOf(view.executors);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlanceHeader(
          title: '额度',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (l, t) in [(QuotaLevel.green, '<$quotaWarnPercent'), (QuotaLevel.yellow, '$quotaWarnPercent+'), (QuotaLevel.red, '$quotaHotPercent+')]) ...[
                Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: quotaColorOf(p, l))),
                const SizedBox(width: 2),
                Text(t, style: coverMono.copyWith(fontSize: 10, color: p.mute)),
                const SizedBox(width: 5),
              ],
            ],
          ),
        ),
        Expanded(
          child: quotas.isEmpty
              ? Center(child: Text('正在读取…', style: TextStyle(color: p.mute)))
              : LayoutBuilder(builder: (context, box) => _fitQuota(quotas, box.maxHeight)),
        ),
      ],
    );
  }

  Widget _fitQuota(List<CoverQuota> quotas, double height) {
    const gap = 6.0;
    final more = 34 * glanceScale(context);
    final items = <Widget>[];
    var used = 0.0;
    var shown = 0;
    for (final (i, q) in quotas.indexed) {
      final h = quotaCardHeight(context, q);
      final rest = quotas.length - i - 1;
      if (used + h + gap + (rest > 0 ? more : 0) > height) break;
      items.add(Padding(
        padding: const EdgeInsets.only(bottom: gap, left: 8, right: 8),
        child: QuotaCard(quota: q, now: _g.now, onTap: () => _openUsage(q)),
      ));
      used += h + gap;
      shown++;
    }
    final rest = quotas.length - shown;
    return ClipRect(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...items,
          if (rest > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                height: more,
                child: GlanceBtn(
                  key: const Key('glance-qmore'),
                  label: '+$rest ›',
                  onPressed: () => Navigator.of(context).push(glanceRoute<void>('quota-all', (_) => _QuotaAll(home: this))),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _openUsage(CoverQuota q) {
    unawaited(_g.runtime.refreshIfStale());
    Navigator.of(context).push(glanceRoute<void>('usage', (_) => _UsagePage(home: this, executorId: q.executorId)));
  }

  // ---------------------------------------------------------------- 新建（AG-23 / AG-24）

  Widget _composePage({required bool keyboardOpen}) {
    final p = CoverPalette.of(context);
    final s = _start;
    final project = s.projects.where((x) => x.projectId == _projectId).firstOrNull;
    final projectName = project?.title ?? '无项目';
    final behaviors = _newTask ? const ['implement', 'discuss'] : const ['discuss', 'verify', 'implement'];
    final b = _behavior[_newTask]!;
    final combos = s.availableCombos;
    final combo = combos.where((c) => c.comboRef == s.comboRef).firstOrNull;
    Widget seg(String label, bool task) => Expanded(
      child: Semantics(
        button: true,
        selected: _newTask == task,
        label: label,
        excludeSemantics: true,
        child: GestureDetector(
          key: Key('glance-dest:${task ? 'task' : 'session'}'),
          onTap: () => setState(() => _newTask = task),
          child: Container(
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: _newTask == task ? p.card : Colors.transparent, borderRadius: BorderRadius.circular(16)),
            child: Text(label, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: _newTask == task ? p.ink : p.mute)),
          ),
        ),
      ),
    );
    Widget chip(String key, String text, String semantic, VoidCallback? onTap, {bool tint = false}) => Semantics(
      button: true,
      label: semantic,
      excludeSemantics: true,
      child: GestureDetector(
        key: Key('glance-chip:$key'),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(color: tint ? p.tint : p.card2, borderRadius: BorderRadius.circular(999)),
          child: Text('$text ▾', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tint ? p.blue : p.ink)),
        ),
      ),
    );
    final projectIds = <String?>[null, for (final x in s.projects) x.projectId];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!keyboardOpen) ...[
          GlanceHeader(title: '新建', trailing: Flexible(child: _blockedPill(p))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(color: p.card2, borderRadius: BorderRadius.circular(18)),
              child: Row(children: [seg('任务', true), seg('会话', false)]),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (_newTask)
                  chip('project', projectName, '项目：$projectName，点一下切换', () {
                    final i = projectIds.indexOf(_projectId);
                    setState(() => _projectId = projectIds[(i + 1) % projectIds.length]);
                  }),
                chip('behavior', _behaviorLabel(b), '行为：${_behaviorLabel(b)}，点一下切换', tint: true, () {
                  setState(() => _behavior[_newTask] = behaviors[(behaviors.indexOf(b) + 1) % behaviors.length]);
                }),
                chip('member', combo == null ? (s.options == null ? '读取中' : '没有可用成员') : '@${combo.comboLabel}', '交给 ${combo?.comboLabel ?? '成员'}，点一下切换',
                    combos.isEmpty
                        ? null
                        : () {
                            final i = combos.indexWhere((c) => c.comboRef == s.comboRef);
                            s.set(() => s.comboRef = combos[(i + 1) % combos.length].comboRef);
                          }),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(
          key: const Key('glance-compose-editor'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
            child: GlanceComposer(
              voice: _g.voice,
              draftKey: 'new',
              tall: true,
              target: _newTask ? '新任务 · $projectName' : '新会话',
              blocked: _g.blocked ?? (s.submitting ? '发送中…' : (combo == null && s.retryLabel == null ? '没有可用的成员' : null)),
              result: s.submitting ? '发送中…' : switch (s.last) {
                StartRejected(:final reason) || StartUnknown(:final reason) || StartBlocked(:final reason) || StartedTaskLocating(:final reason) => reason,
                _ => null,
              },
              retryLabel: s.retryLabel,
              clearOnSend: false,
              onSend: _create,
            ),
          ),
        ),
      ],
    );
  }
}

String _behaviorLabel(String mode) => switch (mode) {
  'implement' => '实现',
  'discuss' => '讨论',
  'verify' => '检视',
  _ => mode,
};

/// 停止前的确认（AG-20 / AG-21）：「停止这一轮？」——等你处理的审批与提问一并作废。
class _StopConfirm extends StatelessWidget {
  const _StopConfirm({required this.card});
  final GlanceCard card;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: Column(
          key: const Key('glance-confirm'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GlanceHeader(title: '停止', back: () => Navigator.of(context).pop(false)),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(card.title, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: p.mute)),
                    const SizedBox(height: 8),
                    Text('停止这一轮？', textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: p.ink)),
                    const SizedBox(height: 6),
                    Text(
                      card.isDsh ? '这个 dsh 会话正在运行的这一轮会被停止。' : (card.tone == GlanceTone.start ? '这次派工会被取消。' : '等你处理的审批与提问一并作废。'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: p.mute),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(child: GlanceBtn(label: '取消', onPressed: () => Navigator.of(context).pop(false))),
                        const SizedBox(width: 8),
                        Expanded(child: GlanceBtn(key: const Key('glance-stop-ok'), label: '停止', kind: GlanceBtnKind.red, onPressed: () => Navigator.of(context).pop(true))),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「+N ›」：全部进行中（可滚动的独立列表，上下只滚动）。
class _AllList extends StatelessWidget {
  const _AllList({required this.home});
  final _GlanceHomeState home;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final g = home._g;
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: ListenableBuilder(
          listenable: g.listenable,
          builder: (context, _) {
            final cards = homeCardsOf(g.cards(), g.now);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlanceHeader(title: '进行中', back: () => Navigator.of(context).maybePop(), trailing: Text('${cards.length}', style: coverMono.copyWith(fontSize: 12, color: p.mute))),
                Expanded(
                  child: ListView(
                    key: const Key('glance-all'),
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    children: [
                      for (final c in cards) Padding(padding: const EdgeInsets.only(bottom: 6), child: home._tile(c, () => homeCardsOf(g.cards(), g.now))),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 「+N ›」：全部额度。
class _QuotaAll extends StatelessWidget {
  const _QuotaAll({required this.home});
  final _GlanceHomeState home;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final g = home._g;
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: ListenableBuilder(
          listenable: g.runtime,
          builder: (context, _) {
            final view = g.runtime.view;
            final quotas = view == null ? const <CoverQuota>[] : coverQuotasOf(view.executors);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlanceHeader(title: '额度', back: () => Navigator.of(context).maybePop(), trailing: Text('${quotas.length}', style: coverMono.copyWith(fontSize: 12, color: p.mute))),
                Expanded(
                  child: ListView(
                    key: const Key('glance-qall'),
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    children: [
                      for (final q in quotas) Padding(padding: const EdgeInsets.only(bottom: 6), child: QuotaCard(quota: q, now: g.now, onTap: () => home._openUsage(q))),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 额度详情页（AG-28）。
class _UsagePage extends StatelessWidget {
  const _UsagePage({required this.home, required this.executorId});
  final _GlanceHomeState home;
  final String executorId;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final g = home._g;
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: ListenableBuilder(
          listenable: g.runtime,
          builder: (context, _) {
            final view = g.runtime.view;
            final q = view == null ? null : coverQuotasOf(view.executors).where((x) => x.executorId == executorId).firstOrNull;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlanceHeader(title: q?.name ?? '额度', back: () => Navigator.of(context).maybePop()),
                Expanded(child: q == null ? Center(child: Text('正在读取…', style: TextStyle(color: p.mute))) : QuotaDetail(quota: q, now: g.now)),
              ],
            );
          },
        ),
      ),
    );
  }
}
