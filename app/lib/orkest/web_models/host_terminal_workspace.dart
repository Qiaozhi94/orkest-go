// 移植自 Orkest `packages/core-ui/src/client/host-terminal-workspace.ts`（Orkest commit 50607004；F046 T007 FR-006，F044 T046）。
//
// 主机终端专用工作区（`<profileDir>/orkest/host-terminal`）的路径规则与「是否专用工作区会话」判定：会话面列表与搜索共用。
// 必须与 test/orkest/fixtures/web/host-terminal-workspace.json 同步（lockstep）。

/// 专用工作区在 profile 目录下的相对路径段。
const hostTerminalSegments = ['orkest', 'host-terminal'];

final _trailingSlashes = RegExp(r'/+$');

String _trimSlash(String p) => p.replaceFirst(_trailingSlashes, '');

/// `<profileDir>/orkest/host-terminal`；`profileDir` 末尾的 `/` 不重复。
String hostTerminalPathOf(String profileDir) => [_trimSlash(profileDir), ...hostTerminalSegments].join('/');

/// 该会话是否属于专用工作区：所在工作区（[workspaces] = `WorkspaceSnapshot` JSON 的 `items[].sessionIds`）的 `path` 等于
/// [hostTerminalPathOf]；工作区快照里查不到归属（如已归档）或快照未到（null）时按会话摘要（[sessions] = `SessionListState`
/// JSON 的 `byId`）的 `cwd` 判。路径比较去掉末尾 `/`，其余逐字相等。[profileDir] 为 null（Core 没报）时恒为 false。
bool isHostTerminalSession(String sessionId, Map<String, Object?>? workspaces, Map<String, Object?>? sessions, String? profileDir) {
  if (profileDir == null) return false;
  final path = hostTerminalPathOf(profileDir);
  if (workspaces != null) {
    for (final w in (workspaces['items'] as List).cast<Map<String, Object?>>()) {
      if ((w['sessionIds'] as List).contains(sessionId)) return _trimSlash(w['path'] as String) == path;
    }
  }
  final byId = sessions?['byId'] as Map<String, Object?>?;
  final cwd = (byId?[sessionId] as Map<String, Object?>?)?['cwd'] as String?;
  return cwd != null && _trimSlash(cwd) == path;
}
