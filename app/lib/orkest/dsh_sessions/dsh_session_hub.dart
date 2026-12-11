// dsh 会话列表（F044 T034，spec FR-016 / IR-004 / Q-029，design §2「dsh 会话」规则 1–5）：每个 Host 槽一份，会话面、
// 搜索与外屏（`DshCardModel`）共用同一份订阅。
//
// 只在有人可见时订阅（[DshSessionHub.show] 的租约：会话面挂着、外屏可见、对话页开着），最后一份租约释放即取消并清空：
// - `session/list`：目录（含已归档与子代理会话）；启动、每个新连接、`session/control` 里出现未知会话、会话增删事件时重读；
// - `session/control`：基线 + 增量（标题、`sessionListMetadata` 等投影）；
// - `workspace/follow`：工作区归属（F046 专用工作区判定）、归档与置顶集合；
// - `$events` 的会话状态 / 活动事件：运行中与最近活动时刻。
// 这些读取都不激活会话。拼成 web 同形的 `SessionListState` / `WorkspaceSnapshot` JSON，交给 [MemberGate] 与 web 移植的
// 纯函数；目录每次变化后经 [MemberGate.listChanged]（300 ms 合并、代次）重取成员清单。不落盘（NFR-004）。
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../security/action_policy.dart';
import '../state/dsh_source.dart';
import '../state/host_registry.dart';
import '../web_models/native_model.dart';
import 'dsh_conversation.dart';
import 'gated_client.dart';
import 'member_gate.dart';

final _hubs = Expando<DshSessionHub>('dshSessionHub');

/// 首个目录读回之前，重判最多等这么久。
const listWait = Duration(seconds: 10);

class DshSessionHub extends ChangeNotifier {
  DshSessionHub._(this.slot, {GateTimer? timer}) {
    gate = MemberGate(fetch: _fetchMembers, currentIds: () => _order, timer: timer);
    gated = GatedDsh(gate, slot);
    gate.addListener(_onGate);
  }

  /// 该槽的会话模块（每槽一份）。
  static DshSessionHub of(HostSlot slot) => _hubs[slot] ??= DshSessionHub._(slot);

  /// 测试用：给槽装一份带替身定时器的会话模块。
  @visibleForTesting
  static DshSessionHub install(HostSlot slot, {GateTimer? timer}) => _hubs[slot] = DshSessionHub._(slot, timer: timer);

  final HostSlot slot;
  late final MemberGate gate;
  late final GatedDsh gated;

  int _leases = 0;
  bool _running = false;
  DshClient? _client;
  MuxGeneration? _clientGeneration;
  int _clientEpoch = 0;
  final List<StreamSubscription<Object?>> _subs = [];

  // ---- 目录 ----
  List<String> _order = const [];
  Map<String, SessionSummary> _summaries = const {};
  final Map<String, SessionProjections> _control = {};
  final Map<String, bool> _runningOverride = {};
  final Map<String, int> _activity = {};
  bool _listLoaded = false;
  bool _present = true;
  Future<void>? _listing;
  bool _listAgain = false;
  Completer<void> _listReady = Completer<void>();

  // ---- 工作区 ----
  List<Workspace>? _workspaces;
  List<String> _archived = const [];
  List<String> _pinned = const [];

  // ---- 创建时间（只对通过判定的会话取，#41 ③） ----
  final Map<String, num> _created = {};
  final Set<String> _createdAsked = {};

  Map<String, Object?>? _listJson;
  Map<String, Object?>? _workspaceJson;

  bool get running => _running;
  bool get present => _present;
  bool get listLoaded => _listLoaded;
  bool get liveDirectoryReady {
    final client = slot.dshClient;
    return _listLoaded &&
        _workspaces != null &&
        client != null &&
        identical(client, _client) &&
        _clientGeneration != null &&
        identical(client.mux.generation, _clientGeneration);
  }
  Map<String, Object?>? get listJson => _listJson;
  Map<String, Object?>? get workspaceJson => _workspaceJson;
  Map<String, num> get createdAt => _created;
  String? get profileDir => gate.facts.profileDir;
  Set<String> get archivedIds => _archived.toSet();

