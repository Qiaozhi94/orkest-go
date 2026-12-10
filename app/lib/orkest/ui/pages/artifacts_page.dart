// 产物页（AG-10，F044 T021，FR-007）：从 Room 顶栏「产物」进入。列表一行一个产物（类别 · 成员 · rN 时刻、标题、大小）；
// 点开看当前版本：图片预览、文本可读（服务端截断 2 MiB 时标「已截断」）、其余不预览；「下载」存到系统「下载」目录，
// 超过 8 MiB 不下载。插件没装或未就绪显示「Host 未启用产物插件」，不显示为空列表。
import 'package:flutter/material.dart';

import '../../../ui/common/list_page_row.dart';
import '../../../ui/theme/app_icons.dart';
import '../../state/artifacts.dart';
import '../../api/dto.g.dart';
import '../style.dart';
import '../widgets/framed_page.dart';

typedef MemberOfDispatch = String? Function(String dispatchId);

String _hhmm(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

String _fileName(String path) => path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? path;

String _byline(RevisionView r, MemberOfDispatch? memberOf) {
  final who = r.source == 'user_registered' ? '你登记的' : (memberOf?.call(r.dispatchId) ?? '成员');
  return '$who · r${r.rev.toInt()} ${_hhmm(r.createdAt)}'.trim();
}

class ArtifactsPage extends StatefulWidget {
  const ArtifactsPage({super.key, required this.model, this.subtitle, this.memberOf});
  final ArtifactsModel model;
  final String? subtitle;
  final MemberOfDispatch? memberOf;

  @override
  State<ArtifactsPage> createState() => _ArtifactsPageState();
}

class _ArtifactsPageState extends State<ArtifactsPage> {
  ArtifactsModel get m => widget.model;

  @override
  void initState() {
    super.initState();
    m.load();
  }

  @override
  void dispose() {
    m.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: m,
        // F044 T063：dsh-go 的二级页（玻璃返回键、标题居中），任务名写在标题下一行。
        builder: (context, _) => FramedPage(
          title: '产物',
          body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.subtitle != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(widget.subtitle!, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
            ),
          Expanded(child: switch (m.state) {
            ArtifactsLoading() => const Center(child: CircularProgressIndicator()),
            ArtifactsPluginOff() => const _Notice(
                key: Key('artifacts-plugin-off'),
                title: pluginOffText,
                body: '在桌面的插件面板启用 Artifact 后，这里会列出任务登记的产物',
              ),
            ArtifactsFailed(:final reason) => _Notice(
                key: const Key('artifacts-failed'),
                title: '读不出产物',
                body: reason,
                action: TextButton(onPressed: m.load, child: const Text('重试')),
              ),
            ArtifactsLoaded(:final artifacts) when artifacts.isEmpty => const _Notice(
                key: Key('artifacts-empty'),
                title: '这个任务还没有登记产物',
                body: '成员交付或你在桌面登记的文件会出现在这里',
              ),
            ArtifactsLoaded(:final artifacts) => ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  ListPageCard(margin: EdgeInsets.zero, children: [
                    for (final a in artifacts) _ArtifactCard(model: m, artifact: a, memberOf: widget.memberOf),
                  ]),
                ],
              ),
          }),
          ]),
        ),
      );
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.title, required this.body, this.action});
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(AppIcons.artifacts, size: 30),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(body, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
            if (action != null) ...[const SizedBox(height: 8), action!],
          ]),
        ),
      );
}

class _ArtifactCard extends StatelessWidget {
  const _ArtifactCard({required this.model, required this.artifact, this.memberOf});
  final ArtifactsModel model;
  final ArtifactView artifact;
  final MemberOfDispatch? memberOf;

