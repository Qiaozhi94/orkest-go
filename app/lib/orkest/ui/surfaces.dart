// 五个面的页面登记（主壳按当前面取页面）。每个面一个文件、在这里登记一行；面的模型随当前 Host 槽重建
// （面自己从 CurrentHost 取槽与 ActionPolicy）。
import 'package:flutter/widgets.dart';

import '../state/current_host.dart';
import '../state/runtime.dart';
import 'navigation.dart';
import 'pages/project_page.dart';
import 'pages/runtime_page.dart';

/// [runtime]：主壳持有的运行时模型（列表与执行器详情共用一份订阅）。
typedef SurfaceBuilder = Widget Function(BuildContext context, CurrentHost current, RuntimeModel? runtime);

final Map<Surface, SurfaceBuilder> surfaceBuilders = {
  Surface.runtime: (context, current, runtime) => current.slot == null ? const SizedBox() : RuntimePage(slot: current.slot!, model: runtime),
  Surface.project: (context, current, _) => current.slot == null ? const SizedBox() : ProjectsPage(slot: current.slot!),
};

Widget surfacePage(BuildContext context, Surface s, CurrentHost current, {RuntimeModel? runtime}) =>
    (surfaceBuilders[s] ?? (context, _, _) => const SizedBox.shrink())(context, current, runtime);
