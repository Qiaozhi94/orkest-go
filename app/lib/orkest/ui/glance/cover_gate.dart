// 外屏的内容闸（F044 FR-019、Q-024，design §6「外屏的内容闸」）：外屏档（宽、高都 < 600dp）只渲染 `ui/glance/` 里为外屏
// 设计的组件——四向翻页的首页 / 额度 / 任务 / 会话 / 新建、详情、额度详情、产物预览、停止确认。
//
// - 主界面（根导航器及其上的一切，含配对、解锁页与主壳）整体留在树上但不可见（[Offstage]）：选中项、草稿、弹层与连接都原样
//   保留，开盖即恢复。
// - 外屏有自己的导航器，只接受名字以 `glance/` 开头的页面；别的页面被推进来（通知、深链、主屏页面的 push）时不渲染：移到根
//   导航器上（开盖后就在那里，即接续目标），外屏弹出「请打开手机使用」（分屏小窗为「请放大窗口使用」）。推到根导航器或主壳
//   导航器上的页面本来就不可见，同样提示。
// - 未配对、需重新配对时外屏整屏显示同一提示页；没有切到主屏界面的入口。
// - dsh-go 的根导航器在 Orkest 之外（远程主机、App 设置等 dsh-go 页面推在它上面）：生产里 [RootCoverLayer] 包住它
//   （ATELIER PATCH 15，`lib/app.dart` 的 `MaterialApp.builder`），Orkest 挂着时外屏档把整个根导航器连同这些页面一起藏起、
//   外屏界面画在它之上；[CoverGate] 此时只向它登记 Orkest 的根导航器（T048 真机：开着「远程主机」合盖，外屏显示的是它）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/theme/app_icons.dart';
import '../../app/services.dart';
import '../../state/current_host.dart';
import '../adaptive/window_tier.dart';
import '../../state/cover_display.dart';
import 'glance_home.dart';
import 'glance_layout.dart';
import 'glance_palette.dart';

/// 外屏自己的页面名前缀。
const glanceRoutePrefix = 'glance/';

/// 外屏的页面（名字带前缀，内容闸放行）。
MaterialPageRoute<T> glanceRoute<T>(String name, WidgetBuilder builder) => MaterialPageRoute<T>(
  builder: builder,
  settings: RouteSettings(name: '$glanceRoutePrefix$name'),
);

/// 外屏可见期间，主界面那一侧的导航被挡下的次数（外屏据此弹提示）。
class CoverGateSignals extends ChangeNotifier {
  int _blocked = 0;

  /// 外屏界面正显示着。
  bool active = false;
  int get blocked => _blocked;

  /// 外屏可见时有主屏页面要打开：记一次，外屏提示「请打开手机使用」。
  void block() {
    if (!active) return;
    _blocked++;
    // 可能正处在别的导航器的构建里（声明式页面的 push）：等这一段同步过程结束再通知。
    scheduleMicrotask(notifyListeners);
  }

  /// 给一个导航器的观察者（每个导航器一个实例）。
  NavigatorObserver observer() => _MainSideObserver(this);
}

final coverGateProvider = Provider<CoverGateSignals>((ref) {
  final s = CoverGateSignals();
  ref.onDispose(s.dispose);
  return s;
});

class _MainSideObserver extends NavigatorObserver {
  _MainSideObserver(this.signals);
  final CoverGateSignals signals;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is PageRoute) signals.block();
  }
}

/// 外屏导航器上的闸：不是外屏页面的推进来即移走（MaterialPageRoute 改推到根导航器上，开盖后打开），并提示。
class _GlanceObserver extends NavigatorObserver {
  _GlanceObserver(this.rootNavigator, this.onBlocked);
  final GlobalKey<NavigatorState>? rootNavigator;
  final VoidCallback onBlocked;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final name = route.settings.name ?? '';
    if (name.startsWith(glanceRoutePrefix)) return;
    // 在 push 的同步过程之后再移走（导航器此刻还锁着）；在下一帧绘制之前完成，外屏上不会画出它。
    scheduleMicrotask(() {
      final nav = navigator;
      if (nav == null || !route.isActive) return;
      nav.removeRoute(route);
      final root = rootNavigator?.currentState;
      if (route is MaterialPageRoute && root != null) {
        root.push(MaterialPageRoute<Object?>(builder: route.builder, settings: route.settings, fullscreenDialog: route.fullscreenDialog));
      }
      onBlocked();
    });
  }
}

