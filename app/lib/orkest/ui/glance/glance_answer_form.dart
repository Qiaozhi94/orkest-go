import 'package:flutter/material.dart';

import '../../state/inbox.dart';
import '../../state/input_answers.dart';
import 'glance_palette.dart';
import 'glance_voice.dart';
import 'glance_widgets.dart';

/// 一张卡只处理一个请求。全部题目填齐后才提交。
class GlanceAnswerForm extends StatefulWidget {
  const GlanceAnswerForm({
    super.key,
    required this.item,
    required this.inbox,
    required this.voice,
    required this.blocked,
  });

  final InboxItem item;
  final InboxModel inbox;
  final CoverVoice voice;
  final String? blocked;

  @override
  State<GlanceAnswerForm> createState() => _GlanceAnswerFormState();
}

class _GlanceAnswerFormState extends State<GlanceAnswerForm> {
  final _picked = <String, Set<String>>{};

  String _draftKey(String question) => 'answer:${widget.item.id}/$question';

  @override
  Widget build(BuildContext context) {
    final palette = CoverPalette.of(context);
    final item = widget.item;
    final result = widget.inbox.results[item.id];
    final disabled =
        widget.blocked != null ||
        item.input?.answerable == false ||
        (result != null && result.state != ResultState.bad);
    final questions = item.questions;
    final answers = inputAnswersOf(questions, _picked, (id) => widget.voice.draftOf(_draftKey(id)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, question) in questions.indexed)
          _question(question, inputQuestionId(question, index), disabled, palette),
        GlanceBtn(
          label: '提交回答',
          kind: GlanceBtnKind.blue,
          onPressed: disabled || answers == null
              ? null
              : () => widget.inbox.answerInput(item, skip: false, answers: answers),
        ),
        if (result != null) Text(result.text, style: TextStyle(color: palette.mute)),
      ],
    );
  }

  Widget _question(Map<String, Object?> question, String id, bool disabled, CoverPalette palette) {
    final options = inputOptions(question);
    final many = question['multiSelect'] == true;
    final picked = _picked.putIfAbsent(id, () => {});
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            question['question'] as String? ?? '',
            style: TextStyle(color: palette.ink, fontWeight: FontWeight.w600),
          ),
          if (options.isEmpty)
            TextFormField(
              key: Key(_draftKey(id)),
              initialValue: widget.voice.draftOf(_draftKey(id)),
              enabled: !disabled,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(hintText: '写下回答'),
              onChanged: (text) => setState(() => widget.voice.setDraft(_draftKey(id), text)),
            )
          else
            for (final option in options)
              GlanceBtn(
                label: option['label'] as String,
                kind: picked.contains(inputOptionId(option)) ? GlanceBtnKind.blue : GlanceBtnKind.plain,
                onPressed: disabled
                    ? null
                    : () => setState(() {
                        final value = inputOptionId(option);
                        if (!many) picked.clear();
                        if (!picked.add(value)) picked.remove(value);
                      }),
              ),
        ],
      ),
    );
  }
}
