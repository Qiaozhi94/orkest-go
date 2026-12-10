// 导航（F044 FR-014，Q-022，design §2「导航与信息架构」、接缝 ①）：收件箱（手机专有）→ 任务 → 会话 → 项目 → 运行时，
// 与 web 竖栏同序；web 上置灰的自动化 / 记忆 / 能力 / 统计不画，插件区不放。每个条目所需的 Host 能力**只在这里声明**，
// 导航栏只列当前 Host 具备的条目；Host 与连接、设置、诊断不依赖能力。
import 'package:flutter/material.dart';

import '../../ui/theme/app_icons.dart';
import '../state/hosts.dart';

enum Surface { inbox, tasks, sessions, project, runtime }

class NavEntry {
  const NavEntry(this.surface, this.label, this.icon, this.requires);
  final Surface surface;

  /// 两字名称（底部导航栏）。
  final String label;
  final IconData icon;
  final Set<HostCapability> requires;
}

const navEntries = <NavEntry>[
  NavEntry(Surface.inbox, '收件箱', AppIcons.empty, {HostCapability.orkestCore}),
  NavEntry(Surface.tasks, '任务', AppIcons.todo, {HostCapability.orkestCore}),
  NavEntry(Surface.sessions, '会话', AppIcons.chat, {HostCapability.orkestCore}),
  NavEntry(Surface.project, '项目', AppIcons.folder, {HostCapability.orkestCore}),
  NavEntry(Surface.runtime, '运行时', AppIcons.engine, {HostCapability.orkestCore}),
];

/// 当前 Host 具备的导航条目（顺序固定）。
List<NavEntry> entriesFor(HostProfile profile) => [
      for (final e in navEntries)
        if (profile.capabilities.containsAll(e.requires)) e,
    ];
