// Room（AG-07）与执行轨迹（AG-08 底部弹层）：成员胶囊（运行中 / 等你 / 无法确认（琥珀虚线）/ 空闲 / 离线）、对话流（你的消息
// 是右侧浅蓝气泡，成员回答不加气泡，「已完成 · N 次工具调用」可展开）、待确认推荐卡、失败卡（「知道了」）、悬浮输入框（@ 成员）。
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/common/app_sheet.dart' show SheetGroup, showAppSheet;
import '../../../ui/common/sheet_title_bar.dart';
import '../../../ui/chat/chat_header.dart';
import '../../../ui/chat/composer.dart';
import '../../../ui/chat/render/markdown_body.dart';
import '../../../ui/chat/widgets/chat_card.dart';
import '../../../ui/chat/widgets/user_bubble.dart';
import '../../../ui/common/status_dot.dart' show StatusTone;
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../app/services.dart';
import '../../security/action_policy.dart';
import '../../state/artifacts.dart';
import '../../state/inbox.dart';
import '../../state/room.dart';
import '../../voice/voice_input.dart';
import '../adaptive/posture.dart';
import '../shell/drawer_opener.dart';
import '../format/quota.dart' show comboSheetQuotaOf;
import '../widgets/combo_sheet.dart';
import '../widgets/executor_mark.dart';
import '../style.dart';
import '../voice/voice_dictation.dart';
import 'artifacts_page.dart';
import 'inbox_cards.dart';
import '../widgets/conn_banner.dart';

DateTime _now(BuildContext context) => ProviderScope.containerOf(context, listen: false).read(servicesProvider).clock();

class RoomPage extends StatefulWidget {
  const RoomPage({super.key, required this.model, this.subtitle, this.notice, this.title, this.inbox, this.pendingFirst});
  final RoomModel model;

  /// 新建页刚发出的第一句：Host 的消息到之前先以你的气泡显示（BUG-20261206002）。
  final String? pendingFirst;

  /// 收件箱（半开姿态的下半区放这个 Room 等你处理的审批，T040）；null 时下半区只有推荐与输入框。
  final InboxModel? inbox;

  /// RoomView 到达之前先显示的标题（列表行里已有）。
  final String? title;
  final String? subtitle;

  /// 进来时要写明的原因（如「首派未发出：…」）。
  final String? notice;

