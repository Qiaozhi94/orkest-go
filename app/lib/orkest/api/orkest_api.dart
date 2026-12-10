// Orkest Typert Remote 门面的逐方法绑定（F044 T009，design §4「客户端用到的门面」）。
//
// 每个调用：参数按快照 `params.<服务>.<方法>` 校验（多一个、少一个都不发）→ 包成 wire 实参（`input` / `_input`）→
// 返回值按 `returns.<服务>.<方法>` 严格解码；`{ok: false, …}` 按 `Rejection` 解码成 [Rejected]（门控码另抛 [CoreUnready]）。
// 一切失败都以 [RemoteFailure] 抛出，由连接状态机归类（design §5）。本文件不直接引用 dsh_client。
import 'dart:async';

import 'contract.dart';
import 'dto.g.dart';
import 'remote_channel.dart';

export 'dto.g.dart';

/// 一次调用的业务结果：成功值，或 Host 的结构化拒绝。
sealed class Outcome<T> {
  const Outcome();
}

final class Ok<T> extends Outcome<T> {
  const Ok(this.value);
  final T value;
}

final class Rejected<T> extends Outcome<T> {
  const Rejected(this.rejection);
  final Rejection rejection;
  String get code => rejection.code;
}

typedef Wire = Map<String, Object?>;

class OrkestApi {
  OrkestApi(this._channel, this._schema);

  final RemoteChannel _channel;
  final ContractSchema _schema;

  /// 契约快照里有这个方法的参数形状（没有的方法不能调：参数校验会当成契约不符）。
  bool supports(String service, String method) => _schema.has('params.$service.$method');

  // ---- 内部 ----

  Wire _args(String service, String method, Object? input) {
    try {
      _schema.checkParams(service, method, input);
    } on ContractMismatch catch (e) {
      throw ContractFailure('参数与门面不符：$e', mismatch: e);
    }
    return {_schema.wireNameOf(service, method): input};
  }

  Object? _decode(String service, String method, Object? value, {String? contract}) {
    final endpoint = '$service/$method';
    try {
      if (contract != null) {
        _schema.check(contract, value, method: endpoint);
      } else {
        _schema.check('returns.$service.$method', value, method: endpoint);
      }
    } on ContractMismatch catch (e) {
      throw ContractFailure('返回值与契约快照不符：$e', mismatch: e);
    }
    return value;
  }

  Future<Outcome<T>> _unary<T>(String service, String method, Object? input, T Function(Object?) wrap, {String? contract}) async {
    final args = _args(service, method, input);
    final Object? value;
    try {
      value = await _channel.call('$service/$method', args);
    } on Object catch (e) {
      throw classifyFailure(e);
    }
    if (value is Map && value['ok'] == false) {
      _decode(service, method, value, contract: 'Rejection');
      final rejection = Rejection(value.cast<String, Object?>());
      if (coreGateCodes.contains(rejection.code)) throw CoreUnready(rejection.code, rejection.message);
      return Rejected<T>(rejection);
    }
    return Ok<T>(wrap(_decode(service, method, value, contract: contract)));
  }

  Stream<T> _stream<T>(String service, String method, Object? input, T Function(Object?) wrap) {
    final args = _args(service, method, input);
    return _channel.open('$service/$method', args).transform(
      StreamTransformer<Object?, T>.fromHandlers(
        handleData: (value, sink) {
          try {
            sink.add(wrap(_decode(service, method, value)));
          } on RemoteFailure catch (e) {
            sink.addError(e);
          }
        },
        handleError: (error, stack, sink) => sink.addError(classifyFailure(error), stack),
      ),
    );
  }

  static List<T> _list<T>(Object? v, T Function(Map<String, Object?>) of) => [for (final e in v as List<Object?>) of(e as Map<String, Object?>)];
  static Map<String, Object?> _map(Object? v) => v as Map<String, Object?>;

  // ---- P1：收件箱、审批、作答 ----

  Future<Outcome<CoreFacts>> coreFacts() => _unary('orkestProjection', 'coreFacts', const <String, Object?>{}, (v) => CoreFacts(_map(v)));

  Future<Outcome<List<ActionInboxEntry>>> actionInbox() =>
      _unary('orkestProjection', 'actionInbox', const <String, Object?>{}, (v) => _list(v, ActionInboxEntry.new));

