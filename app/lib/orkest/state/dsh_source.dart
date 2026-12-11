// 会话面读 dsh 会话的接口（F044 T033 / T038；实现在 T034 的 dsh 会话模块 `lib/dsh_sessions/`）。
//
// T034 补上：可见期间的订阅租约（[DshSessionSource.show]，会话面与外屏共用一份订阅）、打开前用最新清单重判
// （[DshSessionSource.recheck]）与对话页的视图模型（[DshConversationModel]，实现在 `dsh_sessions/dsh_conversation.dart`）。
//
// 会话面只经这里读 dsh 会话：目录（`SessionListState` JSON）、工作区快照（归档 / 置顶集合，`WorkspaceSnapshot` JSON）、
// 成员会话清单与创建时间，原样交给 web 移植的 `threadRailModel` / `nativeRowsOf`（判定逻辑不在这里重写，静默失效 #39）。
// dsh 会话行的写（置顶 / 归档 / 恢复）经 [DshSessionActions]；实现方在每个动作之前先用最新清单重判（`MemberGate.openable`，
// spec FR-016 / IR-004）。本文件不引用 dsh_client。
import 'package:flutter/foundation.dart';

import '../dsh_sessions/dsh_session_hub.dart';
import '../security/action_policy.dart';
import '../web_models/native_model.dart';
import 'host_registry.dart';

/// 行菜单写的结果（Orkest 门面与 dsh 会话动作共用的形状）。
sealed class RowReply {
  const RowReply();
}

final class RowOk extends RowReply {
  const RowOk();
}

/// Host 拒绝：[code] 为拒绝码（Orkest `Rejection.code`；dsh 会话正在运行时为 [sessionActiveCode]）。
final class RowRefused extends RowReply {
  const RowRefused(this.code, this.message, {this.dispatchId, this.reason});
  final String code;
  final String message;

  /// `stop_failed` 时停不下来的派工与原因。
  final String? dispatchId;
  final String? reason;
}

/// dsh `workspace/archiveSession` 对运行中的会话回的码（design §2「行菜单」）。
const sessionActiveCode = 'session-active';

/// dsh 会话行的三个写动作（T034 实现：先过成员判定，再调 dsh 工作区接口；判定不通过回 [RowRefused]）。
abstract interface class DshSessionActions {
  Future<RowReply> pin(String sessionId, {required bool pinned});

  /// [stopActivity]：回 [sessionActiveCode] 后用户确认「停止并归档」时带上重发。
  Future<RowReply> archive(String sessionId, {bool stopActivity = false});

  Future<RowReply> unarchive(String sessionId);
}

/// 会话面读 dsh 会话的来源。变化时通知（列表、归档 / 置顶集合、成员清单、创建时间任一变化）。
abstract interface class DshSessionSource implements Listenable {
  /// dsh 会话服务就绪（false = web `nativeNoticeOf` 的 `missing`）。
  bool get present;

  /// 目录与工作区已从当前连接收到基线，可以做实时汇总。
  bool get liveDirectoryReady;

  /// `SessionListState` JSON（`{ids, byId, phase}`）；null = 目录还没到。
  Map<String, Object?>? get list;

  /// `WorkspaceSnapshot` JSON（`{items, archivedSessionIds, pinnedSessionIds?}`）；null = 基线未到。
  Map<String, Object?>? get workspaces;

  /// 成员会话清单（未就绪时一个 dsh 会话都不列）。
  MemberIds get member;

  /// dsh 会话创建时间（毫秒，只对通过判定的会话取）；缺的按未知。
  Map<String, num>? get nativeCreatedAt;

  /// Core 报告的 profile 目录（F046 专用工作区排除用）；null = 缺省。
  String? get profileDir;

  /// 行菜单动作；null = 还不能写（行菜单里 dsh 会话的写条目置灰）。
  DshSessionActions? get actions;

  /// 会话面、外屏和实时通知共用一份订阅。第一份租约开始读会话列表、工作区与成员清单，最后一份释放即取消。
  /// 返回释放函数（可重复调用）。
  void Function() show();

  /// 打开前用最新清单重判（spec FR-016「打开前再判一次」）：null = 通过，否则是给用户看的原因。
  Future<String?> recheck(String sessionId);

