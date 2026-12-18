// 工作模式此刻挂着的是不是 Orkest 的导航（与 `mount/orkest_mode.dart` 的 `OrkestWorkHome` 同一判定），给 dsh-go 的非界面层读
// （F044 T060；ATELIER_PATCHES.md 补丁 18）。
//
// 挂着 Orkest 时没有 dsh-go 的对话页：「问 AI」一类入口把文字放进 dsh-go 新对话的输入框（`composeInboxProvider`），
// 只有 dsh-go 的 ChatScreen 会取，这时点了什么也不发生。这些入口据此隐藏，外来分享据此给提示。
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features.dart';
import '../state/current_host.dart';
import 'boot.dart' show orkestTargetProvider;
import 'work_surface.dart';

/// 挂着 Orkest 时，外来分享 / 打开的文件 / 「新对话」快捷方式不进 dsh-go 的输入框，改为提示这一句。
const orkestComposeUnavailableMessage = '连着 Orkest Host 时没有 dsh 对话页：切到本机或只有 dsh 的主机后再试';

final orkestModeActiveProvider = NotifierProvider<OrkestModeActive, bool>(OrkestModeActive.new);

class OrkestModeActive extends Notifier<bool> {
  CurrentHost? _current;

  @override
  bool build() {
    if (!OrkestFeatures.orkestAdditions) return false;
    if (ref.watch(orkestWorkSurfaceProvider) != WorkSurface.orkest) return false;
    if (ref.watch(orkestTargetProvider) == null) return false;
    final CurrentHost current;
    try {
      current = ref.watch(currentHostProvider);
    } on Object {
      // 服务还在准备（生产 boot 未完成）：OrkestWorkHome 这时也显示 dsh-go；准备好后 currentHostProvider 变化即重建。
      return false;
    }
    _current = current;
    current.addListener(_changed);
    ref.onDispose(() {
      current.removeListener(_changed);
      _current = null;
    });
    return _derive(current);
  }

  static bool _derive(CurrentHost current) => current.slot != null && current.hasOrkest;

  void _changed() {
    final current = _current;
    if (current != null) state = _derive(current);
  }
}
