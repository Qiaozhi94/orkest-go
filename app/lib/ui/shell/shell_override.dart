// ATELIER PATCH 20（F044 T062，用户 2026-12-05：以 dsh-go 为底做减法与局部替换）。
//
// dsh-go 主壳（[HomeShell]）与抽屉（[SessionsDrawer]）的一个替换点：放在 [HomeShell] 之上时，
// 主区域、抽屉里的列表与筛选、「新对话」键与搜索换成这里给的；抽屉的其余部分（品牌、模式键、搜索条、
// 底部的主机与设置）、抽屉手势、宽屏侧栏、各种后台宿主照旧是 dsh-go 的。没有它时一切与上游相同。
import 'package:flutter/widgets.dart';

class ShellOverride extends InheritedWidget {
  const ShellOverride({
    super.key,
    required super.child,
    required this.main,
    required this.drawerList,
    required this.onNew,
    this.newLabel,
    this.filters,
    this.onSearch,
    this.onViewOptions,
  });

  /// 主区域（代替 `ChatScreen`）；[openDrawer] 打开抽屉（窄屏）或收放侧栏（宽屏）。
  final Widget Function(BuildContext context, VoidCallback openDrawer) main;

  /// 抽屉里搜索条之下、底部主机条之上的列表（代替对话列表）；[onClose] 收起抽屉。
  final Widget Function(BuildContext context, VoidCallback onClose) drawerList;

  /// 列表上方的筛选（代替「全部 / 运行中 / 待确认 / 未读」）；null 时不显示。
  final Widget? filters;

  /// 抽屉顶部的主键（代替「新对话」）。
  final VoidCallback onNew;

  /// 主键上的字（null = 「新对话」）。
  final String? newLabel;

  /// 点搜索条（null = dsh-go 的对话搜索）；[onClose] 收起抽屉。
  final void Function(BuildContext context, VoidCallback onClose)? onSearch;

  /// 搜索条右侧的「列表选项」键（dsh-go 的 [DrawerViewButton]）点下时；null 时不显示该键。
  final void Function(BuildContext context, VoidCallback onClose)? onViewOptions;

  static ShellOverride? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ShellOverride>();

  @override
  bool updateShouldNotify(ShellOverride old) => true;
}
