// 连接横幅（FR-008，F044 T063）：七态里非在线的几种各有文案与按钮（重连 / 查看诊断 / 远程主机），
// 用 dsh-go 对话页浮在输入条上方的 [ErrorBanner]（断线类用信息色，需重新登录 / 只读用告警色）。
// 放在首页、Room、dsh 会话的输入条上方，审批 / 作答页的最上面；在线时不占位。
import 'package:flutter/material.dart';

import '../../../ui/chat/widgets/notice_row.dart' show ErrorBanner;
import '../../state/connection_machine.dart';
import '../../state/host_registry.dart';
import '../pages/diagnostics_page.dart';
import '../shell/conn_view.dart';
import '../shell/shell_hooks.dart';

class OrkestConnBanner extends StatelessWidget {
  const OrkestConnBanner({super.key, required this.slot, this.padding = const EdgeInsets.only(bottom: 8)});
  final HostSlot slot;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: slot.state,
        builder: (context, state, _) {
          final v = connView(state);
          final banner = v.banner;
          if (banner == null) return const SizedBox.shrink();
          // 横幅带上状态名（旧外壳顶栏里那一格）：页面上只有这一处说连接。
          final text = banner.startsWith(v.label) ? banner : '${v.label} · $banner';
          final openHosts = OrkestShellHooks.of(context)?.openRemoteHosts;
          final action = switch (v.action) {
            'recheck' => (label: state is Snapshot ? '立即重连' : '重新检查', onPressed: slot.recheck),
            'repair' when openHosts != null => (label: '远程主机', onPressed: openHosts),
            'diagnostics' => (
                label: '查看诊断',
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DiagnosticsPage(slot: slot))),
              ),
            _ => null,
          };
          return Padding(
            key: const Key('conn-banner'),
            padding: padding,
            child: ErrorBanner(message: text, info: v.bannerTone != 'bad', action: action),
          );
        },
      );
}
