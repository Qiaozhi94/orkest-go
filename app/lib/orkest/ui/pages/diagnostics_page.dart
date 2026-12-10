// 诊断（F044 FR-010，AG-13）：当前路径与往返、Host 与构建（只作显示）、接口解码状态（失败的方法名与字段路径）、
// 连接状态与最近一次重连、最近 20 次请求（方法与耗时）、最近 20 条错误（方法、码、时间）；导出脱敏诊断包。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/settings/settings_widgets.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../app/build_info.dart';
import '../../app/services.dart';
import '../../diag/bundle.dart';
import '../../state/host_registry.dart';
import '../shell/conn_view.dart';

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

class DiagnosticsPage extends ConsumerWidget {
  const DiagnosticsPage({super.key, required this.slot});
  final HostSlot slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final services = ref.watch(servicesProvider);
    // F044 T063：dsh-go 设置二级页的样子（与 dsh-go 自己的诊断页同一套 SettingsSection / InfoRow）。
    return ListenableBuilder(
      listenable: slot.state,
      builder: (context, _) {
        final d = slot.diagnostics;
        final facts = slot.coreFacts;
        final mm = d.log.lastMismatch;
        return AppPage.list(title: '诊断', children: [
          SettingsSection(children: [
            _kv('当前路径', d.pathDescription ?? '—'),
            _kv('Host', slot.profile.name),
            _kv('Orkest', facts == null ? '—' : '构建 ${facts.build.version} · ${facts.build.commit}（只作显示）'),
            _kv('接口', mm == null ? '解码正常' : '解码失败 · ${mm.method} → ${mm.path.isEmpty ? '/' : mm.path}（${mm.reason}）', key: const Key('diag-decode')),
            _kv('连接', [connView(slot.state.value).label, if (d.lastReconnectAt != null) '上次重连 ${_hm(d.lastReconnectAt!)}（${d.lastReconnectReason ?? ''}）'].join(' · ')),
          ]),
          SettingsSection(title: '最近的请求', children: [
            if (d.log.rpcs.isEmpty) _kv('—', '没有'),
            for (final r in d.log.rpcs.reversed) _kv(r.method, r.stream ? '流 · 已打开' : '${r.elapsed!.inMilliseconds} ms', mono: true),
          ]),
          SettingsSection(title: '最近的错误', children: [
            if (d.log.errors.isEmpty) _kv('—', '没有'),
            for (final e in d.log.errors.reversed) _kv('${e.method} · ${e.code}', _hm(e.at), mono: true),
          ]),
          SettingsSection(children: [
            SettingsTile(
              key: const Key('diag-export'),
              icon: AppIcons.download,
              tinted: false,
              title: '导出诊断包',
              subtitle: '脱敏后存成 JSON 文件',
              onTap: () async {
                final text = diagnosticsBundle(slot, appVersion: appVersion, buildCommit: buildCommit);
                final where = await services.exporter.save('atelier-go-diagnostics-${DateTime.now().millisecondsSinceEpoch}.json', text);
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('诊断包已脱敏并保存：$where')));
              },
            ),
          ]),
        ]);
      },
    );
  }

  /// 一行「名 · 值」：值可选中复制（路径、方法名）。
  Widget _kv(String k, String v, {Key? key, bool mono = false}) => Builder(
        key: key,
        builder: (context) {
          final theme = Theme.of(context);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 112,
                child: Text(k, style: mono ? AppType.monoSmall(color: theme.colorScheme.onSurfaceVariant) : theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
              const SizedBox(width: 8),
              Expanded(child: SelectableText(v, style: theme.textTheme.bodyMedium)),
            ]),
          );
        },
      );
}
