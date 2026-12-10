// 本机引擎页顶部的总开关（Orkest F044 FR-021 / T054）。上游 engine_screen.dart 只在页首插入这一个组件。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../orkest/local_engine.dart';
import '../../runtime/runtime_bridge.dart';
import '../../runtime/runtime_state.dart';
import '../settings/settings_widgets.dart';

class LocalEngineMasterTile extends ConsumerWidget {
  const LocalEngineMasterTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(localEngineEnabledProvider);
    return SettingsSection(
      children: [
        SettingsSwitchTile(
          key: const ValueKey('atelier-local-engine-switch'),
          title: '本机引擎',
          subtitle: enabled
              ? '已打开：可以在手机上安装并运行内置 Linux 环境与本机 DSH（耗电）'
              : '已关闭：不安装、不启动本机 DSH，App 只连远程主机',
          value: enabled,
          onChanged: (value) => unawaited(_toggle(ref, value)),
        ),
      ],
    );
  }

  static Future<void> _toggle(WidgetRef ref, bool value) async {
    await ref.read(localEngineEnabledProvider.notifier).set(value);
    if (value) return;
    final phase = ref.read(localRuntimeProvider).status.phase;
    if (phase == RuntimePhase.running || phase == RuntimePhase.starting) {
      await ref.read(localRuntimeProvider.notifier).stop();
    }
  }
}
