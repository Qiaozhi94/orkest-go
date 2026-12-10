// ATELIER PATCH 20（F044 T063，用户 2026-12-05：以 dsh-go 为底做减法与局部替换）。
//
// dsh-go 设置首页的一个插入点：概览卡之下放一组宿主自己的设置入口（Orkest 的通知、语音、安全、诊断）。
// 设置页是从抽屉底部推在 App 根导航器上的，不在 Orkest 的组件树里，所以用静态字段而不是 InheritedWidget；
// Orkest 挂载时填上、卸载时清掉。没填时设置首页与上游相同。
import 'package:flutter/widgets.dart';

abstract final class SettingsExtension {
  /// 设置首页概览卡之下的一组；null = 与上游相同。
  static WidgetBuilder? leadingSection;
}