  Stream<List<ActionInboxEntry>> watchActionInbox() =>
      _stream('orkestProjection', 'watchActionInbox', const <String, Object?>{}, (v) => _list(v, ActionInboxEntry.new));

  Future<Outcome<ApprovalCardInfo>> approvalCardInfo({required String executionId, required String requestId}) =>
      _unary('orkestDispatch', 'approvalCardInfo', {'executionId': executionId, 'requestId': requestId}, (v) => ApprovalCardInfo(_map(v)));

  /// [action]：`{kind: remember, rules: [...]}` / `{kind: grant_dispatch}` / `{kind: upgrade_task_to_auto}`（门面 `AnswerApprovalInput`）。
  Future<Outcome<ApprovalAnswer>> answerApproval({
    required String executionId,
    required String requestId,
    required String decision,
    Map<String, Object?>? action,
  }) =>
      _unary('orkestDispatch', 'answerApproval', {
        'executionId': executionId,
        'requestId': requestId,
        'decision': decision,
        'action': ?action,
      }, (v) => ApprovalAnswer(_map(v)));

  /// [scope]：`{all: true}` 或 `{roomId}`。
  Future<Outcome<ApprovalBatchPreview>> previewApprovalBatch(Map<String, Object?> scope) =>
      _unary('orkestDispatch', 'previewApprovalBatch', scope, (v) => ApprovalBatchPreview(_map(v)));

  Future<Outcome<ApprovalBatchResult>> answerApprovalsBatch({required String token, required List<Map<String, Object?>> items, required String decision}) =>
      _unary('orkestDispatch', 'answerApprovalsBatch', {'token': token, 'items': items, 'decision': decision}, (v) => ApprovalBatchResult(_map(v)));

  /// [action]：`accept`（作答）/ `decline`（跳过）（门面 `AnswerInputInput`）；[answers] 按题目 id，值为选项标签数组或自由文本。
  Future<Outcome<InputAnswerResult>> answerInput({
    required String executionId,
    required String requestId,
    required String action,
    Object? answers,
  }) =>
      _unary('orkestDispatch', 'answerInput', {
        'executionId': executionId,
        'requestId': requestId,
        'action': action,
        'answers': ?answers,
      }, (v) => InputAnswerResult(_map(v)));

  // ---- P2：任务面、会话面、Room、运行时 ----

  Stream<List<TaskListRow>> watchTaskList() =>
      _stream('orkestProjection', 'watchTaskList', const <String, Object?>{}, (v) => _list(v, TaskListRow.new));

  Stream<List<RoomListRow>> watchRoomList() =>
      _stream('orkestProjection', 'watchRoomList', const <String, Object?>{}, (v) => _list(v, RoomListRow.new));

  Stream<RoomView> watchRoom(String roomId) => _stream('orkestProjection', 'watchRoom', {'roomId': roomId}, (v) => RoomView(_map(v)));

  Future<Outcome<List<String>>> memberSessionIds() => _unary('orkestProjection', 'memberSessionIds', const <String, Object?>{},
      (v) => [for (final e in _map(v)['ids'] as List<Object?>) e as String]);

  /// 只传成员判定（`MemberGate.openable`）通过的 id（静默失效 #41 ③ / #39）。
  Future<Outcome<Map<String, num?>>> nativeCreatedAt(List<String> sessionIds) => _unary('orkestProjection', 'nativeCreatedAt',
      {'sessionIds': sessionIds}, (v) => {for (final e in v as List<Object?>) (e as Map)['sessionId'] as String: e['createdAt'] as num?});

  Future<Outcome<RuntimeView>> runtimeView() => _unary('orkestProjection', 'runtimeView', const <String, Object?>{}, (v) => RuntimeView(_map(v)));

  Stream<RuntimeView> watchRuntime() => _stream('orkestProjection', 'watchRuntime', const <String, Object?>{}, (v) => RuntimeView(_map(v)));

  Stream<ExecutionStreamItem> executionEvents(String executionId) =>
      _stream('orkestProjection', 'executionEvents', {'executionId': executionId}, (v) => ExecutionStreamItem(_map(v)));

  Future<Outcome<ExecutionAnswer>> executionAnswer(String executionId) =>
      _unary('orkestProjection', 'executionAnswer', {'executionId': executionId}, (v) => ExecutionAnswer(_map(v)));

