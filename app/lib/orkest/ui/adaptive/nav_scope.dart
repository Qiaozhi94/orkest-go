// 主壳向下提供的导航状态（F044 T039；T063 起主区域总是单栏，列表在 dsh-go 的抽屉 / 侧栏里）。列表行「点开」都经这里
// 改选中项，由主壳推成详情页。不在主壳之下（如直接推在根导航上的页面）时取不到，调用方退回推一个页面的旧路径。
import 'package:flutter/material.dart';

import '../navigation.dart';
import 'nav_state.dart';

class NavScope extends InheritedNotifier<NavState> {
  const NavScope({super.key, required NavState nav, required super.child}) : super(notifier: nav);

  NavState get nav => notifier!;

  static NavScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<NavScope>();

  /// 不建立依赖的读取（点击回调里用）。
  static NavState? navOf(BuildContext context) => context.getInheritedWidgetOfExactType<NavScope>()?.notifier;

}

/// 列表行「点开」：在主壳之下改 [s] 面的选中项（推成详情页）；不在主壳之下时推 [fallback] 页。
Future<void> openDetail(BuildContext context, Surface s, NavSelection sel, {required Widget Function() fallback}) async {
  final nav = NavScope.navOf(context);
  if (nav != null) {
    nav.select(s, sel);
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => fallback()));
}