  /// 判定通过后的对话（调用方在离开对话页时 dispose）。
  DshConversationModel conversation(String sessionId, ActionPolicy policy);

  void dispose();
}

/// 对话页里的一项（由 `dsh_client` 的 `ChatTranscript` 折叠而来；本文件不引用 dsh_client）。
sealed class DshItem {
  const DshItem(this.key);
  final String key;
}

final class DshUserItem extends DshItem {
  const DshUserItem(super.key, this.text);
  final String text;
}

final class DshAssistantItem extends DshItem {
  const DshAssistantItem(super.key, this.text, {this.streaming = false});
  final String text;
  final bool streaming;
}

/// 工具调用：[status] 为「运行中 / 等你审批 / 已完成 / 失败 / 已拒绝 / 已取消」之一。
final class DshToolItem extends DshItem {
  const DshToolItem(super.key, this.name, this.status, this.brief);
  final String name;
  final String status;
  final String brief;
}

final class DshNoticeItem extends DshItem {
  const DshNoticeItem(super.key, this.text);
  final String text;
}

/// 待应答的审批（dsh 0.2.1 只有「允许本次」「拒绝」两种答法，T002 S8）。
class DshApprovalView {
  const DshApprovalView({required this.eventId, required this.toolName, required this.reason});
  final String eventId;
  final String toolName;
  final String reason;
}

class DshQuestionOption {
  const DshQuestionOption(this.label, this.description);
  final String label;
  final String? description;
}

class DshQuestionItem {
  const DshQuestionItem({required this.id, required this.question, required this.options, required this.multiSelect, this.header});
  final String id;
  final String question;
  final String? header;
  final List<DshQuestionOption> options;
  final bool multiSelect;
}

/// 待作答的提问（一次可含多问）。
class DshQuestionView {
  const DshQuestionView({required this.eventId, required this.questions});
  final String eventId;
  final List<DshQuestionItem> questions;
}

/// dsh 会话对话页的视图模型：只读状态 + 四个写（都经 ActionPolicy，且每处先过成员判定）。
abstract interface class DshConversationModel implements Listenable {
  String get sessionId;

  /// 会话标题（读到之前为 null）。
  String? get title;

  /// 首个快照已到。
  bool get loaded;
  bool get running;
  List<DshItem> get items;
  List<DshApprovalView> get approvals;
  List<DshQuestionView> get questions;

  /// 页顶说明（如成员清单读取中，暂不能发送）；null = 无。
  String? get notice;

  /// 最近一次写的结果（失败 / 未送达时的原因）；null = 无。
  String? get writeResult;

  /// 对话中被判为成员（或子代理 / 专用工作区）会话：非 null 时对话页关闭并写明原因。
  String? get closedReason;

  Future<void> send(String text);
  Future<void> stop();
  Future<void> answerApproval(String eventId, {required bool allow});

  /// [selected]：问题 id → 选中的选项标签。
  Future<void> submitAnswers(String eventId, Map<String, List<String>> selected);

  void dispose();
}

/// 缺省来源：没有 dsh 会话（服务未就绪、清单未知）——会话面写明原因，一个 dsh 会话都不列。
class EmptyDshSessionSource extends ChangeNotifier implements DshSessionSource {
  @override
  bool get present => false;
  @override
  bool get liveDirectoryReady => false;
  @override
  Map<String, Object?>? get list => null;
  @override
  Map<String, Object?>? get workspaces => null;
  @override
  MemberIds get member => const MemberIdsUnknown();
  @override
  Map<String, num>? get nativeCreatedAt => null;
  @override
  String? get profileDir => null;
  @override
  DshSessionActions? get actions => null;
  @override
  void Function() show() => () {};
  @override
  Future<String?> recheck(String sessionId) async => NativeCopy.servicesMissing;
  @override
  DshConversationModel conversation(String sessionId, ActionPolicy policy) => throw StateError('没有 dsh 会话来源');
}

/// 每个 Host 槽的 dsh 会话来源：`dsh_sessions/` 的会话模块（每槽一份，会话面、搜索与外屏共用）；测试换成替身。
DshSessionSource Function(HostSlot slot) dshSessionSourceFor = (slot) => DshSessionHub.of(slot).source();
