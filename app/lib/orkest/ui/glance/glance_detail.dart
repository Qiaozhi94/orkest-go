// 外屏详情（F044 FR-019 / AC-025，定稿交互稿 AG-22 / AG-25 / AG-29）：Room 或会话的一页，左右滑在来源范围（首页 = 全部进行中，
// 任务页 = 任务，会话页 = 会话）内切换，滑到头不越界；正文上下滚动。自上而下：顶行（状态 · 编号 · 项目 · 行为 · 时长）、成员与
// 模型、正在做什么与步数、进度要点、等你的事（与首页同一样式）、最近 3 条消息、推荐（采纳 /
// 拒绝）、产物（点开完整预览：Markdown 原文、代码与 diff 等宽自动换行、不横向滚动，图片直接显示）。内容完整显示，没有「展开」类提示。
// 底部输入默认语音、笔形钮切文字（[GlanceComposer]）；Orkest 会话经 `orkestDispatch.send`，挂着提问时作为回答提交，
// dsh 会话经 `sendFromCover`（重判 → 激活 → prompt）。只对当前与左右各一张订阅 `watchRoom`（[GlanceRooms]）。停在哪件事写进
// 接续目标（开盖后主屏打开它）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../api/orkest_api.dart';
import '../../dsh_sessions/dsh_conversation.dart' show CoverNotSent, CoverSent, sendFromCover;
import '../../state/artifacts.dart';
import '../../state/inbox.dart';
import '../../state/room.dart';
import '../adaptive/nav_state.dart';
import 'cover_gate.dart';
import 'glance_deck.dart';
import 'glance_answer_form.dart';
import 'glance_home.dart';
import 'glance_layout.dart';
import 'glance_palette.dart';
import 'glance_quota.dart' show executorFullName;
import 'glance_rooms.dart';
import 'glance_voice.dart';
import 'glance_widgets.dart';

class GlanceDetail extends StatefulWidget {
  const GlanceDetail({super.key, required this.g, required this.scope, required this.initialId, required this.onTarget});
  final GlanceContext g;

  /// 来源范围的卡（随列表实时更新）。
  final List<GlanceCard> Function() scope;
  final String initialId;
  final void Function(CoverTarget target) onTarget;

  @override
  State<GlanceDetail> createState() => _GlanceDetailState();
}

class _GlanceDetailState extends State<GlanceDetail> {
  late String _currentId = widget.initialId;
  late final PageController _pages;
  List<String> _kept = const [];

  /// 进入时的顺序（切换期间列表重排不让页面跳走；新出现的追加在后）。
  late List<String> _order;
  final Map<String, ArtifactsModel> _artifacts = {};
  final Map<String, String> _sent = {};

  GlanceContext get g => widget.g;

  @override
  void initState() {
    super.initState();
    _order = [for (final c in widget.scope()) c.id];
    if (!_order.contains(_currentId)) _order.insert(0, _currentId);
    _pages = PageController(initialPage: _order.indexOf(_currentId));
  }

  @override
  void dispose() {
    _pages.dispose();
    for (final a in _artifacts.values) {
      a.dispose();
    }
    g.rooms.keep(const []);
    super.dispose();
  }

  List<GlanceCard> _cards() {
    final live = {for (final c in widget.scope()) c.id: c};
    for (final id in live.keys) {
      if (!_order.contains(id)) _order.add(id);
    }
    return [for (final id in _order) ?live[id]];
  }

