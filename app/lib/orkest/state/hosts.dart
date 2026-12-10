// 当前 Host 的身份（F044 T057，design §2 接缝 ①③）。
//
// 2026-11-29 改版：Host 的登录、选路与凭据都归 dsh-go 的 dsh-remote（自建中继账号 + 设备身份），本层不再保存档案、路径与秘密；
// 只用 dsh-go 连着的 Host 的稳定 id 与名字给槽、缓存分区与界面。原 `HostProfile`（路径列表、dsh 端口、能力）随配对一起删除。

/// 导航条目按 Host 能力显示（ui/navigation.dart 一处声明所需能力）。
enum HostCapability { orkestCore, dshSessions }

class HostProfile {
  const HostProfile({required this.hostId, required this.name, this.capabilities = orkestHostCapabilities});

  /// dsh-go 的 Host 标识（远程主机是 dsh-remote 的设备 id；缓存、注册表槽都按它分区）。
  final String hostId;
  final String name;
  final Set<HostCapability> capabilities;

  @override
  bool operator ==(Object other) => other is HostProfile && other.hostId == hostId && other.name == name;
  @override
  int get hashCode => Object.hash(hostId, name);
}

/// Orkest Host 的能力（门面探测通过即两项都有；dsh 会话另经成员判定）。
const orkestHostCapabilities = {HostCapability.orkestCore, HostCapability.dshSessions};
