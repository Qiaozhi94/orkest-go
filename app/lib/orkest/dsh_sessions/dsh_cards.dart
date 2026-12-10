// 外屏 dsh 会话卡的只读模型（F044 T034，spec FR-019「外屏上的 dsh 会话卡」/ AC-020，DOC-043）。
//
// 外屏（`ui/glance/`）只经这里读 dsh 会话、不直接引用 dsh_client 的会话接口：与会话面走同一个会话模块与同一套成员判定、
// 共用一份订阅（外屏可见期间持有租约，两处都不可见才取消）。清单未就绪不出任何 dsh 卡；只列通过判定、未归档、非空白的会话。
// 名字、运行中 / 空闲、最近活动时刻取自会话列表与 `session/control`；概述取 `session/projections`（读取不激活，T002 S5），
// 只对当前卡与左右各一张按需读取（[DshCardModel.loadOverview]）。dsh 会话的审批不进收件箱，所以 dsh 卡没有「等你」。
// 对 dsh 卡说话确认发送走 `dsh_conversation.dart` 的 `sendFromCover`（先重判、再激活、再 prompt）。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../state/host_registry.dart';
import '../web_models/native_model.dart';
import 'dsh_session_hub.dart';

class DshCard {
  const DshCard({required this.id, required this.title, required this.running, required this.lastActivityAt, this.overview});
  final String id;
  final String title;
  final bool running;

  /// 毫秒时间戳。
  final int lastActivityAt;

  /// 概述（读到之前为 null，外屏显示占位）。
  final String? overview;
}

class DshCardModel extends ChangeNotifier {
  /// 外屏可见期间持有（[dispose] 释放租约）。
  DshCardModel(HostSlot slot) : _hub = DshSessionHub.of(slot) {
    _release = _hub.show();
    _hub.addListener(notifyListeners);
  }

  final DshSessionHub _hub;
  late final void Function() _release;
  final Map<String, String?> _overview = {};
  final Set<String> _loading = {};

  /// 成员清单就绪（未就绪时一张 dsh 卡都不出）。
  bool get ready => _hub.gate.effective is MemberIdsReady;

  /// 通过判定、未归档、非空白的 dsh 会话，按最近活动倒序。
  List<DshCard> get cards {
    if (!ready) return const [];
    final archived = _hub.archivedIds;
    final out = <DshCard>[];
    for (final id in _hub.gate.filter(_hub.listJson == null ? const <String>[] : (_hub.listJson!['ids'] as List).cast<String>())) {
      if (archived.contains(id)) continue;
      final row = (_hub.listJson!['byId'] as Map<String, Object?>)[id] as Map<String, Object?>;
      if (row['blank'] == true) continue;
      out.add(DshCard(
        id: id,
        title: row['displayTitle'] as String,
        running: row['running'] == true,
        lastActivityAt: (row['updatedAt'] as num).toInt(),
        overview: _overview[id],
      ));
    }
    out.sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
    return out;
  }

  /// 读概述（`session/projections`，不激活）：只对通过判定的会话；读过即缓存。
  Future<void> loadOverview(String id) async {
    if (_overview.containsKey(id) || _loading.contains(id) || !_hub.gate.openable(id)) return;
    _loading.add(id);
    try {
      final p = await _hub.gated.projections(id);
      _overview[id] = p == null ? null : overviewOf(p.values);
      notifyListeners();
    } on Object {
      // 读不到：保持占位，下次再试。
    } finally {
      _loading.remove(id);
    }
  }

  /// 外屏卡片左滑「停止」：停止这一轮（`session/cancel`，经成员判定闸；写操作闸由调用方的 action_policy 过）。
  Future<void> cancel(String id) => _hub.gated.cancel(id);

  /// 外屏卡片左滑「归档」（撤销窗口过后才调用）；运行中的不在这里归档（先「停止」）。
  Future<void> archive(String id) => _hub.gated.archive(id);

  /// 概况：进行中的待办 → 待办进度 → 无。
  static String? overviewOf(Map<String, Object?> values) {
    final todos = values['todos'];
    if (todos is! List || todos.isEmpty) return null;
    final items = todos.whereType<Map<Object?, Object?>>().toList();
    final doing = items.where((t) => t['status'] == 'in_progress').map((t) => t['content']).whereType<String>().firstOrNull;
    final done = items.where((t) => t['status'] == 'completed').length;
    return doing == null ? '待办 $done/${items.length}' : '$doing（待办 $done/${items.length}）';
  }

  @override
  void dispose() {
    _hub.removeListener(notifyListeners);
    _release();
    super.dispose();
  }
}
