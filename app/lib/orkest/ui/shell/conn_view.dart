// 连接状态的呈现（spec UX-003，交互稿 CONN）：标签、状态点、横幅文案与横幅按钮。
import 'package:flutter/material.dart';

import '../../state/connection_machine.dart';
import '../style.dart';

const _pathLabel = {'relay': '中继', 'p2p': '直连', 'lan': '局域网'};
String pathLabel(String type) => _pathLabel[type] ?? type;

class ConnView {
  const ConnView({required this.label, required this.tone, this.banner, this.bannerTone = 'warn', this.action});
  final String label;

  /// ok / spin / off / warn / bad
  final String tone;
  final String? banner;
  final String bannerTone;

  /// 横幅按钮：recheck（立即重连 / 重新检查）、repair（到 dsh-go 的「远程主机」处理）、diagnostics（查看诊断）。
  final String? action;
}

ConnView connView(ConnState s) => switch (s) {
      Live() => const ConnView(label: '在线', tone: 'ok'),
      Connecting() => const ConnView(label: '连接中', tone: 'spin'),
      Snapshot(:final reason) => ConnView(
          label: '快照',
          tone: 'off',
          // 原因（可能是原始异常文字）只进诊断，不上横幅。
          banner: reason == Snapshot.notConnected ? '快照 · dsh-go 还没连上这台 Host，连上后自动刷新' : '快照 · 连接已断开，正在重连',
          bannerTone: 'off',
          action: 'recheck',
        ),
      Offline() => const ConnView(label: '离线', tone: 'off', banner: '手机没有网络，恢复后自动重连', bannerTone: 'off'),
      CoreUnreadyState(:final code, :final message) => ConnView(
          label: '核心未就绪',
          tone: 'warn',
          banner: code == 'not_ready' ? 'Host 在线，Orkest 核心启动中，就绪后自动刷新' : 'Orkest 核心未就绪：$message',
          action: code == 'not_ready' ? null : 'recheck',
        ),
      RepairNeeded() => const ConnView(
          label: '需重新登录', tone: 'bad', banner: '中继拒绝了这台手机或 Host 身份变了，请到「远程主机」重新登录', bannerTone: 'bad', action: 'repair'),
      ReadOnly(:final reason) => ConnView(
          label: '只读',
          tone: 'warn',
          banner: switch (reason) {
            ReadOnlyReason.contract => 'Host 的接口与这版 App 对不上，已转为只读；请升级 App',
            ReadOnlyReason.whitelist => 'dsh-remote 白名单没放行这个方法，已转为只读；请升级 Host 插件或 App',
            ReadOnlyReason.hostForbidden => 'Host 拒绝了请求，已转为只读',
          },
          action: 'diagnostics',
        ),
      NoOrkest() => const ConnView(label: '没有 Orkest', tone: 'off', banner: '这台 Host 没有装 Orkest', bannerTone: 'off', action: 'recheck'),
    };

Color connDotColor(BuildContext context, String tone) => switch (tone) {
      'ok' => AgColors.success,
      'warn' => AgColors.warning,
      'bad' => AgColors.danger,
      _ => Theme.of(context).colorScheme.outline,
    };

class ConnDot extends StatelessWidget {
  const ConnDot(this.tone, {super.key, this.size = 8});
  final String tone;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: connDotColor(context, tone), shape: BoxShape.circle),
      );
}
