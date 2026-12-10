// 设置（AG-12，FR-009 / FR-011 / FR-013 / NFR-003）：语音（T017）、通知（T022）、安全、关于（版本号与构建 commit；
// 手动安装，App 不检查更新、不访问 GitHub）。
import 'package:dsh_app/ui/common/app_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/settings/settings_widgets.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../app/build_info.dart';
import '../../state/current_host.dart';
import '../../state/host_registry.dart';
import '../shell/shell_hooks.dart';
import '../voice/voice_settings_section.dart';
import 'diagnostics_page.dart';
import 'watch_settings.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key, required this.slot, this.extraSections = const []});
  final HostSlot slot;

  /// 额外的分区（排在语音之前）；语音（T017）是 [VoiceSettingsSection]、通知（T022）是 [WatchSettingsSection]，固定在安全之前。
  final List<Widget> extraSections;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(currentHostProvider);
    // F044 T063：dsh-go 设置二级页的样子（AppPage + SettingsSection / SettingsTile），从 dsh-go 设置首页的「Orkest」进来。
    return AppPage.list(
      title: 'Orkest 设置',
      // 页很短：整页一次建好（不按需懒建），各行都在组件树里。
      children: [
        if (OrkestShellHooks.of(context)?.openAppSettings case final open?)
          SettingsSection(children: [
            SettingsTile(
              key: const Key('app-settings'),
              icon: AppIcons.configure,
              tinted: false,
              title: 'App 设置',
              subtitle: '主机、外观、通知等 dsh-go 的设置',
              onTap: open,
            ),
          ]),
        ...extraSections,
        const VoiceSettingsSection(),
        const WatchSettingsSection(),
        SettingsSection(title: '安全', children: [
          const SettingsTile(title: '高风险动作需验证', subtitle: '指纹或锁屏密码 · 红线允许、记住规则、总是允许、切自动档、批量允许、派工', value: Text('始终开启')),
          const SettingsTile(title: '切断这台手机', subtitle: '在自建中继服务端按设备移除（中继下立即断开）'),
          SettingsTile(
            key: const Key('sign-out-clear'),
            title: '清除本机缓存',
            danger: true,
            subtitle: '删除这台 Host 的本机列表缓存；登录在「远程主机」里管理',
            onTap: () async {
              final ok = await showAppDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text('清除 ${slot.profile.name} 的本机缓存？'),
                  content: const Text('只删除这台 Host 的本机列表缓存，下次连上后重新拉取。'),
                  actions: [
                    TextButton(onPressed: () => Navigator.of(d).pop(false), child: const Text('取消')),
                    FilledButton(onPressed: () => Navigator.of(d).pop(true), child: const Text('清除')),
                  ],
                ),
              );
              if (ok != true || !context.mounted) return;
              await current.clearCache(slot.profile.hostId);
            },
          ),
        ]),
        SettingsSection(title: '关于', children: [
          const SettingsTile(
            key: Key('version'),
            title: '版本',
            subtitle: 'atelier-go $appVersion · 构建 $buildCommit\n升级：App 自动从自家发布入口（xa）取新版，或电脑上 adb install -r（同一签名覆盖安装）',
          ),
          SettingsTile(
            title: '诊断',
            subtitle: '路径、版本、最近的请求与错误',
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DiagnosticsPage(slot: slot))),
          ),
        ]),
      ],
    );
  }
}
