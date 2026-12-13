// F044 T062（用户 2026-12-05：以 dsh-go 为底做减法与局部替换）：新建任务 = dsh-go 的「新对话」首页。
//
// 顶栏、空态（问候 + 工作目录胶囊 + 选项行 + 提示）、输入条都是 dsh-go 的组件，只换内容：
// - 顶栏右侧的模型胶囊 → 「交给谁」（成员组合，离线的置灰写原因）；
// - 工作目录胶囊 → 项目（无项目 = 草稿目录，F043）；
// - 选项行（预设 / 权限）→ 先做什么（实现 / 先讨论）、审批档（默认 / 严格 / 自动）；
// - 发送 = 派出去（断网重试复用同一次提交，同旧的 StartPage）。
// 等你确认的事（最多四件）放在问候下面的建议卡片位（dsh-go 空态的 `suggestions`），点卡片打开那件事。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/chat/chat_header.dart';
import '../../../ui/chat/composer.dart';
import '../../../ui/chat/empty_actions.dart' show SetupItem, SuggestionTint;
import '../../../ui/chat/empty_state.dart';
import '../../../ui/chat/new_chat_options.dart' show NewChatChoice, NewChatChoiceSheet;
import '../../../ui/common/app_sheet.dart' show showAppSheet;
import '../../../ui/common/status_dot.dart' show StatusTone;
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../api/orkest_api.dart' show RuntimeView;
import '../../app/services.dart';
import '../../state/connection_machine.dart';
import '../../state/current_host.dart';
import '../../state/inbox.dart';
import '../../state/start.dart';
import '../../voice/voice_input.dart';
import '../adaptive/nav_scope.dart';
import '../adaptive/nav_state.dart';
import '../navigation.dart';
import '../shell/conn_view.dart';
import '../shell/shell_hooks.dart';
import 'host_page.dart';
import '../voice/voice_dictation.dart';
import '../format/quota.dart' show comboSheetQuotaOf;
import '../widgets/combo_sheet.dart';
import '../widgets/conn_banner.dart';

String _tierLabel(String? tier, String? hostDefault) => switch (tier) {
      'strict' => '严格',
      'auto' => '自动',
      _ => switch (hostDefault) {
          'strict' => '默认（严格）',
          'auto' => '默认（自动）',
          _ => '默认（标准）',
        },
    };

StatusTone _tone(ConnState s) => switch (s) {
      Live() => StatusTone.ok,
      Connecting() => StatusTone.busy,
      Snapshot() || ReadOnly() || CoreUnreadyState() => StatusTone.warn,
      _ => StatusTone.error,
    };

class NewTaskHome extends ConsumerStatefulWidget {
  const NewTaskHome({super.key, required this.current, required this.openDrawer, this.now});

  final CurrentHost current;
  final VoidCallback openDrawer;
  final DateTime? now;

  @override
  ConsumerState<NewTaskHome> createState() => _NewTaskHomeState();
}

class _NewTaskHomeState extends ConsumerState<NewTaskHome> {
  late final _session = ref.read(startSessionsProvider).forHost(widget.current.slot!.profile.hostId);
  late final StartModel _m = StartModel(widget.current.slot!, widget.current.policy, _session);
  static const _draftKey = 'new-task:phone';
  late final _drafts = _session.drafts;
  final _goal = TextEditingController();
  final _focus = FocusNode();
  bool _loading = false;

