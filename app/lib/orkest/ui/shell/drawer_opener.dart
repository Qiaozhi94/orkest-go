// dsh-go 外壳（F044 T062 / T063）里，主区域的页面怎么打开抽屉：dsh-go 的对话页顶栏最左是 ≡，Orkest 的 Room 照做。
// 旧的底部导航栏外壳里没有它（页面用返回键），T063 删掉旧外壳后所有页面都在它下面。
import 'package:flutter/widgets.dart';

class DrawerOpener extends InheritedWidget {
  const DrawerOpener({super.key, required this.open, required super.child});
  final VoidCallback open;

  static VoidCallback? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<DrawerOpener>()?.open;

  @override
  bool updateShouldNotify(DrawerOpener old) => old.open != open;
}
