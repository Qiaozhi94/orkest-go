// 作答（AG-05，FR-003）：题目随收件箱条目下发（提问待答账本，内存不落盘）；全部题目有答案才能「提交回答」，「跳过」= decline。
import 'package:flutter/material.dart';

import '../../../ui/common/app_sheet.dart' show groupTitleStyle;
import '../../../ui/common/list_page_row.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/shapes.dart';
import '../../../ui/theme/glass.dart';
import '../../state/inbox.dart';
import '../adaptive/nav_scope.dart';
import 'inbox_cards.dart';
import '../widgets/framed_page.dart';
import '../widgets/conn_banner.dart';

class AnswerPage extends StatefulWidget {
  const AnswerPage({super.key, required this.model, required this.itemId});
  final InboxModel model;
  final String itemId;

  @override
  State<AnswerPage> createState() => _AnswerPageState();
}

class _AnswerPageState extends State<AnswerPage> {
  InboxItem? _last;
  final Map<String, Set<String>> _picked = {};
  final Map<String, TextEditingController> _text = {};

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // F044 T063：dsh-go 的二级页；题目一题一张卡，选项是卡片行（选中打勾），按钮与 dsh-go 审批卡同尺寸。
    return AppPage(
      title: '回答提问',
      leading: noBackLeading(context),
      slivers: [SliverList.list(children: [
        OrkestConnBanner(slot: widget.model.slot, padding: const EdgeInsets.fromLTRB(16, 0, 16, 12)),
        ListenableBuilder(
          listenable: Listenable.merge([widget.model, widget.model.slot.state]),
          builder: (context, _) {
            final live = widget.model.byId(widget.itemId);
            if (live != null) _last = live;
            final it = live ?? _last;
            if (it == null) return Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(widget.model.loaded ? '这条已处理' : '正在读取…')));
            final qs = it.questions;
            final r = widget.model.results[it.id];
            final busy = r != null && r.state != ResultState.bad;
            final blocked = live == null ? '已处理' : blockedOf(widget.model);
            final disabled = blocked != null || busy;
            String idOf(Map<String, Object?> q, int n) => q['id'] as String? ?? '$n';
            bool answered(Map<String, Object?> q, int n) {
              final opts = (q['options'] as List?) ?? const [];
              if (opts.isEmpty) return (_text[idOf(q, n)]?.text.trim() ?? '').isNotEmpty;
              return (_picked[idOf(q, n)] ?? const {}).isNotEmpty;
            }

            final complete = qs.isNotEmpty && [for (var n = 0; n < qs.length; n++) answered(qs[n], n)].every((b) => b);
            final theme = Theme.of(context);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (live == null)
                const Padding(padding: EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('已处理', key: Key('settled'), style: TextStyle(fontWeight: FontWeight.w600))),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(it.title, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
              if (qs.isEmpty) Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text(it.input?.message ?? it.entry.summary)),
              for (var n = 0; n < qs.length; n++) _question(qs[n], idOf(qs[n], n), disabled),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: cardKeys(
                  context,
                  left: const Text('跳过'),
                  onLeft: disabled ? null : () => widget.model.answerInput(it, skip: true),
                  right: const Text('提交回答'),
                  onRight: disabled || !complete
                      ? null
                      : () => widget.model.answerInput(it, skip: false, answers: {
                            for (var n = 0; n < qs.length; n++)
                              idOf(qs[n], n): ((qs[n]['options'] as List?) ?? const []).isEmpty
                                  ? _text[idOf(qs[n], n)]!.text.trim()
                                  : (qs[n]['multiSelect'] == true ? _picked[idOf(qs[n], n)]!.toList() : _picked[idOf(qs[n], n)]!.first),
                          }),
                ),
              ),
              if (r != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: ResultRow(r)),
            ]);
          },
        ),
      ])],
    );
  }

  String _draftKey(String questionId) => 'answer:${widget.itemId}/$questionId';

  Widget _question(Map<String, Object?> q, String id, bool disabled) {
    final opts = ((q['options'] as List?) ?? const []).cast<Map>();
    final multi = q['multiSelect'] == true;
    final picked = _picked.putIfAbsent(id, () => {});
    // 提交选项 id（与桌面 question-model.ts answersOf 一致）；没有 id 的旧形状退回用标签。
    String valueOf(Map o) => (o['id'] as String?) ?? (o['label'] as String);
    final title = q['question'] as String? ?? '';
    if (opts.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), child: Text(title, style: groupTitleStyle(context))),
          GlassSurface(
            borderRadius: AppShape.radiusLg,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: TextField(
              controller: _text.putIfAbsent(id, () => TextEditingController(text: NavScope.navOf(context)?.draftOf(_draftKey(id)) ?? '')),
              enabled: !disabled,
              minLines: 1,
              maxLines: 6,
              onChanged: (v) {
                // 草稿记进导航状态：换布局、Activity 重建后都还在（NFR-007）。
                NavScope.navOf(context)?.setDraft(_draftKey(id), v);
                setState(() {});
              },
              decoration: const InputDecoration(hintText: '写下回答', border: InputBorder.none),
            ),
          ),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ListPageCard(title: title, children: [
        for (final o in opts)
          ListPageRow(
            icon: picked.contains(valueOf(o)) ? (multi ? AppIcons.checkboxOn : AppIcons.radioOn) : (multi ? AppIcons.checkboxOff : AppIcons.radioOff),
            iconColor: picked.contains(valueOf(o)) ? Theme.of(context).colorScheme.primary : null,
            title: o['label'] as String,
            subtitle: o['description'] as String?,
            subtitleMaxLines: 2,
            chevron: false,
            onTap: disabled
                ? null
                : () => setState(() {
                      final v = valueOf(o);
                      if (multi) {
                        picked.contains(v) ? picked.remove(v) : picked.add(v);
                      } else {
                        picked
                          ..clear()
                          ..add(v);
                      }
                    }),
          ),
      ]),
    );
  }
}