  /// 会话摘要（只给通过判定的会话用；调用方先 [MemberGate.openable]）。
  SessionSummary? summaryOf(String id) => _summaries[id];
  SessionProjections? controlOf(String id) => _control[id];

  // ---------------------------------------------------------------- 租约

  /// 可见期间持有；返回释放函数。
  void Function() show() {
    if (_leases++ == 0) _start();
    var done = false;
    return () {
      if (done) return;
      done = true;
      if (--_leases == 0) _stop();
    };
  }

  void _start() {
    _running = true;
    slot.state.addListener(_onSlot);
    _onSlot();
  }

  void _stop() {
    _running = false;
    slot.state.removeListener(_onSlot);
    _detach();
    _order = const [];
    _summaries = const {};
    _control.clear();
    _runningOverride.clear();
    _activity.clear();
    _listLoaded = false;
    _present = true;
    _listAgain = false;
    _listing = null;
    if (!_listReady.isCompleted) _listReady.complete();
    _listReady = Completer<void>();
    _workspaces = null;
    _archived = const [];
    _pinned = const [];
    _created.clear();
    _createdAsked.clear();
    _listJson = null;
    _workspaceJson = null;
    gate.reset();
    notifyListeners();
  }

  void _detach() {
    _clientEpoch++;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _client = null;
    _clientGeneration = null;
  }

  void _onSlot() {
    if (!_running) return;
    final client = slot.dshClient;
    final generation = client?.mux.generation;
    // Keep the UI's subscriptions through a Core state change on the same transport.
    if (client != null && generation != null && (!identical(client, _client) || !identical(generation, _clientGeneration))) {
      _detach();
      _client = client;
      _clientGeneration = generation;
      _listing = null;
      _listAgain = false;
      _listLoaded = false;
      _control.clear();
      _runningOverride.clear();
      _activity.clear();
      _workspaces = null;
      if (!_listReady.isCompleted) _listReady.complete();
      _listReady = Completer<void>();
      gate.reset();
      _subs
        ..add(client.watchSessionControl().listen(_onControl, onError: (Object _) {}))
        ..add(client.watchWorkspaces().listen(_onWorkspace, onError: (Object _) {}))
        ..add(client.hostEvents.listen(_onHostEvent, onError: (Object _) {}));
      _refreshList();
    }
    final facts = slot.coreFacts;
    gate.facts = facts == null ? const CoreFactsView.unknown() : CoreFactsView.known(facts.profileDir);
    _publish();
  }

  // ---------------------------------------------------------------- 目录

  void _refreshList() {
    if (_listing != null) {
      _listAgain = true;
      return;
    }
    late final Future<void> listing;
    listing = _readList().whenComplete(() {
      if (!identical(_listing, listing)) return;
      _listing = null;
      if (_listAgain && _running) {
        _listAgain = false;
        _refreshList();
      }
    });
    _listing = listing;
  }

  Future<void> _readList() async {
    final client = _client;
    if (client == null) return;
    final epoch = _clientEpoch;
    try {
      final items = await client.listSessions();
      if (!_running || epoch != _clientEpoch) return;
      _order = [for (final s in items) s.sessionId];
      _summaries = {for (final s in items) s.sessionId: s};
      _listLoaded = true;
      _present = true;
      _publish();
      gate.listChanged();
    } on Object {
      // 目录从未读到（Host 没有会话服务 / 拒绝）：按「dsh 会话服务未就绪」写明，一个都不列。
      if (_running && epoch == _clientEpoch && !_listLoaded) {
        _present = false;
        _publish();
      }
    } finally {
      if (epoch == _clientEpoch && !_listReady.isCompleted) _listReady.complete();
    }
  }

  void _onControl(SessionControlUpdate u) {
    switch (u) {
      case SessionControlBaseline(:final projections):
        _control
          ..clear()
          ..addAll(projections);
        if (projections.keys.any((id) => !_summaries.containsKey(id))) _refreshList();
      case SessionControlProjection(:final sessionId, :final key, :final value, :final seq):
        _control[sessionId] = (_control[sessionId] ?? SessionProjections.empty).withValue(key, value, seq);
        // 新会话先在这里露面（T002 S2）：重读目录，再由成员判定按代次 + 300 ms 合并重取清单。
        if (!_summaries.containsKey(sessionId)) _refreshList();
    }
    _publish();
  }