  @override
  Widget build(BuildContext context) {
    final r = model.currentOf(artifact);
    final kind = kindOfPath(r.path);
    final over = r.bytes > artifactDownloadLimit;
    final retired = artifact.state == 'retired';
    // 卡片里的一行（与 dsh-go ListPageRow 同样的边距），标题上一行写种类与署名。
    return InkWell(
        key: Key('artifact-${artifact.id}'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ArtifactDetailPage(model: model, artifact: artifact, memberOf: memberOf),
        )),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(kindLabel(kind), style: Theme.of(context).textTheme.labelMedium?.copyWith(color: AgColors.seed)),
              const SizedBox(width: 8),
              Expanded(child: Text(_byline(r, memberOf), style: Theme.of(context).textTheme.bodySmall, overflow: TextOverflow.ellipsis)),
              if (retired) Text('已退役', style: Theme.of(context).textTheme.bodySmall),
            ]),
            const SizedBox(height: 4),
            Text(artifact.title.isEmpty ? _fileName(artifact.path) : artifact.title, style: Theme.of(context).textTheme.bodyLarge),
            const SizedBox(height: 2),
            Text(
              over ? '${sizeText(r.bytes)} > 8 MiB 下载上限 · 桌面下载' : sizeText(r.bytes),
              key: Key('artifact-meta-${artifact.id}'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: over ? AgColors.warning : null),
            ),
          ]),
        ),
    );
  }
}

class ArtifactDetailPage extends StatefulWidget {
  const ArtifactDetailPage({super.key, required this.model, required this.artifact, this.memberOf});
  final ArtifactsModel model;
  final ArtifactView artifact;
  final MemberOfDispatch? memberOf;

  @override
  State<ArtifactDetailPage> createState() => _ArtifactDetailPageState();
}

class _ArtifactDetailPageState extends State<ArtifactDetailPage> {
  late RevisionView _rev = widget.model.currentOf(widget.artifact);

  @override
  void initState() {
    super.initState();
    widget.model.preview(_rev);
  }

  void _pick(RevisionView r) {
    setState(() => _rev = r);
    widget.model.preview(r);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.model;
    final a = widget.artifact;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final p = m.previews[_rev.ref];
        final note = m.downloadNotes[_rev.ref];
        final over = _rev.bytes > artifactDownloadLimit;
        return FramedPage(
          title: a.title.isEmpty ? _fileName(a.path) : a.title,
          body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
            Text('${_byline(_rev, widget.memberOf)} · ${_rev.path}', style: Theme.of(context).textTheme.bodySmall),
            if (a.revisions.length > 1) ...[
              const SizedBox(height: 8),
              CapsuleRow<RevisionView>(
                items: a.revisions.reversed.toList(),
                selected: a.revisions.firstWhere((r) => r.ref == _rev.ref, orElse: () => _rev),
                keyOf: (r) => Key('rev-${r.rev.toInt()}'),
                label: (r) => 'r${r.rev.toInt()}',
                onSelected: _pick,
              ),
            ],
            const SizedBox(height: 12),
            switch (p) {
              null || PreviewLoading() => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
              PreviewImage(:final bytes) => InteractiveViewer(child: Image.memory(bytes, key: const Key('artifact-image'), fit: BoxFit.contain)),
              PreviewText(:final text, :final truncated, :final bytes) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    truncated ? '已截断（只显示前 2 MiB）' : '文本完整 · ${sizeText(bytes)}',
                    key: const Key('artifact-text-state'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: truncated ? AgColors.warning : null),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
                    child: SelectableText(text, key: const Key('artifact-text'), style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
                  ),
                ]),
              PreviewNone(:final reason) => Text(reason, key: const Key('artifact-no-preview')),
            },
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('artifact-download'),
              onPressed: m.downloading(_rev) ? null : () => m.download(_rev, _fileName(_rev.path)),
              icon: const Icon(AppIcons.download),
              label: const Text('下载'),
            ),
            if (note != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(note, key: const Key('artifact-download-note')))
            else if (over)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('${sizeText(_rev.bytes)}，超过 8 MiB 下载上限', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AgColors.warning)),
              ),
          ]),
        );
      },
    );
  }
}
