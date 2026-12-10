// Host 与连接（AG-11，FR-001 / FR-008）：当前 Host、Orkest 构建与这条连接的选路。
//
// 2026-11-29 改版（T057）：登录、选路、切换 Host 都在 dsh-go 的「远程主机」里（dsh-remote），本页只读显示，
// 「切换 / 重新登录」交还 dsh-go（[onOpenRemoteHosts]，由挂载层给）；原局域网 SSH / 网关路径与配对入口已删。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/settings/settings_widgets.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../state/connection_machine.dart';
import '../../state/current_host.dart';
import '../../state/host_registry.dart';
import '../shell/conn_view.dart';

class HostPage extends ConsumerWidget {
  const HostPage({super.key, required this.slot, this.onOpenRemoteHosts});
  final HostSlot slot;

  /// 打开 dsh-go 的「远程主机」（切换 Host、重新登录中继）；挂载层没给时不显示该入口。
  final VoidCallback? onOpenRemoteHosts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(currentHostProvider);
    // F044 T063：dsh-go 设置二级页的样子；从新建任务首页顶栏的标题胶囊（Host · 连接状态）点进来。
    return ListenableBuilder(
      listenable: slot.state,
      builder: (context, _) {
        final p = slot.profile;
        final facts = slot.coreFacts;
        final state = slot.state.value;
        final view = connView(state);
        return AppPage.list(title: 'Host 与连接', children: [
          SettingsSection(children: [
            SettingsTile(
              icon: AppIcons.computer,
              tinted: false,
              title: p.name,
              subtitle: '当前 Host${facts == null ? '' : ' · 构建 ${facts.build.commit}'}',
              trailing: onOpenRemoteHosts == null
                  ? null
                  : TextButton(key: const Key('switch-host'), onPressed: onOpenRemoteHosts, child: const Text('切换')),
            ),
          ]),
          SettingsSection(
            footer: const Text('经 dsh-remote 端到端加密：中继看不到方法名、参数与结果。登录与切换 Host 在 dsh-go 的「远程主机」。'),
            children: [
              SettingsTile(
                key: const Key('conn-route'),
                title: '连接',
                subtitle: slot.diagnostics.pathDescription ?? '—',
                value: Row(mainAxisSize: MainAxisSize.min, children: [ConnDot(view.tone), const SizedBox(width: 6), Text(view.label)]),
              ),
              if (state is! Live)
                SettingsTile(
                  key: const Key('host-recheck'),
                  icon: AppIcons.refresh,
                  tinted: false,
                  title: '重新检查',
                  onTap: current.recheck,
                ),
            ],
          ),
        ]);
      },
    );
  }
}