/// dsh-go 根导航器外面的外屏闸（ATELIER PATCH 15）：有 [CoverGate] 登记（Orkest 挂着）且是速览档时，整个根导航器不可见
/// （留在树上、不重建，开盖原样），外屏界面画在它之上。没有登记时原样（本机 / 只有 dsh 的 Host：dsh-go 原版外屏）。
class RootCoverLayer extends StatefulWidget {
  const RootCoverLayer({super.key, required this.child});
  final Widget child;

  @override
  State<RootCoverLayer> createState() => _RootCoverLayerState();
}

class _RootCoverLayerState extends State<RootCoverLayer> {
  /// 登记着的 [CoverGate]（换 Host 时新的先登记、旧的后注销）与各自的 Orkest 根导航器；取最后一个。
  final _owners = <Object, GlobalKey<NavigatorState>?>{};

  void _register(Object owner, GlobalKey<NavigatorState>? nav) => _changeAfterBuild(() => _owners[owner] = nav);

  void _unregister(Object owner) => _changeAfterBuild(() => _owners.remove(owner));

  // 登记发生在子树构建 / 卸载期间，不能当场重建祖先：等这一帧结束。
  void _changeAfterBuild(VoidCallback change) {
    change();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final glance = _owners.isNotEmpty && tierOf(MediaQuery.sizeOf(context)) == WindowTier.glance;
    return _RootCoverScope(
      state: this,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: glance,
            child: TickerMode(enabled: !glance, child: widget.child),
          ),
          if (glance) GlanceRoot(key: const Key('glance-over-root'), rootNavigator: _owners.values.last),
        ],
      ),
    );
  }
}

class _RootCoverScope extends InheritedWidget {
  const _RootCoverScope({required this.state, required super.child});
  final _RootCoverLayerState state;

  @override
  bool updateShouldNotify(_RootCoverScope old) => !identical(old.state, state);
}

/// Orkest 挂载处的外屏闸：速览档时主界面不可见、显示外屏界面。树的形状在两档之间不变（主界面不重建）。
/// 上面有 [RootCoverLayer] 时只向它登记，外屏界面由它画（这样 dsh-go 根导航器上的页面也盖不住外屏）。
class CoverGate extends StatefulWidget {
  const CoverGate({super.key, required this.child, this.rootNavigator});
  final Widget child;
  final GlobalKey<NavigatorState>? rootNavigator;

  @override
  State<CoverGate> createState() => _CoverGateState();
}

class _CoverGateState extends State<CoverGate> {
  _RootCoverLayerState? _root;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final root = context.getInheritedWidgetOfExactType<_RootCoverScope>()?.state;
    if (identical(root, _root)) return;
    _root?._unregister(this);
    _root = root?.._register(this, widget.rootNavigator);
  }

  @override
  void dispose() {
    _root?._unregister(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glance = tierOf(MediaQuery.sizeOf(context)) == WindowTier.glance;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: glance,
          child: TickerMode(enabled: !glance, child: widget.child),
        ),
        if (glance && _root == null) GlanceRoot(rootNavigator: widget.rootNavigator),
      ],
    );
  }
}

/// 外屏界面的根（`Key('glance')`）：自己的导航器 + 提示条。
class GlanceRoot extends ConsumerStatefulWidget {
  const GlanceRoot({super.key, this.rootNavigator});
  final GlobalKey<NavigatorState>? rootNavigator;

  @override
  ConsumerState<GlanceRoot> createState() => _GlanceRootState();
}

class _GlanceRootState extends ConsumerState<GlanceRoot> with WidgetsBindingObserver {
  final _navKey = GlobalKey<NavigatorState>(debugLabel: 'glance-navigator');
  late final _GlanceObserver _observer = _GlanceObserver(widget.rootNavigator, _showHint);
  late final CoverGateSignals _signals;
  Timer? _hintTimer;
  bool _hint = false;