  @override
  State<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<RoomPage> {
  late final TextEditingController _draft = TextEditingController(text: widget.model.draft);

  @override
  void initState() {
    super.initState();
    // dsh-go 的输入条没有 onChanged：打的字随打随记进模型（草稿进导航状态、重建时不被模型里的旧草稿冲掉）。
    _draft.addListener(_syncDraft);
  }

  void _syncDraft() {
    if (_draft.text != widget.model.draft) widget.model.setDraft(_draft.text);
  }
  final Set<String> _expanded = {};

  /// 按住说话（FR-011）：识别结果只接到草稿末尾，不发送。
  late final VoiceDictationController _voice = VoiceDictationController(
    ProviderScope.containerOf(context, listen: false).read(voiceInputProvider),
    onText: (text) => widget.model.setDraft('${widget.model.draft}$text'),
  );

  @override
  void dispose() {
    _voice.dispose();
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.model;
    final fold = tabletopFoldOfContext(context);
    return ListenableBuilder(
      listenable: Listenable.merge([m, m.slot.state, if (fold != null) ?widget.inbox]),
      builder: (context, _) {
        if (_draft.text != m.draft) _draft.value = TextEditingValue(text: m.draft, selection: TextSelection.collapsed(offset: m.draft.length));
        final blocked = writeBlockedLabel(m.slot.state.value);
        // 与 dsh-go 的对话页同一套（≡ 顶栏、气泡、Markdown 回答、浮动输入条）；半开姿态上下分区（T040）。
        final openDrawer = DrawerOpener.maybeOf(context);
        return fold != null ? _dshTabletop(context, fold, openDrawer, blocked) : _dshRoom(context, openDrawer, blocked);
      },
    );
  }

  // ---------------------------------------------------------------- dsh-go 外壳（F044 T063）

  StatusTone _roomTone(String? blocked) {
    if (blocked != null) return StatusTone.warn;
    final tones = widget.model.members.map((c) => c.tone).toSet();
    if (tones.contains(MemberTone.wait) || tones.contains(MemberTone.unknown)) return StatusTone.warn;
    if (tones.contains(MemberTone.run)) return StatusTone.busy;
    return StatusTone.idle;
  }

  String _roomStatus(String? blocked) {
    if (blocked != null) return blocked;
    final members = widget.model.members;
    final busy = members.where((c) => c.tone != MemberTone.idle && c.tone != MemberTone.offline).toList();
    if (busy.length == 1) return '${busy.single.label} ${busy.single.text}';
    if (busy.length > 1) return '${busy.length} 个成员在忙';
    return widget.subtitle ?? '${members.length} 个成员';
  }

  Widget _dshRoom(BuildContext context, VoidCallback? openDrawer, String? blocked) {
    final m = widget.model;
    final headerHeight = ChatHeader.heightOf(context);
    final title = m.title.isEmpty ? (widget.title ?? 'Room') : m.title;
    final pending = _pendingFirst();
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        Positioned.fill(
          child: m.view == null && pending == null
              ? const Center(child: Text('正在读取…'))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: AppSpace.readingWidth),
                    // 照 dsh-go 对话页锚在底部（倒序列表）：键盘弹起、输入区变高时最后一条跟着往上，打开即停在最新一条；
                    // 底部留白按输入区实际高度（含键盘）算（BUG-20261206002）。
                    child: ListView(
                      key: const Key('room-timeline'),
                      reverse: true,
                      padding: EdgeInsets.fromLTRB(16, headerHeight + 4, 16, _composerHeight + 12),
                      children: [
                        if (pending != null) _pendingBubble(context, pending),
                        for (final item in m.timeline.reversed) _dshItem(context, item, blocked),
                        ..._header(context).reversed,
                      ],
                    ),
                  ),
                ),
        ),
        Positioned(top: 0, left: 0, right: 0, child: _chatHeader(context, title, openDrawer, blocked)),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _SizeReporter(onSize: _onComposerSize, child: _dshComposer(context, blocked)),
        ),
      ]),
    );
  }

  /// 输入区（成员圈 + 胶囊 + 输入框 + 键盘让位）的实际高度；第一帧量到之前按 200 估。
  double _composerHeight = 200;

  void _onComposerSize(Size size) {
    if ((size.height - _composerHeight).abs() < 0.5 || !mounted) return;
    setState(() => _composerHeight = size.height);
  }

  /// 新建页刚发出的那句还没以正式消息出现时返回它（Room 里还没有你的消息）。
  String? _pendingFirst() {
    final first = widget.pendingFirst;
    if (first == null || first.isEmpty) return null;
    final m = widget.model;
    if (m.view != null && m.messages.any(m.isUserMessage)) return null;
    return first;
  }

  Widget _pendingBubble(BuildContext context, String text) => Padding(
        key: const Key('room-pending-first'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          UserBubble(text: text),
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 4),
            child: Text('发送中', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
          ),
        ]),
      );

  Widget _chatHeader(BuildContext context, String title, VoidCallback? openDrawer, String? blocked) => ChatHeader(
        title: title,
        status: HeaderStatus(_roomTone(blocked), _roomStatus(blocked)),
        onOpenDrawer: openDrawer,
        // AG-10：产物只从 Room 顶栏进入；产物按任务登记，独立会话不出入口。
        trailing: widget.model.taskId == null ? null : _ArtifactsCap(onTap: () => _openArtifacts(context)),
      );

  bool _isProposed(Object item) {
    final map = item as Map<String, Object?>;
    return !map.containsKey('message_id') && map['state'] == 'proposed';
  }

  /// 半开（桌面）姿态、折痕水平（T040）：上半 = 顶栏与对话流；下半 = 这个 Room 等你处理的审批、待确认推荐与输入条。
  Widget _dshTabletop(BuildContext context, Rect fold, VoidCallback? openDrawer, String? blocked) {
    final m = widget.model;
    final inbox = widget.inbox;
    final approvals = inbox == null ? const <InboxItem>[] : [for (final i in inbox.need) if (i.approval != null && i.entry.roomId == m.roomId) i];
    final proposed = m.view == null ? const <Object>[] : [for (final item in m.timeline) if (_isProposed(item)) item];
    final title = m.title.isEmpty ? (widget.title ?? 'Room') : m.title;
    final headerHeight = ChatHeader.heightOf(context);
    return Material(
      type: MaterialType.transparency,
      child: TabletopSplit(
        fold: fold,
        top: Stack(children: [
          Positioned.fill(
            child: m.view == null
                ? const Center(child: Text('正在读取…'))
                : ListView(
                    key: const Key('room-timeline'),
                    padding: EdgeInsets.fromLTRB(16, headerHeight + 4, 16, 12),
                    children: [
                      ..._header(context),
                      for (final item in m.timeline)
                        if (!_isProposed(item)) _dshItem(context, item, blocked),
                    ],
                  ),
          ),
          Positioned(top: 0, left: 0, right: 0, child: _chatHeader(context, title, openDrawer, blocked)),
        ]),
        bottom: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: ListView(key: const Key('tabletop-actions'), padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), children: [
              // 推荐卡短，放前面；审批卡（含命令全文）在后，下半区放不下时上下滑。
              for (final item in proposed) _dshItem(context, item, blocked),
              for (final it in approvals)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ApprovalCard(
                    key: ValueKey('tabletop-approval:${it.id}'),
                    model: inbox!,
                    item: it,
                    blocked: blockedOf(inbox),
                    onRemember: () => showRememberSheet(context, inbox, it),
                  ),
                ),
            ]),
          ),
          _dshComposer(context, blocked),
        ]),
      ),
    );
  }

  void _openArtifacts(BuildContext context) {
    final m = widget.model;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ArtifactsPage(
        model: ArtifactsModel(m.slot, m.taskId!, ProviderScope.containerOf(context).read(servicesProvider).downloads),
        subtitle: m.title.isEmpty ? widget.title : m.title,
        memberOf: m.memberOfDispatch,
      ),
    ));
  }

  Widget _dshItem(BuildContext context, Object item, String? blocked) {
    final m = widget.model;
    final map = item as Map<String, Object?>;
    if (map.containsKey('message_id')) {
      final at = ago(DateTime.parse(map['created_at'] as String), _now(context));
      if (!m.isUserMessage(map)) {
        return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: MarkdownBody(text: map['body'] as String, replyTypography: true));
      }
      final to = ((map['mentions'] as List?) ?? const []).whereType<String>().map(m.memberLabel).join('、');
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          UserBubble(text: map['body'] as String),
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 4),
            child: Text('${to.isEmpty ? '' : '→ $to · '}$at', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
          ),
        ]),
      );
    }
    return _dshDispatch(context, map, blocked);
  }

  Widget _dshDispatch(BuildContext context, Map<String, Object?> d, String? blocked) {
    final m = widget.model;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final id = d['dispatch_id'] as String;
    final state = d['state'] as String;
    final label = (d['combo_snapshot'] as Map?)?['combo_label'] as String? ?? '成员';
    final r = m.results[id];
    final busy = r != null && r.state != ResultState.bad;
    if (state == 'proposed') {
      return Padding(
        key: ValueKey('rec-$id'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: ChatCard(
          icon: AppIcons.toConfirm,
          title: '推荐：派给 $label',
          tone: ChatCardTone.ask,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(d['instruction'] as String? ?? '', style: theme.textTheme.bodyMedium),
                const SizedBox(height: 16),
                cardKeys(
                  context,
                  left: const Text('拒绝'),
                  onLeft: blocked != null || busy ? null : () => m.rejectRecommendation(id),
                  right: const Text('采纳'),
                  onRight: blocked != null || busy ? null : () => m.adopt(id),
                ),
                if (r != null) ResultRow(r),
              ]),
            ),
          ],
        ),
      );
    }
    final exec = m.executionOf(id);
    final execId = exec?['execution_id'] as String?;
    final trace = execId == null ? null : m.traces[execId];
    final answer = execId == null ? null : m.answers[execId];
    final observed = exec?['observed_state'] as String?;
    final running = observed == 'running' || observed == 'starting' || observed == 'waiting_approval' || observed == 'waiting_input';
    final steps = trace != null && trace.live ? ' · ${trace.steps.length} 次工具调用' : '';
    final expanded = _expanded.contains(id);
    final failed = state == 'failed' && d['failure_acknowledged_at'] == null;
    final answerText = switch (answer?.discriminator) {
      'complete' => answer!.json['text'] as String? ?? '',
      'failed' => '${answer!.json['partial'] ?? ''}',
      'stopped' => '${answer!.json['partial'] ?? ''}（已停止）',
      'unavailable' => '回答读不到：${answer!.json['reason']}',
      _ => trace?.text.toString() ?? '',
    };
    final quiet = theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary);
    return Padding(
      key: ValueKey('dispatch-$id'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // 回答上方一行：谁 · 什么时候（采纳的推荐取确认时刻，BUG-20261215001）；下一行是 dsh-go 回合过程那样的一行状态，点开看工具调用。
        Text('$label · ${ago(DateTime.parse((d['confirmed_at'] as String?) ?? (d['created_at'] as String)), _now(context))}', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: execId == null
              ? null
              : () {
                  m.ensureTrace(execId);
                  setState(() => expanded ? _expanded.remove(id) : _expanded.add(id));
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              Icon(running ? AppIcons.inProgress : (failed ? AppIcons.error : AppIcons.completed), size: 16, color: failed ? theme.colorScheme.error : dsh.textTertiary),
              const SizedBox(width: 6),
              Flexible(child: Text('${_stateText(state, observed)}$steps', key: Key('steps-$id'), style: quiet)),
              Icon(expanded ? AppIcons.expand : AppIcons.disclosure, size: 16, color: dsh.textTertiary),
            ]),
          ),
        ),
        if (expanded && trace != null) ...[
          for (final s in trace.steps)
            Padding(padding: const EdgeInsets.only(left: 22, bottom: 2), child: Text('${s.name} · ${_brief(s.detail)}', style: AppType.mono(color: theme.colorScheme.onSurfaceVariant).copyWith(fontSize: 12))),
          TextButton(onPressed: () => showTrajectory(context, m, execId!, label), child: const Text('查看完整执行轨迹')),
        ],
        if (answerText.isNotEmpty) MarkdownBody(text: answerText, replyTypography: true),
        if (failed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ChatCard(
              icon: AppIcons.error,
              title: '失败：${d['failure_detail'] ?? d['failure_code'] ?? '执行失败'}',
              titleMaxLines: 3,
              tone: ChatCardTone.attention,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, 8),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(onPressed: blocked != null || busy ? null : () => m.acknowledge(id), child: const Text('知道了')),
                  ),
                ),
              ],
            ),
          ),
        if (r != null) ResultRow(r),
      ]),
    );
  }

  Widget _dshComposer(BuildContext context, String? blocked) {
    final m = widget.model;
    final r = m.sendResult;
    final members = m.members;
    final to = m.target;
    final targetLabel = _targetText(m, to);
    final selected = to is ToMember ? to.member.participantId : null;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, 8 + MediaQuery.viewInsetsOf(context).bottom),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppSpace.floatingWidth),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              OrkestConnBanner(slot: m.slot),
              if (r != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: ResultRow(r)),
              VoiceStatusLine(controller: _voice, local: ProviderScope.containerOf(context, listen: false).read(servicesProvider).voice.local),
              // 成员圈：图标一样、不写字，按进 Room 的先后排；点圈 = 下一条发给它，选中的圈底色加深；在工作的外圈转、等你的呼吸
              // （BUG-20261206001，用户 2026-12-06）。放不下时换行：页面任何宽度都不横向滚动（NFR-007）。
              if (members.isNotEmpty)
                Padding(
                  key: const Key('room-members'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final c in members) _MemberMark(c, selected: c.participantId == selected, onTap: () => m.mention(c.participantId)),
                  ]),
                ),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ComboPill(label: targetLabel.isEmpty ? '选成员' : targetLabel, onTap: () => _pickCombo(m)),
                ),
              ),
              Composer(
                key: const Key('draft'),
                controller: _draft,
                connected: blocked == null,
                running: false,
                busy: r?.state == ResultState.sending,
                placeholder: blocked != null ? '连上 Host 后才能发送' : '给 $targetLabel 发消息…',
                // 按住说话在输入框左侧（FR-011），与 dsh-go 输入条左边的「＋」同一个位置。
                leading: VoiceMicButton(key: const Key('mic'), controller: _voice, semanticLabel: '按住说话'),
                onSend: () {
                  m.setDraft(_draft.text);
                  if (m.draft.trim().isNotEmpty) m.send();
                },
                onStop: () {},
              ),
            ]),
          ),
        ),
      ),
    );
  }

  /// 「交给谁」胶囊与输入框占位里的完整说法：执行器 · 模型 · 深度（编号成员带 #n）；组合清单还没到时退回成员标签。
  String _targetText(RoomModel m, SendTarget? to) {
    final catalog = m.catalog;
    return switch (to) {
      ToMember(:final member) => switch (catalog.byRef(member.comboRef)) {
          final c? => comboTextOf(catalog, c, ordinal: member.ordinal),
          null => member.ordinal == null ? member.label : '${member.label} #${member.ordinal}',
        },
      ToCombo(:final comboRef) => switch (catalog.byRef(comboRef)) {
          final c? => comboTextOf(catalog, c),
          null => comboRef,
        },
      null => '',
    };
  }

  /// 打开「交给谁」：照 dsh-go 模型弹层选 执行器 → 模型 → 深度；选到 Room 已有成员的组合即选中它，否则发出后多一个成员。
  void _pickCombo(RoomModel m) {
    unawaited(m.loadOptions());
    final to = m.target;
    unawaited(showComboSheet(
      context,
      catalog: m.catalog,
      currentRef: switch (to) {
        ToMember(:final member) => member.comboRef,
        ToCombo(:final comboRef) => comboRef,
        null => null,
      },
      onSelected: (c) => m.selectCombo(c.comboRef),
      quotaOf: (id) => comboSheetQuotaOf(m.runtime, id),
    ));
  }

  /// 顶部：首派原因。成员圈在输入框上方（BUG-20261206001）。
  List<Widget> _header(BuildContext context) {
    return [
            if (widget.notice != null)
              Container(
                key: const Key('room-notice'),
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AgColors.warning.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
                child: Text(widget.notice!),
              ),
    ];
  }

  String _stateText(String dispatchState, String? observed) => switch (observed) {
        'running' || 'starting' => '运行中',
        'waiting_approval' => '等你审批',
        'waiting_input' => '等你回答',
        'unknown' => '无法确认',
        'failed' => '失败',
        'stopped' => '已停止',
        'interrupted' => '中断',
        'completed' => '已完成',
        _ => dispatchState == 'pending_start' ? '正在交给执行器' : (dispatchState == 'failed' ? '失败' : '已提交'),
      };
}

