// 工作模式挂载 Orkest 的非界面部分（F044 T057）：dsh-go 的连接 → Orkest 的当前 Host，以及生产用服务的异步准备。
// 界面部分（判定挂不挂、外屏闸、根导航器）在 mount/orkest_mode.dart。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../state/connection_state.dart';
import '../../state/hosts_state.dart' show HostKind, HostRef, activeHostProvider;
import '../background/watch_platform.dart';
import '../security/cache.dart';
import '../state/host_registry.dart';
import '../state/hosts.dart';
import 'platform.dart';
import 'services.dart';

/// 内置契约快照（`atelier/tool/sync_contract.sh` 同步）。
const orkestSchemaAsset = 'assets/orkest/contract/schema.json';

/// dsh-go 的连接 → Orkest 的当前 Host。本机与未连接为 null。
(HostProfile, HostClient)? orkestHostOf(HostConnection? c) {
  if (c == null || c.isLocal || c.kind == HostKind.local) return null;
  final id = '${c.kind.name}:${c.hostId ?? c.name ?? c.label}';
  return (HostProfile(hostId: id, name: c.name ?? c.label), HostClient(c.client, route: c.kind.name, description: c.label));
}

/// dsh-go 正在连、还没给出连接的远程 Host（冷启动恢复上次的主机、换主机）；已连上、本机或连接出错时为 null。
final dshConnectingHostProvider = Provider<HostRef?>((ref) {
  final c = ref.watch(activeConnectionProvider);
  if (c.value != null || !c.isLoading || c.hasError) return null;
  final host = ref.watch(activeHostProvider);
  return host.isLocal ? null : host;
});

/// Orkest 跟随的 Host：dsh-go 已连上的远程 Host；或它正在连的那台，此时还没有连接（[HostClient] 为 null）。
///
/// Orkest BUG-20261203004：以前只认已连上的，冷启动恢复连接的几秒里工作模式先建原版 dsh-go 首页，首页在连接到来的同一刻
/// 发出约 1.1 MB 的读取（会话列表、插件清单、设置……），Orkest 的探测排在它们后面，慢链路上被压 7–10 s。
/// 正在连的这台的编号与连上后（[orkestHostOf]）相同，槽不重开。
final orkestTargetProvider = Provider<(HostProfile, HostClient?)?>((ref) {
  final connected = orkestHostOf(ref.watch(activeConnectionProvider).value);
  if (connected != null) return connected;
  final pending = ref.watch(dshConnectingHostProvider);
  if (pending == null) return null;
  final name = pending.name ?? ref.watch(hostNameProvider(pending)) ?? pending.id;
  return (HostProfile(hostId: '${pending.kind.name}:${pending.id}', name: name), null);
});

/// dsh-go 当前连着（或正在连）的 Host，随 [orkestTargetProvider] 更新。
final orkestHostsProvider = Provider<OrkestHosts>((ref) {
  final hosts = OrkestHosts();
  void sync((HostProfile, HostClient?)? t) => hosts.update(t?.$1, t?.$2);

  ref.listen(orkestTargetProvider, (_, next) => sync(next), fireImmediately: true);
  ref.onDispose(hosts.dispose);
  return hosts;
});

/// 生产用的 Orkest 服务（读契约资源、应用目录、网络状态等异步准备）。测试直接覆盖 [servicesProvider]。
final orkestServicesBootProvider = FutureProvider<AppServices>((ref) async {
  final listCache = await ref.watch(orkestListCacheProvider.future);
  final schema = await rootBundle.loadString(orkestSchemaAsset);
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}/atelier');
  final network = await ConnectivityNetwork.start();
  final export = await getExternalStorageDirectory();
  final services = AppServices.production(
    schemaJson: schema,
    dataDir: dir,
    listCache: listCache,
    network: network,
    hosts: ref.watch(orkestHostsProvider),
    exportDir: export == null ? null : Directory('${export.path}/atelier'),
    downloads: const SystemDownloads(),
    watch: MethodChannelWatchPlatform(),
  );
  ref.onDispose(() => unawaited(services.registry.closeAll()));
  return services;
});
