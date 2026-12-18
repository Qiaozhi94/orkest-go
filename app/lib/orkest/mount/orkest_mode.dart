// 工作模式挂载 Orkest（F044 T057，spec FR-001、Q-032；design §2「挂载」）。
//
// dsh-go 当前连着的 Host（`activeConnectionProvider`，本机除外）经 dsh-remote 读得到 Orkest 的 `coreFacts` 时，工作模式的
// 主界面换成 Orkest 的导航（[OrkestWorkHome]）；只有 dsh 的 Host、本机、还没连上过的 Host 都是原版 dsh-go（[fallback]）。
// 伙伴、酒馆不变（它们是盖在工作模式之上的整页）。模式切换、远程主机、App 设置用 dsh-go 自己的入口（[OrkestShellHooks]）。
//
// 连接归 dsh-go：这里只把它的 `HostConnection` 推进 [OrkestHosts]，Orkest 的槽借用其中的 `DshClient`、不关闭它。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pets/pet_overlay_bridge.dart' show petOverlayBridgeProvider;
import '../../ui/modes/mode_switch.dart' show ModeKey;
import '../../ui/remote/remote_screen.dart';
import '../../ui/settings/settings_extension.dart';
import '../../ui/settings/settings_screen.dart';
import '../../ui/settings/settings_widgets.dart';
import '../../ui/theme/app_icons.dart';
import '../app/boot.dart';
import '../app/links.dart';
import '../app/services.dart';
import '../app/work_surface.dart';
import '../background/watch_controller.dart';
import '../features.dart';
import '../state/current_host.dart';
import '../state/host_registry.dart';
import '../ui/glance/cover_gate.dart';
import '../ui/pages/settings_page.dart';
import '../ui/shell/home_shell.dart' as atelier;
import '../ui/shell/shell_hooks.dart';
import '../ui/widgets/conn_banner.dart';

export '../app/boot.dart';

/// 工作模式的主界面：当前 Host 有 Orkest 时是 Orkest 的导航，否则是 [fallback]（原版 dsh-go）。
class OrkestWorkHome extends ConsumerWidget {
  const OrkestWorkHome({super.key, required this.fallback});
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keep petOverlayBridgeProvider alive across Orkest <-> dsh-go surface switches so
    // petSignalsProvider flushes on connection events rather than mid-build on remount.
    ref.listen<void>(petOverlayBridgeProvider, (_, _) {});
    if (!OrkestFeatures.orkestAdditions) return fallback;
    if (ref.watch(orkestWorkSurfaceProvider) != WorkSurface.orkest) return fallback;
    if (ref.watch(orkestTargetProvider) == null) return fallback;
    // 生产：等服务准备好；测试覆盖了 servicesProvider 时 boot 不会被读到。
    final ready = ref.watch(_servicesReadyProvider);
    if (!ready) return fallback;
    final current = ref.watch(currentHostProvider);
    return ListenableBuilder(
      listenable: current,
      builder: (context, _) {
        final slot = current.slot;
        if (slot == null || !current.hasOrkest) return fallback;
        return OrkestMounted(key: ValueKey(slot.profile.hostId), slot: slot);
      },
    );
  }
}

/// [servicesProvider] 能读到了：被覆盖（测试）或生产 boot 已完成。
final _servicesReadyProvider = Provider<bool>((ref) {
  try {
    ref.watch(servicesProvider);
    return true;
  } on Object {
    return false;
  }
});

/// 挂载好的 Orkest 主壳：外屏闸 + Orkest 的根导航器 + 主壳（导航与五个面）。
class OrkestMounted extends ConsumerStatefulWidget {
  const OrkestMounted({super.key, required this.slot, this.shellHooks = true});
  final HostSlot slot;

  /// 给 dsh-go 外壳入口（模式键、远程主机、App 设置）；迁入的 Orkest 测试不带 dsh-go 的界面上下文，关掉。
  final bool shellHooks;

  @override
  ConsumerState<OrkestMounted> createState() => OrkestMountedState();
}

class OrkestMountedState extends ConsumerState<OrkestMounted> with WidgetsBindingObserver {
  /// Orkest 的根导航器：外屏内容闸把外屏上推进来的主屏页面移到这里（开盖后打开，FR-019）。
  final _rootNavigator = GlobalKey<NavigatorState>(debugLabel: 'atelier-root-navigator');
  late final NavigatorObserver _coverObserver = ref.read(coverGateProvider).observer();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 守候与深链随 Orkest 挂载起就要在（守候开着时立刻重新领租约；冷启动带进来的深链先排队，主壳取走）。
    ref.read(watchProvider);
    ref.read(linkHubProvider);
    // dsh-go 外壳下 Orkest 的设置在 dsh-go 设置首页里（T063）：概览卡之下一组「Orkest」。
    SettingsExtension.leadingSection = _settingsSection;
  }

  Widget _settingsSection(BuildContext context) => SettingsSection(
        title: 'Orkest',
        children: [
          SettingsTile(
            key: const Key('atelier-settings'),
            icon: AppIcons.notifications,
            tint: SettingsHues.general,
            title: '通知、语音与安全',
            subtitle: '后台守候、语音识别、清除本机缓存、诊断',
            onTap: () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsPage(slot: widget.slot)))),
          ),
        ],
      );

  @override
  void dispose() {
    if (SettingsExtension.leadingSection == _settingsSection) SettingsExtension.leadingSection = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 没开守候时进后台即挂起 Orkest 的门面与流（NFR-006）；开着守候时保持（FR-009）。连接本身归 dsh-go。
    ref.read(watchProvider).onLifecycle(state);
  }

  void _push(Widget page) => unawaited(Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => page)));

  @override
  Widget build(BuildContext context) {
    // 导航状态与草稿在 Activity 重建后恢复（NFR-007，主壳的 RestorationMixin）：dsh-go 的 MaterialApp 不开恢复，这里自带根。
    final Widget body = RootRestorationScope(
      restorationId: 'atelier',
      // 速览档（外屏、宽高都小的分屏小窗）只显示外屏界面，主界面留在树上但不可见（FR-019，Q-024）。
      child: CoverGate(
        rootNavigator: _rootNavigator,
        child: ValueListenableBuilder(
          valueListenable: widget.slot.state,
          builder: (context, _, child) {
            if (!widget.slot.snapshotsRevoked) return child!;
            return Scaffold(body: SafeArea(child: OrkestConnBanner(slot: widget.slot)));
          },
          child: NavigatorPopHandler(
            onPopWithResult: (_) => _rootNavigator.currentState?.maybePop(),
            child: Navigator(
              key: _rootNavigator,
              // 不设这个，路由子树的恢复桶为空：主壳的 RestorationMixin 与推进来的页面都不恢复（NFR-007）。
              restorationScopeId: 'atelier-nav',
              observers: [_coverObserver],
              // 带上 settings（名字是 '/'）：可恢复的导航器要求初始路由有名字。
              onGenerateRoute: (settings) => MaterialPageRoute<void>(
                settings: settings,
                // 主壳是 dsh-go 的抽屉 + 首页（T062 / T063）：它自带更新检查与外来分享的宿主，不再另挂。
                builder: (_) => atelier.HomeShell(slot: widget.slot),
              ),
            ),
          ),
        ),
      ),
    );
    if (!widget.shellHooks) return body;
    return OrkestShellHooks(
      modeKey: const ModeKey(),
      openRemoteHosts: () => _push(const RemoteScreen()),
      openAppSettings: () => _push(const SettingsScreen()),
      child: body,
    );
  }
}
