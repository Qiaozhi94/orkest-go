// dsh-go 外壳给 Orkest 各面的入口（F044 T057，Q-032）：模式切换键、「远程主机」（切换 Host、重新登录）、App 设置。
//
// 挂载层（mount/orkest_mode.dart）在 Orkest 主壳之上放一个 [OrkestShellHooks]；没有时（测试、旧用法）各入口不出现。
import 'package:flutter/widgets.dart';

class OrkestShellHooks extends InheritedWidget {
  const OrkestShellHooks({super.key, required super.child, this.modeKey, this.openRemoteHosts, this.openAppSettings});

  /// dsh-go 的模式切换键（工作 / 伙伴 / 酒馆），放在顶栏右侧。
  final Widget? modeKey;

  /// 打开 dsh-go 的「远程主机」。
  final VoidCallback? openRemoteHosts;

  /// 打开 dsh-go 的设置。
  final VoidCallback? openAppSettings;

  static OrkestShellHooks? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<OrkestShellHooks>();

  @override
  bool updateShouldNotify(OrkestShellHooks old) =>
      old.modeKey != modeKey || old.openRemoteHosts != openRemoteHosts || old.openAppSettings != openAppSettings;
}
