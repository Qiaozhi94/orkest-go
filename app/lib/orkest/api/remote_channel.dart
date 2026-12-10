// Typert Remote 的一元调用与流（F044 T009 / T010），以及把 dsh_client 的异常归成连接状态机认识的几类（design §5）。
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import 'contract.dart';

/// 一元调用 + 流。生产实现是 [DshRemoteChannel]；测试用替身 Host 经同一接口回放。
abstract interface class RemoteChannel {
  /// `endpoint` = `<服务>/<方法>`；`args` = wire 实参（`{input: …}` / `{_input: {}}`）。返回 `result.value`。
  Future<Object?> call(String endpoint, Map<String, Object?> args);

  /// 打开一条流；每个元素是一帧的值。流在断线时以错误结束，由上层按新 generation 重开（T002 C7）。
  Stream<Object?> open(String endpoint, Map<String, Object?> args);
}

/// 经 `dsh_client`（一元 POST + `/api/remote.mux`）。
class DshRemoteChannel implements RemoteChannel {
  DshRemoteChannel(this.client);
  final DshClient client;

  @override
  Future<Object?> call(String endpoint, Map<String, Object?> args) => client.rpc.call(endpoint, args);

  @override
  Stream<Object?> open(String endpoint, Map<String, Object?> args) {
    MuxStream? stream;
    StreamSubscription<Object?>? sub;
    late final StreamController<Object?> controller;
    controller = StreamController<Object?>(
      onListen: () {
        final s = stream = client.mux.open(endpoint, args);
        sub = s.items.listen(controller.add, onError: controller.addError, onDone: controller.close);
      },
      // 取消即发 mux `cancel`：Host 侧的流随之结束（Orkest 静默失效 #25 的客户端一侧）。
      onCancel: () async {
        await sub?.cancel();
        await stream?.cancel();
      },
    );
    return controller.stream;
  }
}

/// 一次调用失败的类别（design §5 连接状态机的输入）。
sealed class RemoteFailure implements Exception {
  const RemoteFailure(this.detail);
  final String detail;

  @override
  String toString() => '$runtimeType($detail)';
}

/// dsh 401：cookie 过期或 dsh 重建了凭据 → `repair_needed(relogin)`，只清 cookie。
final class HostUnauthorized extends RemoteFailure {
  const HostUnauthorized(super.detail);
}

/// 网关拒绝本设备（403 + `X-Orkest-Gateway: device-denied`）或钉住的证书 / 指纹不符 → `repair_needed(repair)`。
final class DeviceDenied extends RemoteFailure {
  const DeviceDenied(super.detail);
}

/// dsh 自己的 403（`Host` / `Origin` 栅栏，不带网关标记）→ `read_only`，不清任何东西。
final class HostForbidden extends RemoteFailure {
  const HostForbidden(super.detail);
}

/// 返回值或参数与契约快照不符（含网关的 `gateway/arguments-invalid`）→ `read_only`（NFR-005）。
final class ContractFailure extends RemoteFailure {
  const ContractFailure(super.detail, {this.mismatch});
  final ContractMismatch? mismatch;
}

/// HTTP 404：Host 没有这个方法（旧 Host，或可选插件没装）。对核心门面归只读；对可选插件（产物）归「插件未启用」。
final class MethodMissing extends ContractFailure {
  const MethodMissing(super.detail);
}

/// 可选插件未装或未就绪（如产物插件 `orkestArtifacts`）：只影响该插件的页面，不推连接状态（FR-007「Host 未启用产物插件」）。
class PluginUnavailable implements Exception {
  const PluginUnavailable(this.namespace, this.detail);
  final String namespace;
  final String detail;
  @override
  String toString() => 'PluginUnavailable($namespace: $detail)';
}

/// 网络 / 隧道 / 超时：Host 可能只是暂时不可达 → `snapshot` 后退避。
final class TransportFailure extends RemoteFailure {
  const TransportFailure(super.detail);
}

/// Core 门控：`not_ready`（启动中）/ `start_failed` / `instance_locked` → `core_unready(reason)`，不当作断线、不清快照。
/// 一元调用以 `{ok: false, code}` 返回（OrkestApi 识别）；流打开时 Core 抛 `CoreGateError`，message 以 `[<码>]` 开头。
final class CoreUnready extends RemoteFailure {
  const CoreUnready(this.code, String detail) : super(detail);
  final String code;
}

const coreGateCodes = {'not_ready', 'start_failed', 'instance_locked'};

/// 网关层的其它错误（`gateway/*`，如 `gateway/internal`）；业务拒绝不走这里（门面返回 `{ok: false}`）。
final class GatewayError extends RemoteFailure {
  const GatewayError(this.code, String detail) : super(detail);
  final String code;
}

/// dsh 网关「没有这个服务 / 方法」的码：Host 没装 Orkest（或可选插件），经 dsh-remote 隧道时以结构化拒绝返回（不再是 HTTP 404）。
const methodMissingCodes = {'gateway/service-unavailable', 'gateway/method-unavailable', 'gateway/definition-unavailable'};

/// Host 插件或 App 侧 dsh-remote 白名单拒绝（IR-003）：方法不在白名单 → `read_only`，诊断页记方法名（design §5）。
final class WhitelistRejected extends ContractFailure {
  const WhitelistRejected(this.endpoint, String detail) : super(detail);
  final String endpoint;
}

/// 把 dsh_client / 本层抛出的异常归类；不认识的原样返回 null（调用方按 [TransportFailure] 兜底）。
RemoteFailure classifyFailure(Object error) {
  if (error is RemoteFailure) return error;
  if (error is ContractMismatch) return ContractFailure(error.toString(), mismatch: error);
  if (error is DshHttpException) {
    if (error.statusCode == 401) return HostUnauthorized(error.message);
    // 只在应急网关路径上出现（dsh-remote 不经 dsh 的 HTTP 入口）；上游 DshHttpException 不带响应头，网关标记不再区分。
    if (error.statusCode == 403) return HostForbidden(error.message);
    // 404：Host 没有这个方法（旧 Host / 插件未装）——接口对不上，按 NFR-005 进只读，而不是当断线反复重连。
    if (error.statusCode == 404) return MethodMissing('Host 没有这个方法：${error.message}');
    return TransportFailure('HTTP ${error.statusCode}: ${error.message}');
  }
  if (error is DshRemoteException) {
    if (error.code == 'gateway/arguments-invalid') return ContractFailure('${error.code}: ${error.message}');
    if (error.code == 'METHOD_NOT_ALLOWED') return WhitelistRejected('${error.details['endpoint'] ?? ''}', '${error.code}: ${error.message}');
    if (methodMissingCodes.contains(error.code)) return MethodMissing('Host 没有这个方法：${error.code}: ${error.message}');
    final gate = RegExp(r'^\[([a-z_]+)\]').firstMatch(error.message)?.group(1);
    if (gate != null && coreGateCodes.contains(gate)) return CoreUnready(gate, error.message);
    return GatewayError(error.code, error.message);
  }
  if (error is DshCarrierRefusedException) return DeviceDenied('$error');
  if (error is DshProtocolException) return ContractFailure('$error');
  return TransportFailure('$error');
}
