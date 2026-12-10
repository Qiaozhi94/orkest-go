// 设置页的「语音」分区（AG-12，FR-011，NFR-004）：识别方式四档、本机识别模型（大小、下载 / 进度 / 取消 / 删除，逐个文件校验
// sha256）、DeepSeek API Key（只存本机安全存储、只用于云端识别；只显示「已保存 / 未填」，从不回显）。只有语音输入，没有朗读。
import 'package:dsh_app/ui/common/app_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/settings/settings_widgets.dart';
import '../../app/services.dart';
import '../../voice/voice_input.dart';
import '../../voice/voice_seams.dart';
import '../../voice/voice_settings.dart';
import '../widgets/framed_page.dart';

class VoiceSettingsSection extends ConsumerStatefulWidget {
  const VoiceSettingsSection({super.key});

  @override
  ConsumerState<VoiceSettingsSection> createState() => _VoiceSettingsSectionState();
}

class _VoiceSettingsSectionState extends ConsumerState<VoiceSettingsSection> {
  @override
  void initState() {
    super.initState();
    ref.read(voiceInputProvider).ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(voiceSettingsProvider);
    final local = ref.watch(servicesProvider).voice.local;
    final managed = local is ManagedVoiceModel ? local : null;
    return ListenableBuilder(
      listenable: Listenable.merge([settings, ?managed]),
      // dsh-go 设置的一组（T063）：识别方式用胶囊选，模型与 Key 是设置行。
      builder: (context, _) => SettingsSection(title: '语音', children: [
        SettingsTile(title: '识别方式', subtitle: voiceModeHints[settings.mode]!),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: CapsuleRow<VoiceMode>(
            key: const Key('voice-mode'),
            items: VoiceMode.values,
            selected: settings.mode,
            label: (m) => voiceModeLabels[m]!,
            onSelected: settings.setMode,
          ),
        ),
        _ModelTile(local: local, managed: managed),
        SettingsTile(
          key: const Key('voice-api-key'),
          title: 'DeepSeek API Key',
          subtitle: settings.hasKey ? '已保存 · 只存在本机安全存储，只用于云端识别' : '未填 · 只在选「云端」时需要；只存在本机安全存储',
          onTap: () => _editKey(context, settings),
        ),
      ]),
    );
  }

  Future<void> _editKey(BuildContext context, VoiceSettings settings) async {
    final action = await showAppDialog<(String, String)>(context: context, builder: (_) => _KeyDialog(saved: settings.hasKey));
    switch (action) {
      case ('save', final text):
        await settings.saveKey(text);
      case ('delete', _):
        await settings.deleteKey();
    }
  }
}

/// 填 Key 的对话框（自己持有输入框控制器：退场动画结束前它还在用）。结果：('save', 文本) / ('delete', '') / null。
class _KeyDialog extends StatefulWidget {
  const _KeyDialog({required this.saved});
  final bool saved;
  @override
  State<_KeyDialog> createState() => _KeyDialogState();
}

class _KeyDialogState extends State<_KeyDialog> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('DeepSeek API Key'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.saved ? '已保存一把 Key（不显示）。填新的会替换它。' : '只用于云端语音识别，存在本机安全存储里，不上传给 Host。'),
          const SizedBox(height: 8),
          TextField(
            key: const Key('voice-api-key-field'),
            controller: _field,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(hintText: 'sk-…'),
          ),
        ]),
        actions: [
          if (widget.saved) TextButton(onPressed: () => Navigator.of(context).pop(('delete', '')), child: const Text('删除')),
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(context).pop(('save', _field.text)), child: const Text('保存')),
        ],
      );
}

class _ModelTile extends StatelessWidget {
  const _ModelTile({required this.local, required this.managed});
  final LocalVoiceModel local;
  final ManagedVoiceModel? managed;

  @override
  Widget build(BuildContext context) {
    final m = managed;
    final size = local.sizeBytes > 0 ? formatMegabytes(local.sizeBytes) : null;
    final progress = m?.progress;
    final String subtitle;
    Widget? trailing;
    if (progress != null) {
      final pct = progress.total <= 0 ? 0.0 : progress.done / progress.total;
      subtitle = progress.verifying
          ? '校验 sha256…'
          : '正在下载 ${(pct * 100).clamp(0, 100).toStringAsFixed(0)}% · ${formatMegabytes(progress.done)} / ${formatMegabytes(progress.total)}';
      trailing = TextButton(key: const Key('voice-model-cancel'), onPressed: m!.cancelDownload, child: const Text('取消'));
    } else if (local.ready) {
      subtitle = '已下载${size == null ? '' : ' · $size'} · 离线可用';
      if (m != null) trailing = TextButton(key: const Key('voice-model-delete'), onPressed: () => _confirmDelete(context, m), child: const Text('删除'));
    } else {
      subtitle = '未下载${size == null ? '' : ' · $size'} · 首次下载后离线可用，逐个文件校验 sha256';
      if (m != null) trailing = FilledButton.tonal(key: const Key('voice-model-download'), onPressed: m.download, child: const Text('下载'));
    }
    return SettingsTile(
      key: const Key('voice-model'),
      title: '本机识别模型',
      subtitle: [subtitle, if (m?.problem != null) m!.problem!].join('\n'),
      trailing: trailing,
    );
  }

  Future<void> _confirmDelete(BuildContext context, ManagedVoiceModel m) async {
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('删除本机识别模型？'),
        content: const Text('删除后「本机模型」不可用，「自动」改用系统听写；需要时可重新下载。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(d).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(d).pop(true), child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) await m.delete();
  }
}
