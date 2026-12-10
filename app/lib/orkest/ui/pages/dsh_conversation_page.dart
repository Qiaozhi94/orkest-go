// dsh 会话的对话页（F044 T034，spec FR-016，design §0 B11 / §2「dsh 会话」）：看消息与工具调用、发消息、停止运行中的一轮、
// 在对话里应答审批（允许本次 / 拒绝）与提问。只渲染 [DshConversationModel]（不引用 dsh_client）；没有改名、分叉、模型切换与
// 工作区管理的入口（web 会话面也不提供）。对话中被判为成员会话即关闭并写明原因。
//
// 结构照 dsh-go 会话页（消息流 → 待应答的审批 / 提问卡 → 输入框，发送 / 停止同一个按钮位）；dsh-go 的 `ui/chat/` 复制件
// 依赖其 App 层状态，尚未接入（analysis_options 排除），这里先用 Material 组件按同一布局实现。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/chat/chat_header.dart';
import '../../../ui/chat/composer.dart';
import '../../../ui/chat/render/markdown_body.dart';
import '../../../ui/chat/widgets/chat_card.dart';
import '../../../ui/chat/widgets/user_bubble.dart';
import '../../../ui/common/capsule_chip.dart';
import '../../../ui/common/status_dot.dart' show StatusTone;
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../security/action_policy.dart';
import '../../state/dsh_source.dart';
import '../shell/drawer_opener.dart';
import 'inbox_cards.dart' show cardKeys;

class DshConversationPage extends StatefulWidget {
  const DshConversationPage({super.key, required this.model, required this.title, this.blocked});
  final DshConversationModel model;
  final String title;

  /// 写按钮置灰的原因（连接不在 live 时）；null = 可写。
  final String? Function()? blocked;

  @override
  State<DshConversationPage> createState() => _DshConversationPageState();
}