  void _sync(List<GlanceCard> cards) {
    final index = cards.indexWhere((c) => c.id == _currentId);
    if (index < 0) return;
    final keep = roomWindowOf(cards, index);
    if (keep.join('\n') != _kept.join('\n')) {
      _kept = keep;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) g.rooms.keep(_kept);
      });
    }
    final c = cards[index];
    final ask = c.asks.firstOrNull;
    widget.onTarget(switch (c) {
      GlanceCard(isDsh: true) => CoverDshTarget(c.id, title: c.title, chosen: true),
      _ when ask != null => CoverItemTarget(ask.id, answer: ask.input != null, chosen: true),
      _ => CoverRoomTarget(c.id, title: c.title, task: c.isTask, chosen: true),
    });
  }

  ArtifactsModel? _artifactsOf(GlanceCard c, RoomModel? room) {
    final taskId = c.taskId ?? room?.taskId;
    if (taskId == null) return null;
    return _artifacts.putIfAbsent(c.id, () {
      final m = ArtifactsModel(g.current.slot!, taskId, g.services.downloads)..addListener(() => mounted ? setState(() {}) : null);
      // 读取一开始就会通知（「读取中」）：放到这一帧之后，不在构建中改状态。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(m.load());
      });
      return m;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: ListenableBuilder(
          listenable: g.listenable,
          builder: (context, _) {
            final cards = _cards();
            _sync(cards);
            final index = cards.indexWhere((c) => c.id == _currentId);
            final current = index < 0 ? null : cards[index];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlanceHeader(
                  title: current?.title ?? '',
                  back: () => Navigator.of(context).maybePop(),
                  trailing: Text('${index + 1}/${cards.length}', key: const Key('glance-pos'), style: coverMono.copyWith(fontSize: 12, color: p.mute)),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: cards.length,
                    onPageChanged: (i) {
                      if (i < cards.length) setState(() => _currentId = cards[i].id);
                    },
                    itemBuilder: (context, i) => KeyedSubtree(key: Key('glance-detail:${cards[i].id}'), child: _page(cards[i])),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _page(GlanceCard c) {
    final p = CoverPalette.of(context);
    final room = c.isDsh ? null : g.rooms.of(c.id);
    final inbox = g.inbox;
    final blocked = g.blocked;
    final time = glanceTimeOf(c, room, g.now);
    final behavior = behaviorOf(room);
    final members = room?.members ?? const <MemberChip>[];
    final now = nowOf(room);
    final outputs = outputsOf(room);
    final recent = recentOf(room);
    final arts = _artifactsOf(c, room);
    final inputs = c.asks.where((item) => item.input != null).toList();
    bool needsForm(InboxItem item) {
      final questions = item.questions;
      final first = questions.firstOrNull;
      return questions.length > 1 || first?['multiSelect'] == true ||
          (inputs.length > 1 && questions.isNotEmpty && (first?['options'] as List? ?? const []).isEmpty);
    }
    final input = inputs.length == 1 && !needsForm(inputs.single) ? inputs.single : null;
    Widget block(Widget child, {Key? key}) => Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(16)),
      child: child,
    );
    final children = <Widget>[
      // 顶行：状态 · 编号 · 项目 · 行为 · 时长。
      Padding(
        key: const Key('glance-meta'),
        padding: const EdgeInsets.only(bottom: 8),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            GlanceMark(tone: c.tone, size: 12),
            Text(c.keyText, style: coverMono.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: p.ink)),
            if (c.project != null) Text('· ${c.project}', style: TextStyle(fontSize: 12, color: p.mute)),
            if (behavior != null)
              Container(
                key: const Key('glance-behavior'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(999)),
                child: Text(behavior, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.blue)),
              ),
            if (time.isNotEmpty) Text(time, style: coverMono.copyWith(fontSize: 12, color: p.mute)),
          ],
        ),
      ),
      if (members.isNotEmpty)
        Padding(
          key: const Key('glance-members'),
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in members)
                Semantics(
                  label: '${m.label}${room == null ? '' : ' · ${modelOf(room, m.participantId) ?? ''}'}，${m.text}',
                  excludeSemantics: true,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: p.card,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _memberColor(p, m.tone), width: 1.5),
                    ),
                    child: Text(
                      {m.label, if (room != null) ?modelOf(room, m.participantId)}.join(' · '),
                      style: TextStyle(fontSize: 12, color: p.ink),
                    ),
                  ),
                ),
            ],
          ),
        ),
      if (now != null)
        block(
          key: const Key('glance-now'),
          Row(
            children: [
              Icon(AppIcons.running, size: 15, color: p.blue),
              const SizedBox(width: 4),
              Expanded(child: Text(now.text, style: TextStyle(fontSize: 13, color: p.ink))),
              if (now.steps > 0) Text('${now.steps} 步', style: coverMono.copyWith(fontSize: 12, color: p.mute)),
            ],
          ),
        ),
      if (outputs > 0)
        Padding(
          key: const Key('glance-progress'),
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(spacing: 6, children: [_pill(p, '交付件 $outputs')]),
        ),
      for (final it in c.asks)
        block(
          key: Key('glance-pending:${it.id}'),
          it.input != null && needsForm(it) && inbox != null
              ? GlanceAnswerForm(key: ValueKey(it.id), item: it, inbox: inbox, voice: g.voice, blocked: blocked)
              : GlanceAsk(
            item: it,
            onCard: false,
            blocked: blocked,
            result: inbox?.results[it.id],
            onAllow: () => inbox?.answerApproval(it, 'allow'),
            onDeny: () => inbox?.answerApproval(it, 'deny'),
            onPick: (v) => inbox?.answerInput(it, skip: false, answers: {_questionId(it): v}),
          ),
        ),
      for (final m in recent)
        Align(
          alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(color: m.mine ? p.tint : p.card, borderRadius: BorderRadius.circular(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.who, style: TextStyle(fontSize: 11, color: p.faint)),
                // 完整显示（不截断、不出「展开」提示）。
                Text(m.text, style: TextStyle(fontSize: 13.5, height: 1.4, color: p.ink)),
              ],
            ),
          ),
        ),
      if (c.isDsh && (c.dsh?.overview ?? '').isNotEmpty) block(Text(c.dsh!.overview!, style: TextStyle(fontSize: 13.5, height: 1.4, color: p.ink))),
      for (final it in c.recommendations)
        block(
          key: Key('glance-rec:${it.id}'),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '推荐 ', style: TextStyle(fontWeight: FontWeight.w800, color: p.blue)),
                    TextSpan(text: it.entry.summary),
                  ],
                ),
                style: TextStyle(fontSize: 13.5, height: 1.4, color: p.ink),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: GlanceBtn(
                      label: '拒绝',
                      onPressed: blocked != null || inbox?.results[it.id]?.state == ResultState.sending ? null : () => inbox?.answerRecommendation(it, adopt: false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: GlanceBtn(
                      label: '采纳',
                      kind: GlanceBtnKind.blue,
                      onPressed: blocked != null || inbox?.results[it.id]?.state == ResultState.sending ? null : () => inbox?.answerRecommendation(it, adopt: true),
                    ),
                  ),
                ],
              ),
              if (inbox?.results[it.id] case final r? when r.state != ResultState.sending)
                Padding(padding: const EdgeInsets.only(top: 4), child: Text(r.text, style: TextStyle(fontSize: 11.5, color: p.mute))),
            ],
          ),
        ),
      if (arts?.state case ArtifactsLoaded(:final artifacts) when artifacts.isNotEmpty)
        Column(
          key: const Key('glance-artifacts'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final a in artifacts)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Material(
                  color: p.card,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    key: Key('glance-art:${a.id}'),
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => _openArtifact(arts, a),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      child: Row(
                        children: [
                          Icon(AppIcons.file, size: 16, color: p.mute),
                          const SizedBox(width: 6),
                          Expanded(child: Text(a.title, style: TextStyle(fontSize: 13, color: p.ink))),
                          Text(sizeText(arts!.currentOf(a).bytes), style: coverMono.copyWith(fontSize: 11, color: p.faint)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      if (room == null && !c.isDsh) Padding(padding: const EdgeInsets.all(8), child: Text('正在读取…', style: TextStyle(color: p.mute))),
    ];
    final member = members.firstOrNull?.label ?? (c.isDsh ? 'dsh' : '成员');
    final target = input != null ? '回答 ${input.member.isNotEmpty ? input.member : member} 的提问' : '回复 ${c.keyText} · @${executorFullName(members.firstOrNull?.executorId ?? '', member)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(key: Key('glance-scroll:${c.id}'), padding: const EdgeInsets.fromLTRB(10, 0, 10, 8), children: children),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: GlanceComposer(
            voice: g.voice,
            draftKey: c.id,
            targetKey: input == null ? '${c.kind.name}:${c.id}' : 'answer:${input.id}',
            target: target,
            blocked: blocked,
            result: _sent[c.id] ?? room?.sendResult?.text,
            onSend: (text) => _send(c, room, input, text),
          ),
        ),
      ],
    );
  }

  String _questionId(InboxItem it) => it.questions.firstOrNull?['id'] as String? ?? '0';

  Future<bool> _send(GlanceCard c, RoomModel? room, InboxItem? input, String text) async {
    setState(() => _sent.remove(c.id));
    if (input != null) {
      await g.inbox?.answerInput(input, skip: false, answers: {_questionId(input): text});
      final r = g.inbox?.results[input.id];
      final ok = r == null || r.state == ResultState.ok;
      if (mounted) setState(() => _sent[c.id] = ok ? '已回答' : r.text);
      return ok;
    }
    if (c.isDsh) {
      final slot = g.current.slot;
      if (slot == null) return false;
      final r = await sendFromCover(slot, g.policy, c.id, text);
      final ok = r is CoverSent;
      if (mounted) setState(() => _sent[c.id] = switch (r) { CoverSent() => '已发送', CoverNotSent(:final reason) => '没有发出：$reason' });
      return ok;
    }
    if (room == null) {
      setState(() => _sent[c.id] = '没有发出：会话还没读到');
      return false;
    }
    room.setDraft(text);
    await room.send();
    final ok = room.sendResult == null;
    if (ok) {
      g.marks.stopped.remove(c.id);
      if (mounted) setState(() => _sent[c.id] = '已发送');
    }
    return ok;
  }

  Future<void> _openArtifact(ArtifactsModel m, ArtifactView a) async {
    final r = m.currentOf(a);
    unawaited(m.preview(r));
    await Navigator.of(context).push(glanceRoute<void>('artifact', (_) => GlanceArtifact(model: m, artifact: a)));
  }

  Color _memberColor(CoverPalette p, MemberTone t) => switch (t) {
    MemberTone.run => p.blue,
    MemberTone.wait => p.amber,
    MemberTone.unknown => p.amber,
    MemberTone.idle => p.track,
    MemberTone.offline => p.faint,
  };

  Widget _pill(CoverPalette p, String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(color: p.card2, borderRadius: BorderRadius.circular(999)),
    child: Text(text, style: coverMono.copyWith(fontSize: 11.5, color: p.ink)),
  );
}

