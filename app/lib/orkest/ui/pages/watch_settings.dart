// 设置页的「通知」分区（AG-12，FR-009，T022）：后台守候与锁屏实时活动。守候通知上没有停止按钮，关闭只在这里。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/settings/settings_widgets.dart';
import '../../background/watch_controller.dart';

class WatchSettingsSection extends ConsumerWidget {
  const WatchSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(watchProvider);
    return ListenableBuilder(
      listenable: c,
      // dsh-go 设置的开关行（SettingsSwitchTile：整行可点）；电池提示与故障写在卡片下面。
      builder: (context, _) => SettingsSection(
        title: '通知',
        footer: c.enabled && c.batteryExempt == false
            // 没排除电池优化：休眠时系统断网，HyperOS 还会冻住 App，提醒要等打开 App 才到（Orkest BUG-20261204001；用户 2026-12-04 裁决引导加白名单）。
            ? Row(key: const Key('watch-battery'), children: [
                Expanded(
                  child: Text(c.vendor == 'xiaomi'
                      ? '省电策略不是「无限制」：锁屏后系统会冻结 App，提醒可能等到打开 App 才到'
                      : '系统电池优化没关：手机休眠时会断网，提醒可能等到打开 App 才到'),
                ),
                TextButton(key: const Key('watch-battery-allow'), onPressed: c.requestBatteryExempt, child: const Text('允许后台运行')),
              ])
            : c.problem != null
                ? Text(c.problem!, key: const Key('watch-problem'), style: TextStyle(color: Theme.of(context).colorScheme.error))
                : null,
        children: [
          SettingsSwitchTile(
            key: const Key('watch-toggle'),
            title: '后台守候',
            subtitle: '保持收件箱连接，有新的待批准或提问时提醒；会常驻一条通知、耗电',
            value: c.enabled,
            onChanged: c.busy ? null : c.setEnabled,
          ),
          SettingsSwitchTile(
            key: const Key('live-toggle'),
            title: '锁屏实时活动',
            subtitle: '状态栏和锁屏显示「N 件事等你」',
            value: c.liveActivity,
            onChanged: c.enabled ? c.setLiveActivity : null,
          ),
        ],
      ),
    );
  }
}
