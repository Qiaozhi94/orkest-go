// F063：工作模式主界面三入口之二——在「Orkest 工作台」与「dsh-go 原生」之间显式切换。
//
// 缺省为 [WorkSurface.orkest]（连着有 Orkest 的主机时直接挂载 Orkest 工作台）。
// 用户在模式面板显式选择「dsh-go 原生」后切为 [WorkSurface.dshGo]，后台重连与主机状态刷新不重置该选择。
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum WorkSurface { orkest, dshGo }

class WorkSurfaceController extends Notifier<WorkSurface> {
  @override
  WorkSurface build() => WorkSurface.orkest;

  void select(WorkSurface surface) => state = surface;
}

final orkestWorkSurfaceProvider = NotifierProvider<WorkSurfaceController, WorkSurface>(WorkSurfaceController.new);