/// 产物完整预览（AG-25）：Markdown 渲染、代码与 diff 等宽自动换行（不横向滚动）、图片直接显示；上下滚动看完。
class GlanceArtifact extends StatelessWidget {
  const GlanceArtifact({super.key, required this.model, required this.artifact});
  final ArtifactsModel model;
  final ArtifactView artifact;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      body: GlanceFrame(
        child: ListenableBuilder(
          listenable: model,
          builder: (context, _) {
            final r = model.currentOf(artifact);
            final pv = model.previews[r.ref];
            final Widget body = switch (pv) {
              // Markdown 按原文显示（与主屏产物页同口径：App 里还没有接入 Markdown 渲染），代码与 diff 等宽、自动换行。
              PreviewText(:final text, :final markdown) => Text(
                text,
                key: const Key('glance-art-text'),
                softWrap: true,
                style: (markdown ? const TextStyle() : coverMono).copyWith(fontSize: markdown ? 13.5 : 12, height: 1.45, color: p.ink),
              ),
              PreviewImage(:final bytes) => Image.memory(bytes, fit: BoxFit.contain),
              PreviewNone(:final reason) => Text(reason, style: TextStyle(color: p.mute)),
              _ => Text(model.downloadNotes[r.ref] ?? '正在读取…', style: TextStyle(color: p.mute)),
            };
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GlanceHeader(title: artifact.title, back: () => Navigator.of(context).maybePop()),
                Expanded(
                  child: ListView(key: const Key('glance-art-scroll'), padding: const EdgeInsets.fromLTRB(12, 0, 12, 16), children: [body]),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