  /// 要做什么也可以按住说话输入（FR-011 / AG-09）：结果接到文本末尾，不提交。
  late final VoiceDictationController _voice = VoiceDictationController(ref.read(voiceInputProvider), onText: (text) {
    final next = '${_goal.text}$text';
    _goal.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length));
  });

  @override
  void initState() {
    super.initState();
    _syncDraft();
    _drafts.addListener(_syncDraft);
    _goal.addListener(() => _drafts.set(_draftKey, _goal.text));
    _m.slot.state.addListener(_reload);
    _reload();
  }

  void _syncDraft() {
    final text = _drafts.snapshot(_draftKey)?.text ?? '';
    if (text != _goal.text) _goal.text = text;
  }

  /// 首页随主壳一起建好，那时可能还没连上：连上（或重连）后组合与项目还没读到就再读一次。
  /// 挂起（进后台过宽限）期间不读：Orkest 不发请求，回前台重连后再读（NFR-006）。
  void _reload() {
    if (_loading || _m.options != null || _m.slot.state.value is! Live || _m.slot.suspended) return;
    _loading = true;
    unawaited(_m.load().whenComplete(() => _loading = false));
  }

  @override
  void dispose() {
    _m.slot.state.removeListener(_reload);
    _voice.dispose();
    _m.dispose();
    _drafts.removeListener(_syncDraft);
    _goal.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 只开会话（独立会话，不建任务）：原「会话」面的「新会话」（T063 并进首页的选项行）。
  bool _room = false;

  Future<void> _submit() async {
    if (_m.submitting || (_m.retryLabel == null && (_goal.text.trim().isEmpty || _m.comboRef == null))) return;
    _m.goal = _goal.text;
    final out = await _m.submit(task: !_room, onAccepted: _drafts.clearOnAccepted(_draftKey));
    if (!mounted) return;
    final nav = NavScope.navOf(context);
    switch (out) {
      case Started(:final roomId, :final title, :final task, :final firstMessage):
        final surface = task ? Surface.tasks : Surface.sessions;
        // 就地换成 Room、刚写的那句先以气泡出现（同 dsh-go 新对话发出后仍是同一页，BUG-20261206002）。
        if (roomId.isNotEmpty) nav?.select(surface, RoomSelection(roomId, title: title, firstMessage: firstMessage));
      case StartedWithoutDispatch(:final roomId, :final title, :final reason, :final task):
        final surface = task ? Surface.tasks : Surface.sessions;
        nav?.select(surface, RoomSelection(roomId, title: title, notice: '首派未发出：$reason'));
      default:
        break;
    }
  }

  Future<void> _pick(String title, List<NewChatChoice> rows, String selected, void Function(String) apply) async {
    final pick = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (_) => NewChatChoiceSheet(title: title, rows: rows, selected: selected),
    );
    if (pick != null && mounted) _m.set(() => apply(pick));
  }

  /// 「交给谁」：照 dsh-go 模型弹层的 执行器 → 模型 → 深度（BUG-20261206001），不再平铺全部组合。
  void _pickMember() {
    final slot = _m.slot;
    unawaited(showComboSheet(
      context,
      catalog: _m.catalog,
      currentRef: _m.comboRef,
      onSelected: (c) => _m.set(() => _m.comboRef = c.comboRef),
      quotaOf: (id) => comboSheetQuotaOf(slot.lastOf<RuntimeView>('runtime'), id),
    ));
  }

  void _pickProject() => unawaited(_pick(
        '项目',
        [
          for (final p in _m.projects)
            NewChatChoice(value: p.json['project_id'] as String, icon: AppIcons.folder, title: p.json['title'] as String? ?? ''),
          const NewChatChoice(value: '', icon: AppIcons.newChat, title: '无项目', subtitle: '在私有草稿目录里干活'),
        ],
        _m.projectId ?? '',
        (v) => _m.projectId = v.isEmpty ? null : v,
      ));

  void _pickKind() => unawaited(_pick(
        '建成',
        const [
          NewChatChoice(value: 'task', icon: AppIcons.todo, title: '任务', subtitle: '有项目与行为组合，成员按任务协作'),
          NewChatChoice(value: 'room', icon: AppIcons.chat, title: '只开会话', subtitle: '不建任务，和成员聊；之后可以转成任务'),
        ],
        _room ? 'room' : 'task',
        (v) => setState(() => _room = v == 'room'),
      ));

  void _pickBehavior() => unawaited(_pick(
        '先做什么',
        const [
          NewChatChoice(value: 'implement', icon: AppIcons.newChat, title: '实现', subtitle: '直接动手改'),
          NewChatChoice(value: 'discuss', icon: AppIcons.chat, title: '先讨论', subtitle: '先给方案，确认后再动手'),
        ],
        _m.behavior,
        (v) => _m.behavior = v,
      ));

  void _pickTier() => unawaited(_pick(
        '审批档',
        [
          NewChatChoice(value: 'default', icon: AppIcons.permissions, title: _tierLabel(null, _m.hostDefaultTier), subtitle: '按 Host 的新建默认档'),
          const NewChatChoice(value: 'strict', icon: AppIcons.permissions, title: '严格', subtitle: '每次工具调用都来问'),
          const NewChatChoice(value: 'auto', icon: AppIcons.securityWarning, title: '自动', subtitle: '工具调用不再来问，红线仍会来问'),
        ],
        _m.tier ?? 'default',
        (v) => _m.tier = v == 'default' ? null : v,
      ));

  String? _projectLabel() {
    if (_m.projects.isEmpty) return null;
    final id = _m.projectId;
    if (id == null) return '无项目';
    for (final p in _m.projects) {
      if (p.json['project_id'] == id) return p.json['title'] as String? ?? '项目';
    }
    return '项目';
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final slot = current.slot!;
    return ListenableBuilder(
      listenable: Listenable.merge([_m, slot.state, current, ?current.inbox]),
      builder: (context, _) {
        final state = slot.state.value;
        final connected = state is Live;
        final waiting = <ChatSuggestion, InboxItem>{
          for (final i in (current.inbox?.need ?? const <InboxItem>[]).take(4))
            ChatSuggestion(
              i.id.startsWith('i:') ? AppIcons.chat : AppIcons.toConfirm,
              i.title.isEmpty ? '等你确认' : i.title,
              '',
              // 卡片窄：说明放不下一行时 dsh-go 整组都不显示说明，所以只写动作。
              detail: i.id.startsWith('i:') ? '等你回答' : '等你批准',
              tint: SuggestionTint.amber,
            ): i,
        };
        final headerHeight = ChatHeader.heightOf(context);
        final message = switch (_m.last) {
          StartRejected(:final reason) || StartUnknown(:final reason) || StartBlocked(:final reason) || StartedTaskLocating(:final reason) => reason,
          _ => null,
        };
        final options = Wrap(alignment: WrapAlignment.center, spacing: 2, children: [
          _option(const Key('new-task-kind'), _room ? AppIcons.chat : AppIcons.todo, _room ? '只开会话' : '任务', '建成', _pickKind),
          if (!_room) _option(const Key('new-task-behavior'), AppIcons.plan, _m.behavior == 'discuss' ? '先讨论' : '实现', '先做什么', _pickBehavior),
          _option(const Key('new-task-tier'), AppIcons.permissions, _tierLabel(_m.tier, _m.hostDefaultTier), '审批档', _pickTier),
        ]);
        return Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false,
          body: Stack(children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.only(top: headerHeight, bottom: 96 + MediaQuery.viewInsetsOf(context).bottom),
                child: Align(
                  alignment: const Alignment(0, -0.25),
                  child: SingleChildScrollView(
                    child: ChatEmptyState(
                      key: const Key('new-task-empty'),
                      connected: connected,
                      connecting: state is Connecting,
                      now: widget.now,
                      suggestions: waiting.keys.toList(),
                      tips: const [],
                      onSuggestion: (s) {
                        final i = waiting[s];
                        if (i == null) return;
                        NavScope.navOf(context)?.select(Surface.inbox, InboxSelection(i.id, answer: i.id.startsWith('i:')));
                      },
                      // 独立会话不带项目（startRoom 不收 projectId）。
                      workspace: _room ? null : _projectLabel(),
                      onWorkspace: _pickProject,
                      options: options,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ChatHeader(
                title: _room ? '新会话' : '新任务',
                status: HeaderStatus(_tone(state), switch (state) {
                  // 在线附当前路径（FR-008；原顶栏那一行）。
                  Live(:final pathType) => '${slot.profile.name} · ${pathLabel(pathType)}',
                  _ => '${slot.profile.name} · ${connView(state).label}',
                }),
                onOpenDrawer: widget.openDrawer,
                // 点标题胶囊（Host · 连接状态）看 Host 与连接：线路、重新检查、切换 Host（T063，原底部导航栏的 Host 页）。
                onTitleTap: () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HostPage(slot: slot, onOpenRemoteHosts: OrkestShellHooks.of(context)?.openRemoteHosts),
                ))),
                trailing: _MemberChip(
                  label: switch (_m.catalog.byRef(_m.comboRef)) {
                    final c? => comboTextOf(_m.catalog, c),
                    null => _m.options == null ? '读取中' : '选成员',
                  },
                  onTap: _m.combos.isEmpty ? null : _pickMember,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, 8 + MediaQuery.viewInsetsOf(context).bottom),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: AppSpace.floatingWidth),
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        OrkestConnBanner(slot: slot),
                        if (message != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Text(message, key: const Key('start-message'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                          ),
                        if (_m.retryLabel case final label?)
                          TextButton(
                            key: const Key('start-retry'),
                            onPressed: connected && !_m.submitting ? () => unawaited(_submit()) : null,
                            child: Text(label),
                          ),
                        VoiceStatusLine(controller: _voice, local: ref.read(servicesProvider).voice.local),
                        Composer(
                          key: const Key('new-task-composer'),
                          controller: _goal,
                          focusNode: _focus,
                          connected: connected && _m.retryLabel == null,
                          running: false,
                          busy: _m.submitting,
                          placeholder: _room ? '第一句话' : '要做什么？交给成员去办',
                          // 按住说话在输入条左侧，与 Room 同一个位置（dsh-go 输入条左边的「＋」）。
                          leading: VoiceMicButton(key: const Key('goal-mic'), controller: _voice, semanticLabel: '按住说话输入'),
                          onSend: () => unawaited(_submit()),
                          onStop: () {},
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        );
      },
    );
  }

  Widget _option(Key key, IconData icon, String label, String name, VoidCallback onTap) => ConstrainedBox(
        key: key,
        constraints: const BoxConstraints(maxWidth: 200),
        child: SetupItem(icon: icon, label: label, semanticsLabel: '$name: $label', onTapHint: '更改', onTap: onTap),
      );
}

/// 「交给谁」：dsh-go 顶栏的模型胶囊（`ModelChip`）同一个样子——顶栏玻璃、胶囊形、字 + 下拉箭头。
class _MemberChip extends StatelessWidget {
  const _MemberChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final em = MediaQuery.textScalerOf(context).scale(13);
    return GlassSurface(
      key: const Key('new-task-member'),
      tier: GlassTier.chrome,
      style: DshThemeStyle.of(context).headerGlass(theme.colorScheme),
      stadium: true,
      grouped: true,
      onTap: onTap,
      child: Semantics(
        label: '交给谁：$label',
        button: true,
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              // 窄屏（360dp）顶栏放不下 10 个字时跟着缩、省略，不溢出。
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: em * 10),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelMedium?.copyWith(fontSize: 13)),
                ),
              ),
              const SizedBox(width: 2),
              Icon(AppIcons.expand, size: 16, color: theme.colorScheme.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
}
