// 从任务面 / 会话面 / 搜索进入会话的唯一入口（F044 T033 / T034 / T039）。Orkest 会话进 Room 页（T015）；dsh 会话先用最新清单
// 重判（spec FR-016「打开前再判一次」），通过才进对话页（`dsh_sessions/`），不通过留在原处并写明原因。
// 在主壳之下（T039）改所在面的选中项：单栏推成详情页、双栏显示在详情栏；不在主壳之下时推一个页面（旧路径）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dsh_conversation_page.dart';
import '../../state/current_host.dart';
import '../../state/dsh_source.dart';
import '../adaptive/nav_scope.dart';
import '../adaptive/nav_state.dart';
import '../navigation.dart';
import '../widgets/framed_page.dart';
import 'room_open.dart';

/// 打开 Orkest 会话（任务的主 Room 或会话面的一行）。[surface]：在哪个面的详情里打开（任务面 / 会话面）；
/// [rowKey]：列表里那一行的 key 值（双栏下标出当前项）；[notice]：进来时要写明的原因。
Future<void> openRoom(BuildContext context, String roomId, String title, {Surface surface = Surface.tasks, String? rowKey, String? notice}) async {
  final nav = NavScope.navOf(context);
  if (nav != null) {
    nav.select(surface, RoomSelection(roomId, title: title, rowKey: rowKey, notice: notice));
    return;
  }
  await openRoomPage(context, ProviderScope.containerOf(context).read(currentHostProvider), roomId, title: title, notice: notice);
}

/// 打开 dsh 会话：用最新清单重判，通过后进对话页（主壳之下 = 会话面的选中项）；不通过时写明原因、不跳转。
/// 返回是否打开了（抽屉据此决定收不收起：不通过时留在原处）。
Future<bool> openDshSession(BuildContext context, String sessionId, String title, {String? rowKey}) async {
  final current = ProviderScope.containerOf(context).read(currentHostProvider);
  final source = current.lists?.rooms.native;
  if (source == null || current.slot == null) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final nav = NavScope.navOf(context);
  final navigator = Navigator.of(context);
  final refusal = await source.recheck(sessionId);
  if (refusal != null) {
    messenger?.showSnackBar(SnackBar(key: const Key('dsh-open-refused'), content: Text(refusal)));
    return false;
  }
  if (nav != null) {
    nav.select(Surface.sessions, DshSelection(sessionId, title: title, rowKey: rowKey));
    return true;
  }
  if (!navigator.mounted) return false;
  unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => dshSessionPage(sessionId, title))));
  return true;
}

/// dsh 会话的详情（单栏推成页、双栏放在详情栏、Activity 重建后按选中项恢复）。对话模型随这一页建、随它销毁。
/// 从恢复的选中项直接进来时没有经过 [openDshSession] 的重判：对话模型自己在激活前先过 `MemberGate.openable`（T034）。
Widget dshSessionPage(String sessionId, String title) => _DshSessionDetail(key: Key('dsh-page:$sessionId'), sessionId: sessionId, title: title);

class _DshSessionDetail extends ConsumerStatefulWidget {
  const _DshSessionDetail({super.key, required this.sessionId, required this.title});
  final String sessionId;
  final String title;

  @override
  ConsumerState<_DshSessionDetail> createState() => _DshSessionDetailState();
}

class _DshSessionDetailState extends ConsumerState<_DshSessionDetail> {
  DshConversationModel? _model;
  String? Function()? _blocked;

  @override
  void initState() {
    super.initState();
    final current = ref.read(currentHostProvider);
    final source = current.lists?.rooms.native;
    if (source != null && current.slot != null) {
      _model = source.conversation(widget.sessionId, current.policy);
      _blocked = blockedBy(current.policy);
    }
  }

  @override
  void dispose() {
    _model?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = _model;
    if (m == null) return FramedPage(title: widget.title, body: const SizedBox.shrink());
    return DshConversationPage(model: m, title: widget.title, blocked: _blocked);
  }
}