  void _onHostEvent(HostEvent e) {
    switch (e) {
      case SessionStatusEvent(:final sessionId, :final running):
        _runningOverride[sessionId] = running;
        _publish();
      case SessionActivityEvent(:final sessionId, :final updatedAt):
        _activity[sessionId] = updatedAt.millisecondsSinceEpoch;
        _publish();
      case SessionAddedEvent() || SessionRemovedEvent():
        _refreshList();
      default:
        break;
    }
  }

  void _onWorkspace(WorkspaceUpdate u) {
    final replace = workspaceReplaceFrame(u);
    switch (replace ?? u) {
      case WorkspaceBaseline(:final workspaces, :final archivedSessionIds, :final pinnedSessionIds):
        _workspaces = [...workspaces];
        _archived = archivedSessionIds;
        _pinned = pinnedSessionIds;
      case WorkspaceUpsert(:final workspace):
        final ws = [...?_workspaces];
        final i = ws.indexWhere((w) => w.workspaceId == workspace.workspaceId);
        if (i < 0) {
          ws.add(workspace);
        } else {
          ws[i] = workspace;
        }
        if (_workspaces != null) _workspaces = ws;
      case WorkspaceRemoved(:final workspaceId):
        _workspaces?.removeWhere((w) => w.workspaceId == workspaceId);
      case WorkspaceOrder(:final workspaceIds):
        final ws = _workspaces;
        if (ws != null) {
          final byId = {for (final w in ws) w.workspaceId: w};
          _workspaces = [for (final id in workspaceIds) ?byId[id], ...ws.where((w) => !workspaceIds.contains(w.workspaceId))];
        }
      case WorkspaceArchivedUpdate(:final archivedSessionIds):
        _archived = archivedSessionIds;
      case WorkspacePinnedUpdate(:final pinnedSessionIds):
        _pinned = pinnedSessionIds;
      case UnknownWorkspaceUpdate():
        return;
    }
    _publish();
  }

  // ---------------------------------------------------------------- JSON（web 同形）

  static String? _basename(String? cwd) {
    if (cwd == null || cwd.isEmpty) return null;
    final parts = cwd.replaceFirst(RegExp(r'[\\/]+$'), '').split(RegExp(r'[\\/]'));
    final last = parts.last;
    return last.isEmpty ? null : last;
  }

  /// 标题：`session/control` 的最新标题 → 目录里的标题提示；显示名照上游 `displayTitleOf`：标题 → 工作目录末段 → id。
  String? titleOf(String id) => _control[id]?.title ?? _summaries[id]?.title;

  String displayTitleOf(String id) => titleOf(id) ?? _basename(_summaries[id]?.cwd) ?? id;

  bool runningOf(String id) => _runningOverride[id] ?? _summaries[id]?.running ?? false;

  int updatedAtOf(String id) => _activity[id] ?? _summaries[id]?.updatedAt.millisecondsSinceEpoch ?? 0;

  bool _blankOf(String id) {
    final s = _summaries[id];
    if (s == null) return false;
    return s.blank && _control[id]?.blank != false && _runningOverride[id] != true;
  }

  void _publish() {
    _listJson = _listLoaded
        ? {
            'ids': _order,
            'byId': {
              for (final id in _order)
                id: {
                  'id': id,
                  'displayTitle': displayTitleOf(id),
                  'cwd': ?_summaries[id]!.cwd,
                  'origin': ?(_summaries[id]!.origin == 'subagent' ? 'subagent' : null),
                  'running': runningOf(id),
                  'blank': _blankOf(id),
                  'updatedAt': updatedAtOf(id),
                },
            },
            'phase': 'ready',
          }
        : null;
    final ws = _workspaces;
    _workspaceJson = ws == null
        ? null
        : {
            'items': [
              for (final w in ws) {'workspaceId': w.workspaceId, 'path': w.path, 'sessionIds': w.sessionIds, 'updatedAt': w.updatedAt?.toIso8601String() ?? ''},
            ],
            'archivedSessionIds': _archived,
            'pinnedSessionIds': _pinned,
          };
    gate.list = _listJson;
    gate.workspaces = _workspaceJson;
    _askCreated();
    notifyListeners();
  }