  @override
  void initState() {
    super.initState();
    _signals = ref.read(coverGateProvider)
      ..active = true
      ..addListener(_showHint);
    WidgetsBinding.instance.addObserver(this);
  }

  /// 系统返回交给外屏自己的导航器（根导航器在外屏上不可见）：详情退回、非首页回首页（PopScope）；外屏首页不拦，交给系统。
  @override
  Future<bool> didPopRoute() async {
    final nav = _navKey.currentState;
    if (nav == null) return false;
    return nav.maybePop();
  }

  void _showHint() {
    if (!mounted) return;
    setState(() => _hint = true);
    _hintTimer?.cancel();
    _hintTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _hint = false);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _signals
      ..active = false
      ..removeListener(_showHint);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = ref.watch(servicesProvider);
    final probe = services.cover;
    final current = ref.watch(currentHostProvider);
    final safe = glanceGeometryOfContext(context).safeRect;
    return Material(
      key: const Key('glance'),
      color: CoverPalette.of(context).bg,
      child: ListenableBuilder(
        listenable: Listenable.merge([?probe, current]),
        builder: (context, _) => Stack(
          children: [
            Positioned.fill(
              child: GlanceHintScope(
                hint: coverHintOf(probe),
                showHint: _showHint,
                // App 根的 HeroController 属于根导航器，外屏导航器不共用。
                child: HeroControllerScope.none(
                  child: current.snapshotsRevoked ? const GlanceNotice() : Navigator(
                    key: _navKey,
                    observers: [_observer],
                    initialRoute: '${glanceRoutePrefix}home',
                    onGenerateRoute: (settings) => glanceRoute<void>('home', (_) => const _GlanceSwitch()),
                  ),
                ),
              ),
            ),
            if (_hint && safe.width > 24 && safe.height > 16)
              Positioned(
                left: safe.left + 12,
                width: safe.width - 24,
                top: safe.top + 8,
                child: IgnorePointer(
                  child: Material(
                    key: const Key('glance-hint'),
                    elevation: 3,
                    borderRadius: BorderRadius.circular(12),
                    color: Theme.of(context).colorScheme.inverseSurface,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Text(coverHintOf(probe), style: TextStyle(color: Theme.of(context).colorScheme.onInverseSurface)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 外屏组件取提示文案与弹提示的入口。
class GlanceHintScope extends InheritedWidget {
  const GlanceHintScope({super.key, required this.hint, required this.showHint, required super.child});
  final String hint;
  final VoidCallback showHint;

  static GlanceHintScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GlanceHintScope>();

  /// 点到没为外屏设计的入口：只提示，不跳转。
  static void hintOf(BuildContext context) => maybeOf(context)?.showHint();

  @override
  bool updateShouldNotify(GlanceHintScope old) => old.hint != hint;
}

/// 外屏首页：未配对 / 需重新配对 → 提示页；槽还没打开 → 读取中；否则四向翻页的外屏。
class _GlanceSwitch extends ConsumerWidget {
  const _GlanceSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final services = ref.watch(servicesProvider);
    final current = ref.watch(currentHostProvider);
    return ListenableBuilder(
      listenable: Listenable.merge([services.hosts, current]),
      builder: (context, _) {
        final profile = services.hosts.current;
        if (profile == null || current.needsPairing) return const GlanceNotice();
        final slot = current.slot;
        if (slot == null) return const GlanceFrame(child: Center(child: CircularProgressIndicator()));
        return GlanceHome(key: ValueKey('glance-home:${slot.profile.hostId}'), current: current, services: services);
      },
    );
  }
}

/// 整屏提示「请打开手机使用」（小窗「请放大窗口使用」）：配对、解锁等未为外屏设计的页面。
class GlanceNotice extends StatelessWidget {
  const GlanceNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final hint = GlanceHintScope.maybeOf(context)?.hint ?? '请打开手机使用';
    final cs = Theme.of(context).colorScheme;
    // 与外屏各页同一个外框：内容区止于系统报告的切口左边（T048 真机：不套时按整屏 1208 px 居中，压到镜头列与系统卡片）。
    return GlanceFrame(
      key: const Key('glance-notice'),
      child: Center(
        child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(AppIcons.computer, size: 28, color: cs.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(hint, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(
              '外屏只提供任务、会话、额度与新建',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