  Future<Outcome<SendResult>> send(Map<String, Object?> input) => _unary('orkestDispatch', 'send', input, (v) => SendResult(_map(v)));

  Future<Outcome<Dispatch>> confirmRecommendation({required String dispatchId, required String idempotencyKey}) =>
      _unary('orkestCoordinator', 'confirm', {'dispatchId': dispatchId, 'idempotencyKey': idempotencyKey}, (v) => Dispatch(_map(v)));

  Future<Outcome<Dispatch>> rejectRecommendation(String dispatchId) =>
      _unary('orkestCoordinator', 'reject', {'dispatchId': dispatchId}, (v) => Dispatch(_map(v)));

  Future<Outcome<Dispatch>> acknowledgeFailure(String dispatchId) =>
      _unary('orkestDispatch', 'acknowledgeFailure', {'dispatchId': dispatchId}, (v) => Dispatch(_map(v)));

  Future<Outcome<Dispatch>> cancelPendingStart(String dispatchId) =>
      _unary('orkestDispatch', 'cancelPendingStart', {'dispatchId': dispatchId}, (v) => Dispatch(_map(v)));

  /// 停止当前一轮（Orkest `orkestDispatch.stop`）：外屏卡片左滑「停止」用；能力位 false 的执行器由 Core 拒绝并写明原因。
  /// 契约快照里还没有它的参数形状时调用会以契约不符失败——调用方先问 [supports]。
  Future<Outcome<Dispatch>> stop(String dispatchId) => _unary('orkestDispatch', 'stop', {'dispatchId': dispatchId}, (v) => Dispatch(_map(v)));

  // ---- 行菜单（FR-018） ----

  Future<Outcome<Task>> setTaskPinned(String taskId, bool pinned) =>
      _unary('orkestTasks', 'setFlags', {'taskId': taskId, 'pinned': pinned}, (v) => Task(_map(v)));

  Future<Outcome<Task>> setTaskTitle(String taskId, String title) =>
      _unary('orkestTasks', 'setTitle', {'taskId': taskId, 'title': title}, (v) => Task(_map(v)));

  Future<Outcome<WindDownPreview>> previewWindDown(Map<String, Object?> scope, String action) =>
      _unary('orkestRooms', 'previewWindDown', {'scope': scope, 'action': action}, (v) => WindDownPreview(_map(v)));

  Future<Outcome<Task>> archiveTask({required String taskId, required String fingerprint, required String idempotencyKey}) =>
      _unary('orkestTasks', 'archiveTask', {'taskId': taskId, 'fingerprint': fingerprint, 'idempotencyKey': idempotencyKey}, (v) => Task(_map(v)));

  Future<Outcome<Task>> restoreTask({required String taskId, required String idempotencyKey}) =>
      _unary('orkestTasks', 'restoreTask', {'taskId': taskId, 'idempotencyKey': idempotencyKey}, (v) => Task(_map(v)));

  Future<Outcome<Room>> setRoomPinned(String roomId, bool pinned) =>
      _unary('orkestRooms', 'setPinned', {'roomId': roomId, 'pinned': pinned}, (v) => Room(_map(v)));

  Future<Outcome<Room>> renameRoom(String roomId, String title) =>
      _unary('orkestRooms', 'renameRoom', {'roomId': roomId, 'title': title}, (v) => Room(_map(v)));

  Future<Outcome<Room>> archiveRoom(String roomId) => _unary('orkestRooms', 'archiveRoom', {'roomId': roomId}, (v) => Room(_map(v)));

  Future<Outcome<Room>> restoreRoom(String roomId) => _unary('orkestRooms', 'restoreRoom', {'roomId': roomId}, (v) => Room(_map(v)));

  // ---- P3：派工、新会话、项目 ----

  Future<Outcome<StartOptions>> startOptions() => _unary('orkestProjection', 'startOptions', const <String, Object?>{}, (v) => StartOptions(_map(v)));

