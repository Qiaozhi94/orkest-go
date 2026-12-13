// 主壳（F044 FR-014 / UX-003 / UX-005 / NFR-007；T062 / T063 回归 dsh-go）：dsh-go 的主壳（抽屉 + 首页，宽屏常驻侧栏）——
// 抽屉列表换成任务与会话（「待确认」= 收件箱），主区域是本壳的导航器：底下是新建任务首页，「项目」「运行时」与选中项的详情推在它上面。
// · 速览（宽、高都 < 600dp）= 外屏界面（T044，`ui/glance/cover_gate.dart` 在 App 根上换），主界面整体留在树上但不可见；
//   离开速览档时按外屏写下的接续目标打开它（外屏停在哪个会话 / 哪件事，开盖后就打开它，FR-019 / NFR-007）。
// 导航状态（当前面、各面选中项与滚动、草稿）是一份与布局无关的模型 [NavState]，经 `RestorationMixin` 在 Activity 重建后恢复；
// 换窗口尺寸只换呈现：详情以 GlobalKey 保留，状态（含模型订阅）不重建、不重连、不重新上锁。
// 深链（点通知直达、桌面快捷方式「新建任务」，T022）落到同一份导航状态上。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/common/discard_guard.dart';
import '../../../ui/shell/home_shell.dart' as dsh;
import '../../../ui/shell/shell_override.dart';
import '../../app/links.dart';
import '../../state/current_host.dart';
import '../../state/host_registry.dart';
import '../../state/runtime.dart';
import '../adaptive/detail_panes.dart';
import '../adaptive/nav_scope.dart';
import '../adaptive/nav_state.dart';
import '../adaptive/window_tier.dart';
import '../glance/cover_gate.dart';
import '../glance/cover_archive_queue.dart';
import '../navigation.dart';
import '../pages/new_task_home.dart';
import '../pages/archived_page.dart';
import '../pages/search_page.dart';
import '../surfaces.dart';
import 'atelier_drawer.dart';
import 'drawer_opener.dart';
import '../widgets/framed_page.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.slot});
  final HostSlot slot;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with RestorationMixin {
  final NavState _nav = NavState();

  /// 抽屉的筛选与收起的文件夹。
  final OrkestDrawerState _drawer = OrkestDrawerState();
  late final _RestorableNav _restorable = _RestorableNav(_nav);
  late final LinkHub _links;

  /// 主区导航器（dsh-go 主壳的主区域）。
  final _navigatorKey = GlobalKey<NavigatorState>(debugLabel: 'shell-navigator');
  final Map<Surface, GlobalKey> _listKeys = {};
  final Map<String, GlobalKey> _detailKeys = {};
  List<Page<Object?>> _pages = const [];

  /// 外屏可见时主壳导航器上的 push 也要提示「请打开手机使用」。
  late final NavigatorObserver _coverObserver = ref.read(coverGateProvider).observer();
  bool _coverScheduled = false;

  /// 运行时面的模型（列表与执行器详情共用）；离开运行时面后关掉。
  RuntimeModel? _runtime;
  HostSlot? _runtimeSlot;

  @override
  String? get restorationId => 'home-shell';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) => registerForRestoration(_restorable, 'nav');

  @override
  void initState() {
    super.initState();
    _nav.addListener(_onNav);
    // 深链：主壳在 = 已解锁、当前 Host 的槽已打开，此时才导航。
    _links = ref.read(linkHubProvider)..addListener(_onLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onLink());
  }

  void _onLink() {
    if (!mounted) return;
    final link = _links.pending;
    if (link == null) return;
    final current = ref.read(currentHostProvider);
    switch (link) {
      case InboxLink(:final hostId, :final itemId):
        if (hostId != widget.slot.profile.hostId) {
          // 别的 Host 的通知：dsh-go 同一时刻只连一台，切 Host 归 dsh-go 的「远程主机」——丢掉链接，不替用户切换。
          _links.take();
          return;
        }
        _links.take();
        // 外屏上点了通知：主屏页面不在外屏上渲染，记下来开盖后打开，外屏提示「请打开手机使用」。
        if (tierOf(MediaQuery.sizeOf(context)) == WindowTier.glance) ref.read(coverGateProvider).block();
        unawaited(_popToShell().then((ok) {
          if (!ok || !mounted) return;
          _nav.surface = Surface.inbox;
          if (current.inbox == null) return;
          if (itemId.startsWith('a:')) {
            _nav.select(Surface.inbox, InboxSelection(itemId));
          } else if (itemId.startsWith('i:')) {
            _nav.select(Surface.inbox, InboxSelection(itemId, answer: true));
          }
        }));
      case ActivityLink():
        _links.take();
        if (link.hostId != widget.slot.profile.hostId) return;
        if (tierOf(MediaQuery.sizeOf(context)) == WindowTier.glance) ref.read(coverGateProvider).block();
        unawaited(_openActivity(current, link));
      case StartTaskLink():
        _links.take();
        if (_navigatorKey.currentState == null) return;
        unawaited(_popToShell().then((ok) {
          if (!ok || !mounted) return;
          // 首页就是新建任务。
          _nav.clear(_nav.surface);
          _nav.surface = Surface.tasks;
        }));
    }
  }

  Future<void> _openActivity(CurrentHost current, ActivityLink link) async {
    if (!await _popToShell() || !mounted || !identical(current.slot, widget.slot)) return;
    final rooms = current.lists?.rooms;
    if (rooms == null) return;
    switch (link.kind) {
      case ActivityTargetKind.room:
        final row = rooms.rows.where((row) => row['roomId'] == link.id).firstOrNull;
        final title = row?['title'] as String? ?? '';
        _nav.select(Surface.sessions, RoomSelection(link.id, title: title, rowKey: 'room-row:${link.id}'));
      case ActivityTargetKind.session:
        final refusal = await rooms.native.recheck(link.id);
        if (!mounted || !identical(current.slot, widget.slot)) return;
        if (refusal != null) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(refusal)));
          return;
        }
        final row = rooms.nativeRows.where((row) => row.id == link.id).firstOrNull;
        _nav.select(Surface.sessions, DshSelection(link.id, title: row?.title ?? '', rowKey: 'session-row:${link.id}'));
    }
  }

  /// 深链落地前退回主壳：Orkest 自己的页面之外，dsh-go 推在 App 根导航器上的页面（设置、远程主机…）也收起，
  /// 否则打开的审批 / 首页压在它们下面、看不见（与 dsh-go `SystemEntryHost` 的做法一致：有未保存的改动先问，用户选留下即不跳）。
  Future<bool> _popToShell() async {
    if (!mounted || !await DiscardGuard.confirmLeave(context) || !mounted) return false;
    // 由外到内：App 根导航器、Orkest 挂载的导航器（抽屉里「设置」推在这一层）、主壳自己的导航器。
    Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    Navigator.maybeOf(context)?.popUntil((r) => r.isFirst);
    _navigatorKey.currentState?.popUntil((r) => r.isFirst);
    return true;
  }

  void _onNav() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _nav.removeListener(_onNav);
    _links.removeListener(_onLink);
    _restorable.dispose();
    _runtime?.dispose();
    _nav.dispose();
    _drawer.dispose();
    super.dispose();
  }

  RuntimeModel? _runtimeFor(CurrentHost current, Surface surface) {
    final slot = current.slot;
    if (surface != Surface.runtime || slot == null) {
      final old = _runtime;
      if (old != null) {
        _runtime = null;
        // 当前帧里还有组件在听它：等这一帧过去再关。
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
      return null;
    }
    if (_runtime == null || _runtimeSlot != slot) {
      _runtime?.dispose();
      _runtime = RuntimeModel(slot);
      _runtimeSlot = slot;
    }
    return _runtime;
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(currentHostProvider);
    final entries = entriesFor(widget.slot.profile);
    if (entries.isEmpty) return const Material(child: Center(child: Text('这台 Host 没有本 App 能用的功能')));
    final surface = entries.any((e) => e.surface == _nav.surface) ? _nav.surface : entries.first.surface;
    final tier = tierOf(MediaQuery.sizeOf(context));
    final runtime = _runtimeFor(current, surface);
    if (tier != WindowTier.glance) _continueFromCoverAfterFrame(current);
    return _dshShell(context, surface, current, runtime);
  }

  // ---------------------------------------------------------------- dsh-go 外壳（T062）

  /// dsh-go 的主壳：抽屉列表换成任务与会话，主区域是本壳的导航器——底下是新建任务首页，
  /// 「项目」「运行时」与选中项的详情推在它上面。宽屏的侧栏、抽屉手势、主机条都是 dsh-go 的。
  Widget _dshShell(BuildContext context, Surface surface, CurrentHost current, RuntimeModel? runtime) {
    return NavScope(
      nav: _nav,
      child: ShellOverride(
        main: (context, openDrawer) => ListenableBuilder(
          listenable: widget.slot.state,
          builder: (context, _) {
            _openDrawer = openDrawer;
            return DrawerOpener(open: openDrawer, child: Stack(fit: StackFit.expand, children: [
              _dshMain(context, surface, current, runtime, openDrawer),
              if (tierOf(MediaQuery.sizeOf(context)) != WindowTier.glance)
                Positioned(left: 12, right: 12, bottom: MediaQuery.paddingOf(context).bottom + 12,
                  child: CoverArchiveNotices(queue: ref.read(coverArchiveQueueProvider(widget.slot.profile.hostId))),
                ),
            ]));
          },
        ),
        drawerList: (context, onClose) => OrkestDrawerList(state: _drawer, current: current, nav: _nav, onClose: onClose),
        filters: OrkestDrawerFilters(state: _drawer, current: current),
        newLabel: '新任务',
        onNew: () {
          _navigatorKey.currentState?.popUntil((r) => r.isFirst);
          _dropDetailKey(_nav.current);
          _nav.clear(_nav.surface);
          _nav.surface = Surface.tasks;
        },
        onSearch: (context, onClose) {
          final lists = current.lists;
          onClose();
          if (lists == null) return;
          _navigatorKey.currentState?.push(MaterialPageRoute<void>(builder: (_) => SearchPage(lists: lists)));
        },
        onViewOptions: switch (current.lists) {
          final lists? => (context, onClose) => unawaited(openListOptions(context, lists, onClose: onClose, navigator: _navigatorKey.currentState)),
          null => null,
        },
        child: const dsh.HomeShell(),
      ),
    );
  }

  Widget _dshMain(BuildContext context, Surface surface, CurrentHost current, RuntimeModel? runtime, VoidCallback openDrawer) {
    final sel = _nav.selectionOf(surface);
    final list = surface == Surface.project || surface == Surface.runtime;
    final pages = <Page<Object?>>[
      MaterialPage<void>(
        key: const ValueKey('home'),
        child: NewTaskHome(current: current, openDrawer: openDrawer),
      ),
      if (list)
        MaterialPage<void>(
          key: ValueKey('surface:${surface.name}'),
          child: FramedPage(
            title: surface == Surface.project ? '项目' : '运行时',
            body: _list(context, surface, current, runtime),
          ),
        ),
      if (sel != null)
        // 新建页刚发出：Room 就地换上，不从右滑入（BUG-20261206002）；其余照旧滑入。
        if (sel is RoomSelection && sel.firstMessage != null)
          _InstantPage<void>(key: ValueKey('detail:${sel.id}'), child: _detail(sel, current, runtime))
        else
          MaterialPage<void>(
            key: ValueKey('detail:${sel.id}'),
            child: _detail(sel, current, runtime),
          ),
    ];
    return _navigatorHost(pages);
  }

  // ---------------------------------------------------------------- 共用

  Widget _navigatorHost(List<Page<Object?>> pages) {
    _pages = pages;
    return NavigatorPopHandler(
      onPopWithResult: (_) => _navigatorKey.currentState?.maybePop(),
      child: Navigator(key: _navigatorKey, pages: pages, onDidRemovePage: _onDidRemovePage, observers: [_coverObserver]),
    );
  }

  // ---------------------------------------------------------------- 外屏接续

  /// 离开速览档后的第一帧：外屏写下的接续目标在主屏打开（外屏刚出现、用户没翻过的第一张卡不覆盖主屏已打开的详情）。
  void _continueFromCoverAfterFrame(CurrentHost current) {
    if (_coverScheduled) return;
    final holder = ref.read(coverContinuationProvider);
    if (holder.target == null) return;
    _coverScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _coverScheduled = false;
      if (!mounted || tierOf(MediaQuery.sizeOf(context)) == WindowTier.glance) return;
      final t = holder.take();
      if (t == null || (!t.chosen && _nav.current != null)) {
        holder.releaseKeepAlive();
        return;
      }
      unawaited(_continueFromCover(t, current).whenComplete(holder.releaseKeepAlive));
    });
  }

  /// 主区域最近一次拿到的「拉开抽屉」（dsh-go 外壳每次构建主区域时给）。
  VoidCallback? _openDrawer;

  Future<void> _continueFromCover(CoverTarget t, CurrentHost current) async {
    switch (t) {
      case CoverRoomTarget(:final roomId, :final title, :final task):
        _navigatorKey.currentState?.popUntil((r) => r.isFirst);
        _nav.select(task ? Surface.tasks : Surface.sessions, RoomSelection(roomId, title: title));
      case CoverItemTarget(:final itemId, :final answer):
        _navigatorKey.currentState?.popUntil((r) => r.isFirst);
        _nav.select(Surface.inbox, InboxSelection(itemId, answer: answer));
      case CoverDshTarget(:final sessionId, :final title):
        // dsh 会话先用最新清单重判（DOC-043）：通过才打开对话；不通过打开会话面并写明原因。
        final source = current.lists?.rooms.native;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final refusal = source == null ? '会话列表还没读到' : await source.recheck(sessionId);
        if (!mounted) return;
        _navigatorKey.currentState?.popUntil((r) => r.isFirst);
        if (refusal == null) {
          _nav.select(Surface.sessions, DshSelection(sessionId, title: title));
        } else {
          // 原「打开会话面」：会话列表在抽屉里，拉开抽屉的「全部」。
          _nav.surface = Surface.tasks;
          _drawer.filter = OrkestDrawerFilter.all;
          _openDrawer?.call();
          messenger?.showSnackBar(SnackBar(key: const Key('dsh-open-refused'), content: Text(refusal)));
        }
    }
  }

  /// 详情页被用户返回掉：清掉选中项。主壳自己移除的页面不算。
  void _onDidRemovePage(Page<Object?> page) {
    final key = page.key;
    if (key is! ValueKey<String>) return;
    // 从「项目」「运行时」返回首页。
    if (key.value.startsWith('surface:') && _pages.any((p) => p.key == key)) {
      _nav.surface = Surface.tasks;
      return;
    }
    if (!key.value.startsWith('detail:')) return;
    if (!_pages.any((p) => p.key == key)) return;
    final s = _nav.surface;
    final sel = _nav.selectionOf(s);
    if (sel == null || 'detail:${sel.id}' != key.value) return;
    _dropDetailKey(sel);
    _nav.clear(s);
  }

  /// 详情不再显示时换一个新 key（返回动画里的旧页面还带着旧 key，马上再点开同一项不撞 key）。
  void _dropDetailKey(NavSelection? sel) {
    if (sel != null) _detailKeys.remove(sel.id);
  }

  Widget _list(BuildContext context, Surface surface, CurrentHost current, RuntimeModel? runtime) => KeyedSubtree(
        key: _listKeys.putIfAbsent(surface, () => GlobalKey(debugLabel: 'list:${surface.name}')),
        child: SurfaceScroll(
          controller: _nav.scrollControllerOf(surface),
          child: surfacePage(context, surface, current, runtime: runtime),
        ),
      );

  Widget _detail(NavSelection sel, CurrentHost current, RuntimeModel? runtime) => KeyedSubtree(
        key: _detailKeys.putIfAbsent(sel.id, () => GlobalKey(debugLabel: 'detail:${sel.id}')),
        child: detailOf(sel, current, _nav, runtime: runtime),
      );

}

/// 导航状态的恢复数据（Activity 重建后经 `RestorationMixin` 写回同一个 [NavState]）。
class _RestorableNav extends RestorableProperty<Object?> {
  _RestorableNav(this.nav) {
    nav.persist.addListener(_onPersist);
  }

  final NavState nav;

  void _onPersist() {
    if (isRegistered) notifyListeners();
  }

  @override
  Object? createDefaultValue() => null;

  @override
  Object? fromPrimitives(Object? data) => data;

  @override
  void initWithValue(Object? value) {
    if (value != null) nav.restore(value);
  }

  @override
  Object? toPrimitives() => nav.toJson();

  @override
  void dispose() {
    nav.persist.removeListener(_onPersist);
    super.dispose();
  }
}

/// 没有入场 / 退场动画的页（新建页发出后就地换成 Room，BUG-20261206002）。
class _InstantPage<T> extends Page<T> {
  const _InstantPage({required super.key, required this.child});
  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) => PageRouteBuilder<T>(
        settings: this,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => child,
      );
}