  void _onGate() {
    _askCreated();
    notifyListeners();
  }

  /// 通过判定、还没问过的会话：取创建时间（排序用）。
  void _askCreated() {
    if (!_running || gate.effective is! MemberIdsReady) return;
    final want = [for (final id in gate.filter(_order)) if (!_createdAsked.contains(id)) id];
    if (want.isEmpty) return;
    _createdAsked.addAll(want);
    unawaited(gated.nativeCreatedAt(want).then((m) {
      if (!_running) return;
      for (final e in m.entries) {
        final v = e.value;
        if (v != null) _created[e.key] = v;
      }
      notifyListeners();
    }, onError: (Object _) {
      _createdAsked.removeAll(want);
    }));
  }

  Future<List<String>> _fetchMembers() async {
    final out = await slot.call((api) => api.memberSessionIds());
    return switch (out) {
      Ok(:final value) => value,
      Rejected(:final rejection) => throw MemberFetchFailed(rejection.message),
    };
  }

  // ---------------------------------------------------------------- 重判与动作

  /// 打开前 / 外屏发送前：等首个目录（至多 [listWait]），再用最新清单重判（调用方持有租约）。null = 通过。
  Future<String?> recheck(String sessionId) async {
    if (!_listLoaded) {
      await _listReady.future.timeout(listWait, onTimeout: () {});
    }
    if (!_present) return NativeCopy.servicesMissing;
    if (!_listLoaded) return NativeCopy.filterLoading;
    await gate.recheck(sessionId);
    return gate.refusal(sessionId);
  }

  /// 会话面用的来源视图（`dshSessionSourceFor` 的实现）。
  DshSessionSource source() => _HubSource(this);
}

class _HubSource implements DshSessionSource {
  _HubSource(this.hub) : _actions = _HubActions(hub);
  final DshSessionHub hub;
  final _HubActions _actions;
  final List<void Function()> _leases = [];

  @override
  void addListener(VoidCallback listener) => hub.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => hub.removeListener(listener);
  @override
  bool get present => hub.present;
  @override
  bool get liveDirectoryReady => hub.liveDirectoryReady;
  @override
  Map<String, Object?>? get list => hub.listJson;
  @override
  Map<String, Object?>? get workspaces => hub.workspaceJson;
  @override
  MemberIds get member => hub.gate.effective;
  @override
  Map<String, num>? get nativeCreatedAt => hub.createdAt;
  @override
  String? get profileDir => hub.profileDir;
  @override
  DshSessionActions? get actions => hub.present ? _actions : null;

  @override
  void Function() show() {
    final release = hub.show();
    _leases.add(release);
    return () {
      _leases.remove(release);
      release();
    };
  }

  @override
  Future<String?> recheck(String sessionId) async {
    final release = hub.show();
    try {
      return await hub.recheck(sessionId);
    } finally {
      release();
    }
  }

  @override
  DshConversationModel conversation(String sessionId, ActionPolicy policy) => DshConversation(hub, policy, sessionId);

  @override
  void dispose() {
    for (final r in [..._leases]) {
      r();
    }
    _leases.clear();
  }
}

/// 行菜单的三个 dsh 写：每个先过成员判定（GatedDsh），再调工作区接口（spec FR-018）。
class _HubActions implements DshSessionActions {
  _HubActions(this.hub);
  final DshSessionHub hub;

  Future<RowReply> _run(Future<Object?> Function() call) async {
    try {
      await call();
      return const RowOk();
    } on DshNotOpenable catch (e) {
      return RowRefused('not_openable', e.reason);
    } on DshRemoteException catch (e) {
      if (e.code == 'workspace/session-active') return RowRefused(sessionActiveCode, e.message);
      return RowRefused(e.code, e.message);
    }
  }

  @override
  Future<RowReply> pin(String sessionId, {required bool pinned}) => _run(() => hub.gated.pin(sessionId, pinned: pinned));

  @override
  Future<RowReply> archive(String sessionId, {bool stopActivity = false}) => _run(() => hub.gated.archive(sessionId, stopActivity: stopActivity));

  @override
  Future<RowReply> unarchive(String sessionId) => _run(() => hub.gated.unarchive(sessionId));
}
