// 连接状态机（F044 T010，spec §5 / FR-008 / UX-003 / NFR-005，design §5）：每个 Host 槽一个，是该 Host 连接的唯一真相。
//
// 七态：connecting / live(path) / snapshot / offline / core_unready(reason) / repair_needed(reason) / read_only(reason)，
// 外加 no_atelier（T057：dsh-go 连着的 Host 没有 Orkest 门面——工作模式不挂 Orkest 导航，Q-032）。
// 本文件只放纯逻辑（状态、失败 → 状态、退避），副作用（探测、重开流）在 host_registry.dart。
// 2026-11-29 改版：连接与选路归 dsh-go 的 dsh-remote（中继 / P2P），本层只判 Orkest 门面是否可用；原选路与配对状态已删。
import 'dart:math';

import '../api/remote_channel.dart';

sealed class ConnState {
  const ConnState();

  /// 写操作只在 live 时可发（其余各态写按钮置灰并写原因，design §2「行菜单」、§7）。
  bool get writable => false;

  /// 读流在这些状态下保留最后一次解码成功的快照（不清空）。
  bool get keepsSnapshot => true;
}

final class Connecting extends ConnState {
  const Connecting();
}

/// 已连上：经哪条路径（诊断页显示；dsh-remote 的选路结果，如 `relay` / `p2p` / `lan`）。
final class Live extends ConnState {
  const Live(this.pathType, {this.description = ''});
  final String pathType;
  final String description;
  @override
  bool get writable => true;
}

/// 断了（或连不上）：保留快照、写置灰，退避重连。
final class Snapshot extends ConnState {
  const Snapshot(this.reason);

  /// dsh-go 还没给这台 Host 连接（冷启动、正在登录 / 选路）：横幅单独说明，不说「断开」。
  static const notConnected = 'dsh-go 还没连上这台 Host';
  final String reason;
}

/// dsh-go 当前连着的 Host 没有 Orkest 门面（没装 Orkest，或旧 Host）：工作模式不挂 Orkest 导航（Q-032），不自动重试；
/// 换 Host 或「重新检查」时再探测。
final class NoOrkest extends ConnState {
  const NoOrkest(this.detail);
  final String detail;
  @override
  bool get keepsSnapshot => false;
}

/// 系统报告无网络：暂停重连，恢复后从首档开始。
final class Offline extends ConnState {
  const Offline();
}

/// Core 门控：`not_ready`（启动中，退避重试）/ `start_failed` / `instance_locked`（停在只读快照，不自动重试）。
final class CoreUnreadyState extends ConnState {
  const CoreUnreadyState(this.code, this.message);
  final String code;
  final String message;
  bool get retries => code == 'not_ready';
}

enum RepairKind {
  /// 中继拒绝本设备 / 令牌失效（dsh-remote 自己处理登录）：提示到 dsh-go 的「远程主机」重新登录。
  relogin,

  /// 中继证书或 Host 公钥与钉住的不符：同样到「远程主机」处理（dsh-go 不降级、不清快照以外的东西）。
  repair,
}

final class RepairNeeded extends ConnState {
  const RepairNeeded(this.kind, this.detail);
  final RepairKind kind;
  final String detail;
}

enum ReadOnlyReason {
  /// dsh 自己的 403（不带网关标记）：提示检查网关的 `Host` 改写，不清任何东西。
  hostForbidden,

  /// 返回值解码失败 / 参数字段被拒：提示升级 App（NFR-005）。
  contract,

  /// dsh-remote 白名单拒绝（Host 插件或 App 侧，IR-003）：提示 Host 插件或 App 的白名单补丁没合上，诊断页记方法名。
  whitelist,
}

final class ReadOnly extends ConnState {
  const ReadOnly(this.reason, this.detail);
  final ReadOnlyReason reason;
  final String detail;
}

/// 一次失败把状态推到哪里（design §5「拒码与网络错误分开判定」）。
ConnState stateForFailure(RemoteFailure f) => switch (f) {
      HostUnauthorized() => RepairNeeded(RepairKind.relogin, f.detail),
      DeviceDenied() => RepairNeeded(RepairKind.repair, f.detail),
      HostForbidden() => ReadOnly(ReadOnlyReason.hostForbidden, f.detail),
      WhitelistRejected(:final endpoint) => ReadOnly(ReadOnlyReason.whitelist, '白名单拒绝 $endpoint：${f.detail}'),
      ContractFailure() => ReadOnly(ReadOnlyReason.contract, f.detail),
      CoreUnready(:final code) => CoreUnreadyState(code, f.detail),
      TransportFailure() => Snapshot(f.detail),
      GatewayError() => Snapshot(f.detail),
    };

/// 这个状态要不要自动重连（退避）。
bool autoRetries(ConnState s) => switch (s) {
      Snapshot() => true,
      CoreUnreadyState(:final retries) => retries,
      _ => false,
    };

/// 退避：500 ms 起、×2、10 s 封顶、50–100% 抖动；恢复（连上或网络恢复）后从首档开始（design §5）。
class Backoff {
  Backoff({Random? random, this.initial = const Duration(milliseconds: 500), this.cap = const Duration(seconds: 10)})
      : _random = random ?? Random();
  final Random _random;
  final Duration initial;
  final Duration cap;
  int _attempt = 0;

  int get attempt => _attempt;

  Duration next() {
    final base = initial.inMilliseconds * pow(2, _attempt);
    _attempt++;
    final capped = min(base.toDouble(), cap.inMilliseconds.toDouble());
    final jittered = capped * (0.5 + _random.nextDouble() * 0.5);
    return Duration(milliseconds: jittered.round());
  }

  void reset() => _attempt = 0;
}