class _DshConversationPageState extends State<DshConversationPage> {
  final _draft = TextEditingController();
  final Map<String, Map<String, List<String>>> _picked = {};
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_onModel);
  }

  @override
  void dispose() {
    widget.model.removeListener(_onModel);
    _draft.dispose();
    super.dispose();
  }

  void _onModel() {
    final reason = widget.model.closedReason;
    if (reason == null || _closing || !mounted) return;
    _closing = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).maybePop();
    messenger?.showSnackBar(SnackBar(key: const Key('dsh-closed'), content: Text(reason)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.model,
        builder: (context, _) {
          final m = widget.model;
          final blocked = widget.blocked?.call() ?? m.notice;
          // 与 Room 一样是 dsh-go 的对话页（T063）——顶栏 ≡ 开抽屉，气泡、回答排版、卡片、输入条都是 dsh-go 的。
          return _dshPage(context, m, blocked, DrawerOpener.maybeOf(context));
        },
      );

  Widget _dshPage(BuildContext context, DshConversationModel m, String? blocked, VoidCallback? openDrawer) {
    final headerHeight = ChatHeader.heightOf(context);
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        Positioned.fill(
          child: !m.loaded
              ? const Center(child: Text('正在读取…'))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: AppSpace.readingWidth),
                    child: ListView(key: const Key('dsh-items'), padding: EdgeInsets.fromLTRB(16, headerHeight + 4, 16, 140 + inset), children: [
                      if (m.notice != null)
                        Padding(
                          key: const Key('dsh-notice'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ChatCard(icon: AppIcons.warning, title: m.notice!, titleMaxLines: 3, tone: ChatCardTone.attention, children: const []),
                        ),
                      for (final i in m.items) _dshItem(context, i),
                      for (final a in m.approvals) _dshApproval(context, a, blocked),
                      for (final q in m.questions) _dshQuestion(context, q, blocked),
                    ]),
                  ),
                ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ChatHeader(
            title: m.title ?? widget.title,
            status: HeaderStatus(m.running ? StatusTone.busy : StatusTone.idle, blocked ?? (m.running ? '正在运行' : 'dsh 会话')),
            onOpenDrawer: openDrawer,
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
              padding: EdgeInsets.fromLTRB(12, 0, 12, 8 + inset),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: AppSpace.floatingWidth),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (m.writeResult != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                        child: Text(m.writeResult!, key: const Key('dsh-write-result'), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
                      ),
                    Composer(
                      key: const Key('dsh-draft'),
                      controller: _draft,
                      connected: blocked == null,
                      running: m.running,
                      busy: false,
                      placeholder: blocked ?? '发消息…',
                      onSend: () {
                        final text = _draft.text.trim();
                        if (text.isEmpty) return;
                        _draft.clear();
                        unawaited(m.send(text));
                      },
                      onStop: () => unawaited(m.stop()),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _dshItem(BuildContext context, DshItem i) => switch (i) {
        DshUserItem(:final text) => Padding(
            key: ValueKey('dsh-item:${i.key}'),
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: UserBubble(text: text),
          ),
        DshAssistantItem(:final text, :final streaming) => Padding(
            key: ValueKey('dsh-item:${i.key}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: MarkdownBody(text: streaming ? '$text▍' : text, replyTypography: true),
          ),
        DshToolItem(:final name, :final status, :final brief) => Padding(
            key: ValueKey('dsh-item:${i.key}'),
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '$name · $status${brief.isEmpty ? '' : ' · $brief'}',
              style: AppType.monoSmall(color: DshColors.of(context).textTertiary),
            ),
          ),
        DshNoticeItem(:final text) => Padding(
            key: ValueKey('dsh-item:${i.key}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
      };

  Widget _dshApproval(BuildContext context, DshApprovalView a, String? blocked) => Padding(
        key: ValueKey('dsh-approval:${a.eventId}'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: ChatCard(
          icon: AppIcons.permissions,
          title: '等你审批 · ${a.toolName}',
          tone: ChatCardTone.attention,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (a.reason.isNotEmpty) ...[Text(a.reason, style: Theme.of(context).textTheme.bodyMedium), const SizedBox(height: 16)],
                cardKeys(
                  context,
                  left: Text('拒绝', key: Key('dsh-deny:${a.eventId}')),
                  onLeft: blocked != null ? null : () => unawaited(widget.model.answerApproval(a.eventId, allow: false)),
                  right: Text('允许本次', key: Key('dsh-allow:${a.eventId}')),
                  onRight: blocked != null ? null : () => unawaited(widget.model.answerApproval(a.eventId, allow: true)),
                ),
              ]),
            ),
          ],
        ),
      );

  Widget _dshQuestion(BuildContext context, DshQuestionView q, String? blocked) {
    final picked = _picked.putIfAbsent(q.eventId, () => {});
    final complete = q.questions.every((item) => (picked[item.id] ?? const []).isNotEmpty);
    final theme = Theme.of(context);
    return Padding(
      key: ValueKey('dsh-question:${q.eventId}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ChatCard(
        icon: AppIcons.toConfirm,
        title: '等你回答',
        tone: ChatCardTone.ask,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final item in q.questions) ...[
                if (item.header != null) Text(item.header!, style: theme.textTheme.labelMedium),
                Text(item.question, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final o in item.options)
                    CapsuleChoiceChip(
                      key: Key('dsh-option:${q.eventId}:${item.id}:${o.label}'),
                      label: o.label,
                      selected: (picked[item.id] ?? const []).contains(o.label),
                      onSelected: () => setState(() {
                        final now = [...?picked[item.id]];
                        final on = !now.contains(o.label);
                        if (!item.multiSelect) now.clear();
                        on ? now.add(o.label) : now.remove(o.label);
                        picked[item.id] = now;
                      }),
                    ),
                ]),
                const SizedBox(height: 12),
              ],
              FilledButton(
                key: Key('dsh-answer:${q.eventId}'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: blocked != null || !complete ? null : () => unawaited(widget.model.submitAnswers(q.eventId, picked)),
                child: const Text('提交回答'),
              ),
            ]),
          ),
        ],
      ),
    );
  }
}

/// 连接状态 → 写按钮置灰原因（与其它页同一张表）。
String? Function() blockedBy(ActionPolicy policy) => () => writeBlockedLabel(policy.state());
