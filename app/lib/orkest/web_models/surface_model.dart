// 移植自 Orkest `packages/core-ui/src/client/views/threads/surface-model.ts`（Orkest commit 50607004；F038 会话面）：
// `mainViewOf` / `nativeNoticeOf` / `rowControlsOf` / `restorePlanOf`。`sameThreadRowInput`（React memo 用的逐字段比较）不移植。
//
// 必须与 test/orkest/fixtures/web/{native-model,row-menu}.json 同步（lockstep）。
import 'native_model.dart';
import 'thread_rail.dart';
import 'threads_model.dart';

/// 会话面主区的四种内容。
enum MainView { draft, native, room, pick }

/// 主区显示什么：新会话草稿优先于已选中的 dsh / Orkest 会话。
MainView mainViewOf({required bool draft, required String? openNative, required Object? selectedRoom}) {
  if (draft) return MainView.draft;
  if (openNative != null) return MainView.native;
  if (selectedRoom != null) return MainView.room;
  return MainView.pick;
}

/// 「独立」档下 dsh 会话列表旁的说明行（不得无声消失）。
class NativeNotice {
  const NativeNotice(this.kind, this.text);

  /// `missing` = dsh 会话服务缺席；`loading` = 成员会话清单还在读；`unknown` = 读取失败（带原因）。
  final String kind;
  final String text;

  Map<String, Object?> toJson() => {'kind': kind, 'text': text};
}

/// web `nativeNoticeOf(input)`：不出说明时为 null。
NativeNotice? nativeNoticeOf({required RoomCategory category, required bool sessionsPresent, required MemberIds member}) {
  if (category != RoomCategory.solo) return null;
  if (!sessionsPresent) return const NativeNotice('missing', NativeCopy.servicesMissing);
  return switch (member) {
    MemberIdsReady() => null,
    MemberIdsUnknown(reason: null) => const NativeNotice('loading', NativeCopy.filterLoading),
    MemberIdsUnknown(:final reason) => NativeNotice('unknown', '${NativeCopy.filterUnknown}（$reason）'),
  };
}

/// 一行上要给的控件。
class RowControls {
  const RowControls({required this.pin, required this.archive, this.restore});

  /// `toggle` = 置顶 / 取消置顶；`unavailable` = 该能力缺席（置灰，不隐藏）；`none` = 不给（归档视图的行）。
  final String pin;

  /// 行内「归档」（只在正常视图：已结束的 Orkest 会话、dsh 会话）。
  final bool archive;

  /// 归档视图里该行的恢复动作（null = 不在归档视图）。
  final ThreadArchiveReason? restore;

  Map<String, Object?> toJson() => {'pin': pin, 'archive': archive, 'restore': ?restore?.wire};
}

/// web `rowControlsOf(row, caps)`：置顶开关与是否已结束无关；归档视图里的行只给恢复。
RowControls rowControlsOf(ThreadRailRow row, {required bool nativePin}) {
  final reason = row.archiveReason;
  if (reason != null) return RowControls(pin: 'none', archive: false, restore: reason);
  if (row.kind == ThreadRailRowKind.native) return RowControls(pin: nativePin ? 'toggle' : 'unavailable', archive: true);
  return RowControls(pin: 'toggle', archive: row.ended == true);
}

/// 恢复所属任务的确认文案。
const restoreTaskConfirm = '恢复所属任务会恢复整个任务及其会话，继续？';

/// 归档视图里「恢复」这一行要做什么。
sealed class RestorePlan {
  const RestorePlan();

  /// wire 值：`native` / `room` / `task` / `error`。
  String get kind;
  Map<String, Object?> toJson() => {'kind': kind};
}

final class RestoreNative extends RestorePlan {
  const RestoreNative();
  @override
  String get kind => 'native';
}

final class RestoreRoom extends RestorePlan {
  const RestoreRoom();
  @override
  String get kind => 'room';
}

/// 所属任务归档：确认后 `restoreTask`，不调 `restoreRoom`。
final class RestoreTask extends RestorePlan {
  const RestoreTask(this.taskId, {this.confirm = restoreTaskConfirm});
  final String taskId;
  final String confirm;
  @override
  String get kind => 'task';
  @override
  Map<String, Object?> toJson() => {'kind': kind, 'taskId': taskId, 'confirm': confirm};
}

final class RestoreError extends RestorePlan {
  const RestoreError(this.message);
  final String message;
  @override
  String get kind => 'error';
  @override
  Map<String, Object?> toJson() => {'kind': kind, 'message': message};
}

/// web `restorePlanOf(row, rooms)`：[rooms] 只读 `roomId` / `taskId`（`RoomListRow` JSON 即可）。
RestorePlan restorePlanOf(ThreadRailRow row, Iterable<Map<String, Object?>> rooms) {
  switch (row.archiveReason) {
    case ThreadArchiveReason.native:
      return const RestoreNative();
    case ThreadArchiveReason.room:
      return const RestoreRoom();
    case ThreadArchiveReason.task || ThreadArchiveReason.both:
      String? taskId;
      for (final x in rooms) {
        if (x['roomId'] == row.key) {
          taskId = x['taskId'] as String?;
          break;
        }
      }
      return taskId == null ? const RestoreError('找不到所属任务') : RestoreTask(taskId);
    case null:
      return const RestoreError('这一行不在归档视图里');
  }
}
