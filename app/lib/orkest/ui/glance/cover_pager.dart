// 外屏的四向翻页（F044 FR-019 / AC-025，定稿交互稿 f044-go-cover2-pager / -edge / -no-scroll）：首页居中，按手指方向——
// 下滑 → 额度（在首页之上）、左滑 → 任务（在首页右侧）、右滑 → 会话（在首页左侧）、上滑 → 新建（在首页之下）；非首页只能反方向
// 回首页。规则「同一方向上不能既翻页又滚动」：首页、额度、新建三页上下左右都是翻页、页内不滚动；任务 / 会话卡片页只认横向翻页，
// 上下交给列表滚动（不注册纵向识别器）。卡片自己的横向左滑（停止 / 归档）在手势竞技场里先于翻页胜出（更深的识别器先收到移动），
// 所以「在卡片以外横滑」才翻页。从窗口边缘 [glanceEdgeExclusion] 以内起手的拖动不翻页（让给系统返回 / 回桌面 / 通知栏手势）；
// 录音中不翻页。非首页时系统返回回首页。
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'glance_layout.dart';
import 'glance_palette.dart';

enum CoverPage { home, quota, tasks, sessions, compose }

/// 手指移动的方向。
enum Swipe { up, down, left, right }

/// 从 [from] 页按 [s] 方向滑到哪一页；null = 不动。
CoverPage? coverPageAfter(CoverPage from, Swipe s) => switch ((from, s)) {
  (CoverPage.home, Swipe.down) => CoverPage.quota,
  (CoverPage.home, Swipe.left) => CoverPage.tasks,
  (CoverPage.home, Swipe.right) => CoverPage.sessions,
  (CoverPage.home, Swipe.up) => CoverPage.compose,
  (CoverPage.quota, Swipe.up) => CoverPage.home,
  (CoverPage.tasks, Swipe.right) => CoverPage.home,
  (CoverPage.sessions, Swipe.left) => CoverPage.home,
  (CoverPage.compose, Swipe.down) => CoverPage.home,
  _ => null,
};

/// 每页相对首页的位置（内容去向，用于转场方向）。
Offset _posOf(CoverPage p) => switch (p) {
  CoverPage.home => Offset.zero,
  CoverPage.quota => const Offset(0, -1),
  CoverPage.tasks => const Offset(1, 0),
  CoverPage.sessions => const Offset(-1, 0),
  CoverPage.compose => const Offset(0, 1),
};

/// 能翻页的最小位移与速度。
const _minDistance = 40.0;
const _minVelocity = 350.0;

class CoverPager extends StatefulWidget {
  const CoverPager({super.key, required this.page, required this.onPage, required this.builder, this.locked = false});
  final CoverPage page;
  final ValueChanged<CoverPage> onPage;
  final Widget Function(BuildContext context, CoverPage page) builder;

  /// 录音中：不翻页。
  final bool locked;

  @override
  State<CoverPager> createState() => _CoverPagerState();
}

class _CoverPagerState extends State<CoverPager> {
  Offset? _start;
  Offset _delta = Offset.zero;
  CoverPage _from = CoverPage.home;

  @override
  void didUpdateWidget(CoverPager old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page) _from = old.page;
  }

  bool _nearEdge(Offset local, Size size) =>
      local.dx < glanceEdgeExclusion || local.dx > size.width - glanceEdgeExclusion || local.dy < glanceEdgeExclusion || local.dy > size.height - glanceEdgeExclusion;

  void _down(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final local = box.globalToLocal(global);
    _start = _nearEdge(local, box.size) || widget.locked ? null : local;
    _delta = Offset.zero;
  }

  void _update(Offset d) => _delta += d;

  void _end(Velocity v) {
    final start = _start;
    _start = null;
    if (start == null || widget.locked) return;
    final d = _delta;
    final pv = v.pixelsPerSecond;
    final horizontal = d.dx.abs() >= d.dy.abs();
    final dist = horizontal ? d.dx : d.dy;
    final vel = horizontal ? pv.dx : pv.dy;
    if (dist.abs() < _minDistance && vel.abs() < _minVelocity) return;
    final sign = dist != 0 ? dist.sign : vel.sign;
    final s = horizontal ? (sign < 0 ? Swipe.left : Swipe.right) : (sign < 0 ? Swipe.up : Swipe.down);
    final next = coverPageAfter(widget.page, s);
    if (next != null) widget.onPage(next);
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final scrolls = page == CoverPage.tasks || page == CoverPage.sessions;
    final gestures = <Type, GestureRecognizerFactory>{
      if (scrolls)
        HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
          HorizontalDragGestureRecognizer.new,
          (r) => r
            ..onDown = ((e) => _down(e.globalPosition))
            ..onUpdate = ((e) => _update(e.delta))
            ..onEnd = ((e) => _end(e.velocity))
            ..onCancel = (() => _start = null),
        )
      else
        PanGestureRecognizer: GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
          PanGestureRecognizer.new,
          (r) => r
            ..onDown = ((e) => _down(e.globalPosition))
            ..onUpdate = ((e) => _update(e.delta))
            ..onEnd = ((e) => _end(e.velocity))
            ..onCancel = (() => _start = null),
        ),
    };
    final from = _posOf(_from);
    final to = _posOf(page);
    // 新页从它所在的方向进来，旧页往反方向出去（四向的「内容去向」）。
    final enter = to - from;
    return PopScope(
      canPop: page == CoverPage.home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && page != CoverPage.home) widget.onPage(CoverPage.home);
      },
      child: RawGestureDetector(
        key: const Key('glance-pager'),
        behavior: HitTestBehavior.translucent,
        gestures: gestures,
        child: ClipRect(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) {
              // 旧页的动画倒着放（1 → 0）：从原位移到 −enter。
              final incoming = child.key == ValueKey(page);
              return SlideTransition(position: Tween(begin: incoming ? enter : -enter, end: Offset.zero).animate(anim), child: child);
            },
            layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
            child: KeyedSubtree(
              key: ValueKey(page),
              child: Semantics(
                container: true,
                label: _pageLabel(page),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    KeyedSubtree(key: Key('glance-page:${page.name}'), child: widget.builder(context, page)),
                    Positioned(right: 6, bottom: 4, child: IgnorePointer(child: _Cross(page: page))),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _pageLabel(CoverPage p) => switch (p) {
  CoverPage.home => '首页',
  CoverPage.quota => '额度',
  CoverPage.tasks => '任务',
  CoverPage.sessions => '会话',
  CoverPage.compose => '新建',
};

/// 十字页码点（当前页实心）。
class _Cross extends StatelessWidget {
  const _Cross({required this.page});
  final CoverPage page;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    Widget dot(CoverPage at) => Container(
      width: 4,
      height: 4,
      margin: const EdgeInsets.all(1),
      decoration: BoxDecoration(shape: BoxShape.circle, color: at == page ? p.ink : p.track),
    );
    const gap = SizedBox(width: 6, height: 6);
    return ExcludeSemantics(
      child: Column(
        key: const Key('glance-cross'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [gap, dot(CoverPage.quota), gap]),
          Row(mainAxisSize: MainAxisSize.min, children: [dot(CoverPage.sessions), dot(CoverPage.home), dot(CoverPage.tasks)]),
          Row(mainAxisSize: MainAxisSize.min, children: [gap, dot(CoverPage.compose), gap]),
        ],
      ),
    );
  }
}