String _brief(String s) => s.length <= 80 ? s : '${s.substring(0, 80)}…';

/// 一个成员圈：执行器图标 + 状态外圈。在工作（运行中 / 启动中）外圈一段弧绕圈转（约 1.2 秒一圈，照 dsh-go 思考中的轨道），
/// 等你（审批 / 回答）琥珀外圈呼吸；系统要求减少动画时都停住、只留颜色。选中（下一条发给它）的圈底色加深。
class _MemberMark extends StatefulWidget {
  const _MemberMark(this.c, {required this.selected, required this.onTap});
  final MemberChip c;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_MemberMark> createState() => _MemberMarkState();
}

class _MemberMarkState extends State<_MemberMark> with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_MemberMark old) {
    super.didUpdateWidget(old);
    if (old.c.tone != widget.c.tone) _sync();
  }

  void _sync() {
    final tone = widget.c.tone;
    if (AppMotion.reduced(context) || (tone != MemberTone.run && tone != MemberTone.wait)) {
      _motion
        ..stop()
        ..value = 0;
      return;
    }
    if (tone == MemberTone.run) {
      _motion.repeat(period: const Duration(milliseconds: 1200));
    } else {
      _motion.repeat(reverse: true, period: const Duration(milliseconds: 1400));
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final color = switch (c.tone) {
      MemberTone.run => AgColors.success,
      MemberTone.wait => AgColors.warning,
      MemberTone.unknown => AgColors.warning,
      MemberTone.idle => colors.outlineVariant,
      MemberTone.offline => colors.outlineVariant,
    };
    final brand = executorBrandOf(c.executorId, label: c.label);
    final name = c.ordinal == null ? c.label : '${c.label} #${c.ordinal}';
    final moving = _motion.isAnimating;
    final Widget ring = switch (c.tone) {
      MemberTone.run when moving => AnimatedBuilder(
          key: const Key('ring-spinning'),
          animation: _motion,
          builder: (_, _) => CustomPaint(size: const Size.square(40), painter: _OrbitPainter(color, _motion.value, 2.5)),
        ),
      MemberTone.wait when moving => AnimatedBuilder(
          key: const Key('ring-breathing'),
          animation: _motion,
          builder: (_, _) => Opacity(
            opacity: 0.35 + 0.65 * Curves.easeInOut.transform(_motion.value),
            child: _Ring(color: color, dashed: false, dotted: false, size: 40, stroke: 2.5),
          ),
        ),
      _ => _Ring(color: color, dashed: c.tone == MemberTone.unknown, dotted: c.tone == MemberTone.offline, size: 40, stroke: 2.5),
    };
    return Tooltip(
      message: '$name ${c.text}',
      child: Semantics(
        button: true,
        selected: widget.selected,
        label: '$name ${c.text}',
        excludeSemantics: true,
        onTap: widget.onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox.square(
            key: Key('member-${c.participantId}'),
            dimension: 40,
            child: Stack(alignment: Alignment.center, children: [
              GlassSurface(circle: true, tier: GlassTier.chrome, child: const SizedBox.square(dimension: 34)),
              if (widget.selected)
                Container(
                  key: const Key('member-selected'),
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: dark ? Colors.white.withValues(alpha: 0.30) : colors.onSurface.withValues(alpha: 0.20)),
                ),
              Opacity(opacity: c.tone == MemberTone.offline ? 0.4 : 1, child: ExecutorMark(brand, size: 18)),
              Positioned.fill(child: ring),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 在工作的外圈：一道淡环上一段亮弧绕圈转（[t] 0–1 = 一圈）。
class _OrbitPainter extends CustomPainter {
  _OrbitPainter(this.color, this.t, this.stroke);
  final Color color;
  final double t;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    canvas.drawOval(rect, Paint()
      ..color = color.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke);
    canvas.drawArc(rect, -math.pi / 2 + t * 2 * math.pi, math.pi * 0.6, false, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = stroke);
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.t != t || old.color != color || old.stroke != stroke;
}

/// 成员状态环：实线 / 琥珀虚线（无法确认）/ 点线（离线）。
class _Ring extends StatelessWidget {
  const _Ring({required this.color, required this.dashed, required this.dotted, this.size = 14, this.stroke = 2});
  final Color color;
  final bool dashed;
  final bool dotted;
  final double size;
  final double stroke;
  @override
  Widget build(BuildContext context) => CustomPaint(
        key: Key(dashed ? 'ring-dashed' : (dotted ? 'ring-dotted' : 'ring-solid')),
        size: Size(size, size),
        painter: _RingPainter(color, dashed ? 6 : (dotted ? 2 : 0), stroke),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.color, this.dash, [this.stroke = 2]);
  final Color color;
  final double dash;
  final double stroke;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final rect = Offset.zero & size;
    if (dash == 0) {
      canvas.drawOval(rect.deflate(stroke / 2), p);
      return;
    }
    const n = 10;
    for (var i = 0; i < n; i++) {
      final start = i * 2 * 3.14159 / n;
      canvas.drawArc(rect.deflate(stroke / 2), start, dash == 6 ? 0.4 : 0.12, false, p);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.color != color || old.dash != dash || old.stroke != stroke;
}

bool _inFlight(RoomModel m, String executionId) {
  final e = m.executions.where((x) => x['execution_id'] == executionId).firstOrNull;
  return const {'running', 'starting', 'waiting_approval', 'waiting_input'}.contains(e?['observed_state']);
}

/// 执行轨迹（AG-08）：逐步列出工具调用与结果摘要。
Future<void> showTrajectory(BuildContext context, RoomModel m, String executionId, String label) {
  m.ensureTrace(executionId);
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    heightFactor: 0.7,
    builder: (context) => ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final t = m.traces[executionId];
        final theme = Theme.of(context);
        final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
        final mono = AppType.mono(color: theme.colorScheme.onSurfaceVariant).copyWith(fontSize: 12);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SheetTitleBar('执行轨迹 · $label'),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 16), children: [
              if (t == null || !t.live)
                Text(_inFlight(m, executionId) ? '读取中…' : '这次执行在打开会话之前就已结束，手机上没有它的逐步记录；完整轨迹在网页版的执行轨迹里看', style: quiet)
              else if (t.steps.isEmpty)
                Text('还没有工具调用', style: quiet),
              if (t != null && t.steps.isNotEmpty)
                SheetGroup(children: [
                  for (final s in t.steps)
                    Padding(
                      key: Key('traj-${s.callId}'),
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(child: Text(s.name, style: theme.textTheme.bodyMedium)),
                          Text(s.status ?? '…', style: quiet),
                        ]),
                        const SizedBox(height: 2),
                        Text('${_brief(s.detail)}${s.result == null ? '' : '\n→ ${_brief(s.result!)}'}', style: mono),
                      ]),
                    ),
                ]),
            ]),
          ),
        ]);
      },
    ),
  );
}

/// 顶栏右侧的「产物」：dsh-go 顶栏玻璃胶囊同一个样子。
class _ArtifactsCap extends StatelessWidget {
  const _ArtifactsCap({required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GlassSurface(
      key: const Key('room-artifacts'),
      tier: GlassTier.chrome,
      stadium: true,
      onTap: onTap,
      child: SizedBox(
        height: 44,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(AppIcons.artifacts, size: 18, color: colors.onSurface),
            const SizedBox(width: 6),
            Flexible(child: Text('产物', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelLarge)),
          ]),
        ),
      ),
    );
  }
}

/// 子树尺寸变了就回报（Room 按输入区实际高度留底部空白，BUG-20261206002）。
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onSize, required super.child});
  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSizeReporter(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderSizeReporter renderObject) => renderObject.onSize = onSize;
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize);
  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size == _last) return;
    _last = size;
    final s = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
  }
}