  /// 拒绝带 `taskId` = 任务已建、首派未发出（`start-task.ts` 第 ③ 步）：按 [StartTaskResult] 整体解码，调用方看 `ok` / `taskId`。
  Future<StartTaskResult> startTask(Map<String, Object?> input) async {
    final args = _args('orkestDispatch', 'startTask', input);
    final Object? value;
    try {
      value = await _channel.call('orkestDispatch/startTask', args);
    } on Object catch (e) {
      throw classifyFailure(e);
    }
    final v = _decode('orkestDispatch', 'startTask', value, contract: 'StartTaskResult') as Map;
    if (v['ok'] == false && coreGateCodes.contains(v['code'])) throw CoreUnready('${v['code']}', '${v['message']}');
    return StartTaskResult(v.cast<String, Object?>());
  }

  Future<Outcome<StartRoomResult>> startRoom(Map<String, Object?> input) =>
      _unary('orkestRooms', 'startRoom', input, (v) => StartRoomResult(_map(v)), contract: 'StartRoomResult');

  Future<Outcome<List<ProjectView>>> listProjects({bool includeArchived = true}) =>
      _unary('orkestProjects', 'listProjects', {'includeArchived': includeArchived}, (v) => _list(v, ProjectView.new));

  /// 首页项目胶囊用的项目列表（F044 T063）：Host 没有项目服务时抛 [PluginUnavailable]（不进只读）——首页一打开就读，
  /// 不能因为它把整个连接降成只读；项目面仍用 [listProjects]，缺服务时写明「项目服务不可用」并进只读。
  Future<List<ProjectView>> listProjectsForStart() =>
      _plugin('orkestProjects', 'listProjects', {'includeArchived': false}, (v) => _list(v, ProjectView.new));

  Future<Outcome<List<ProjectRepoView>>> listRepos(String projectId) =>
      _unary('orkestProjects', 'listRepos', {'projectId': projectId}, (v) => _list(v, ProjectRepoView.new));

  Future<Outcome<ProjectDirListing>> listProjectDir(Map<String, Object?> input) =>
      _unary('orkestProjects', 'listProjectDir', input, (v) => ProjectDirListing(_map(v)));

  Future<Outcome<ProjectFileContent>> readProjectFile(Map<String, Object?> input) =>
      _unary('orkestProjects', 'readProjectFile', input, (v) => ProjectFileContent(_map(v)));

  Future<Outcome<ProjectGitStatus>> projectGitStatus(Map<String, Object?> input) =>
      _unary('orkestProjects', 'projectGitStatus', input, (v) => ProjectGitStatus(_map(v)));

  Future<Outcome<ProjectFileDiffView>> projectFileDiff(Map<String, Object?> input) =>
      _unary('orkestProjects', 'projectFileDiff', input, (v) => ProjectFileDiffView(_map(v)));

  // ---- 可选插件：产物（FR-007） ----

  /// 可选插件的调用：没装（404）或未就绪（`{ok: false, code: not_ready}`）抛 [PluginUnavailable]——不当作 Core 门控、
  /// 不进只读；其余失败照常归类。
  Future<T> _plugin<T>(String service, String method, Object? input, T Function(Object?) wrap) async {
    final args = _args(service, method, input);
    final Object? value;
    try {
      value = await _channel.call('$service/$method', args);
    } on Object catch (e) {
      final f = classifyFailure(e);
      if (f is MethodMissing) throw PluginUnavailable(service, '插件没有安装');
      throw f;
    }
    if (value is Map && value['ok'] == false) {
      if (value['code'] == 'not_ready') throw PluginUnavailable(service, '${value['message'] ?? '插件未就绪'}');
      _decode(service, method, value, contract: 'Rejection');
      throw GatewayError('${value['code']}', '${value['message']}');
    }
    return wrap(_decode(service, method, value));
  }

  Future<ArtifactListView> artifactsList(String taskId) => _plugin('orkestArtifacts', 'list', {'taskId': taskId}, (v) => ArtifactListView(_map(v)));

  /// 文本正文截断 2 MiB（`truncated`）；读不出时 status 给原因、不带内容。
  Future<RevisionContentView> artifactRevision(String taskId, String ref) =>
      _plugin('orkestArtifacts', 'revision', {'taskId': taskId, 'ref': ref}, (v) => RevisionContentView(_map(v)));

  /// 下载：校验后的字节（base64），上限 8 MiB（超过 status = too_large）。
  Future<RevisionDownloadView> artifactDownload(String taskId, String ref) =>
      _plugin('orkestArtifacts', 'download', {'taskId': taskId, 'ref': ref}, (v) => RevisionDownloadView(_map(v)));
}
