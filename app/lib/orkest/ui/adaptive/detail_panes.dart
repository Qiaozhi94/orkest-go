// 列表 → 详情的对应（F044 UX-005，design §6「自适应布局」）：收件箱 → 审批 / 提问详情，任务 → Room，会话 → 对话（Orkest
// 会话的 Room 或 dsh 会话的对话页），项目 → 文件 / 改动，运行时 → 执行器详情。单栏推成详情页、双栏显示在详情栏，用的是同一个
// 详情组件；详情自己的模型（Room 的订阅与草稿）由详情组件持有，换布局时组件连同状态整体移过去，不重建、不重新订阅。
import 'package:flutter/material.dart';

import '../../api/orkest_api.dart';
import '../../state/current_host.dart';
import '../../state/room.dart';
import '../../state/runtime.dart';
import '../pages/answer_page.dart';
import '../pages/approval_page.dart';
import '../pages/project_page.dart';
import '../pages/room_entry.dart';
import '../pages/room_page.dart';
import '../pages/runtime_page.dart';
import 'nav_state.dart';

/// 选中项的详情。
Widget detailOf(NavSelection sel, CurrentHost current, NavState nav, {RuntimeModel? runtime}) => switch (sel) {
      RoomSelection() when current.slot != null => RoomDetail(key: ValueKey(sel.id), sel: sel, current: current, nav: nav),
      DshSelection() => dshSessionPage(sel.sessionId, sel.title),
      InboxSelection(answer: true) when current.inbox != null => AnswerPage(model: current.inbox!, itemId: sel.itemId),
      InboxSelection() when current.inbox != null => ApprovalPage(model: current.inbox!, itemId: sel.itemId),
      ProjectSelection() when current.slot != null => ProjectDetailPage(slot: current.slot!, project: ProjectView(sel.project)),
      ExecutorSelection() when runtime != null => RuntimeExecutorPage(model: runtime, executorKey: sel.key),
      _ => const DetailEmpty('正在读取…'),
    };

class DetailEmpty extends StatelessWidget {
  const DetailEmpty(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Material(
        type: MaterialType.transparency,
        child: Center(
          child: Text(text, key: const Key('detail-empty'), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      );
}

/// Room 详情：持有这个 Room 的模型（订阅、草稿、发送状态）。草稿同时记进导航状态（Activity 重建后恢复）。
class RoomDetail extends StatefulWidget {
  const RoomDetail({super.key, required this.sel, required this.current, required this.nav});
  final RoomSelection sel;
  final CurrentHost current;
  final NavState nav;

  static String draftKey(String roomId) => 'room:$roomId';

  @override
  State<RoomDetail> createState() => _RoomDetailState();
}

class _RoomDetailState extends State<RoomDetail> {
  late final RoomModel _model = RoomModel(widget.current.slot!, widget.current.policy, widget.sel.roomId);
  late final String _key = RoomDetail.draftKey(widget.sel.roomId);

  @override
  void initState() {
    super.initState();
    final draft = widget.nav.draftOf(_key);
    if (draft.isNotEmpty) _model.setDraft(draft);
    _model.addListener(_saveDraft);
  }

  void _saveDraft() => widget.nav.setDraft(_key, _model.draft);

  @override
  void dispose() {
    _model.removeListener(_saveDraft);
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RoomPage(
        key: Key('room-page:${widget.sel.roomId}'),
        model: _model,
        title: widget.sel.title.isEmpty ? null : widget.sel.title,
        notice: widget.sel.notice,
        pendingFirst: widget.sel.firstMessage,
        inbox: widget.current.inbox,
      );
}
