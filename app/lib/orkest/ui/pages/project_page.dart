// 项目面（AG-16，F044 T036，spec FR-015 / US-008 / AC-019）：web `views/project/` 的只读部分。
//
// 项目列表（`listProjects({includeArchived: true})` 后在本机按状态筛，与 web 一致；「已归档」切换）→ 项目详情「文件 / 改动」两页：
// 仓库根取主仓库 + 参考仓（`listRepos`）；文件页 `listProjectDir` 逐级浏览（截断标「已截断」）、`readProjectFile` 预览文本；
// 改动页 `projectGitStatus` 列未提交改动、`projectFileDiff` 看单个文件的 diff。`not_a_repo` / `git_unavailable` / `timeout` /
// `too_large` / `binary` / `path_outside_root` 是预期状态，按原因显示、不当连接故障。
// 只读（Q-011）：没有新建 / 编辑 / 归档项目、加减仓库的入口，本文件不调用任何项目写方法。
import 'package:flutter/material.dart';

import '../../../ui/common/list_page_row.dart';
import '../../../ui/theme/app_icons.dart';
import '../../api/orkest_api.dart';
import '../../api/remote_channel.dart';
import '../../state/connection_machine.dart';
import '../../state/host_registry.dart';
import '../adaptive/nav_scope.dart';
import '../adaptive/nav_state.dart';
import '../format/project.dart';
import '../navigation.dart';
import '../style.dart';
import '../widgets/framed_page.dart';

// ---------------------------------------------------------------- 一次只读调用

sealed class Load<T> {
  const Load();
}

final class Loading<T> extends Load<T> {
  const Loading();
}

final class Loaded<T> extends Load<T> {
  const Loaded(this.value);
  final T value;
}

/// Host 的结构化拒绝（含预期状态）。
final class Refused<T> extends Load<T> {
  const Refused(this.rejection);
  final Rejection rejection;
}

/// 没发出去 / 连接或接口故障。
final class Failed<T> extends Load<T> {
  const Failed(this.error);
  final Object error;

  /// Host 上没有这个方法（旧 Host / 命名空间缺失）或接口对不上。
  bool get contract => error is ContractFailure;
  String get text => switch (error) {
        NotLive() => '没有连上 Host',
        ContractFailure(:final detail) => 'Host 的接口与这版 App 对不上：$detail',
        RemoteFailure(:final detail) => '读取失败：$detail',
        _ => '读取失败：$error',
      };
}

/// 一次只读调用：连上即读；失败后等下一次连上再读一次（不轮询）。
class ReadOnce<T> extends ChangeNotifier {
  ReadOnce(this.slot, this._read) {
    slot.state.addListener(_onState);
    _onState();
  }

  final HostSlot slot;
  final Future<Outcome<T>> Function(OrkestApi api) _read;
  Load<T> value = const Loading();
  bool _running = false;
  bool _started = false;
  bool _disposed = false;

  void _onState() {
    if (slot.state.value is! Live || _running) return;
    if (!_started || value is Failed<T>) run();
  }

  Future<void> run() async {
    _started = true;
    _running = true;
    if (value is! Loading<T>) {
      value = Loading<T>();
      _notify();
    }
    Load<T> next;
    try {
      next = switch (await slot.call(_read)) {
        Ok(:final value) => Loaded(value),
        Rejected(:final rejection) => Refused(rejection),
      };
    } on Object catch (e) {
      next = Failed(e);
    }
    _running = false;
    value = next;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    slot.state.removeListener(_onState);
    super.dispose();
  }
}

/// 预期拒绝的整块说明（不是错误）。
class ReasonView extends StatelessWidget {
  const ReasonView(this.rejection, {super.key});
  final Rejection rejection;
  @override
  Widget build(BuildContext context) {
    final r = expectedRejectionOf(rejection.code);
    final theme = Theme.of(context);
    return Padding(
      key: ValueKey('reason-${rejection.code}'),
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(r == null ? AppIcons.blocked : AppIcons.info, size: 28, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(height: 8),
        Text(r?.title ?? rejection.message, textAlign: TextAlign.center, style: theme.textTheme.titleSmall),
        if (r != null) Text(r.hint, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
      ]),
    );
  }
}

class _FailedView extends StatelessWidget {
  const _FailedView(this.failed, {required this.onRetry, this.unavailable});
  final Failed<Object?> failed;
  final VoidCallback onRetry;
  final String? unavailable;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(failed.contract && unavailable != null ? unavailable! : failed.text,
              key: const Key('read-failed'), textAlign: TextAlign.center, style: const TextStyle(color: AgColors.danger)),
          if (failed.contract && unavailable != null) Text(failed.text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ]),
      );
}

Widget _loadingView([String text = '正在读取…']) => Padding(
      padding: const EdgeInsets.all(24),
      child: Center(child: Text(text)),
    );

// ---------------------------------------------------------------- 项目列表

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({super.key, required this.slot});
  final HostSlot slot;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  late ReadOnce<List<ProjectView>> _list = _open();
  bool _archived = false;

  ReadOnce<List<ProjectView>> _open() => ReadOnce(widget.slot, (api) => api.listProjects(includeArchived: true));

  @override
  void didUpdateWidget(ProjectsPage old) {
    super.didUpdateWidget(old);
    if (old.slot != widget.slot) {
      _list.dispose();
      _list = _open();
    }
  }

  @override
  void dispose() {
    _list.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _list,
        builder: (context, _) {
          final theme = Theme.of(context);
          final v = _list.value;
          final all = v is Loaded<List<ProjectView>> ? v.value : const <ProjectView>[];
          final rows = all.where((p) => (p.state == 'archived') == _archived).toList();
          return ListView(key: const Key('project-list'), padding: const EdgeInsets.fromLTRB(12, 4, 12, 24), children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 0, 6),
              child: Row(children: [
                Expanded(
                  child: Text('${_archived ? ProjectCopy.archived : ProjectCopy.title} · ${rows.length}', key: const Key('project-count'), style: theme.textTheme.labelLarge),
                ),
                Text(ProjectCopy.readOnly, style: theme.textTheme.bodySmall),
                TextButton(
                  key: const Key('project-archived-toggle'),
                  onPressed: () => setState(() => _archived = !_archived),
                  child: Text(_archived ? ProjectCopy.back : ProjectCopy.archived),
                ),
              ]),
            ),
            switch (v) {
              Loading() => _loadingView(ProjectCopy.loading),
              Failed() => _FailedView(v, onRetry: _list.run, unavailable: ProjectCopy.unavailable),
              Refused(:final rejection) => ReasonView(rejection),
              Loaded() when rows.isEmpty => Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(children: [
                    Text(_archived ? ProjectCopy.emptyArchived : ProjectCopy.empty, style: theme.textTheme.titleSmall),
                    if (!_archived) Text(ProjectCopy.emptyHint, style: theme.textTheme.bodySmall),
                  ]),
                ),
              // F044 T063：dsh-go 的卡片行（ListPageCard / ListPageRow），不用 Material 的 Card / ListTile。
              Loaded() => ListPageCard(
                  margin: EdgeInsets.zero,
                  children: [
                    for (final p in rows)
                      ListPageRow(
                        key: ValueKey('project-${p.projectId}'),
                        icon: AppIcons.folder,
                        title: p.title,
                        subtitle: _subtitleOf(p),
                        chevron: true,
                        onTap: () => openDetail(context, Surface.project, ProjectSelection(p.json),
                            fallback: () => ProjectDetailPage(slot: widget.slot, project: p)),
                      ),
                  ],
                ),
            },
            Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 0), child: Text(ProjectCopy.readOnlyNote, style: theme.textTheme.bodySmall)),
          ]);
        },
      );
}

/// web `projectSubtitleOf`。
String _subtitleOf(ProjectView p) {
  final path = p.primary?['resolved_path'] as String?;
  return path == null || path.isEmpty ? ProjectCopy.noPrimary : homeShortOf(path);
}

// ---------------------------------------------------------------- 项目详情

/// 一个仓库根（主仓库在前，参考仓在后；已移除的不列）。
class RepoRoot {
  const RepoRoot({required this.repoId, required this.name, required this.path, required this.primary, required this.missing});
  final String repoId;
  final String name;
  final String path;
  final bool primary;
  final bool missing;
}

List<RepoRoot> rootsOf(List<ProjectRepoView> repos) {
  final live = repos.where((r) => r.removedAt == null).toList();
  RepoRoot of(ProjectRepoView r) =>
      RepoRoot(repoId: r.repoId, name: r.displayName, path: r.resolvedPath, primary: r.role == 'primary', missing: r.status == 'missing');
  return [...live.where((r) => r.role == 'primary').map(of), ...live.where((r) => r.role != 'primary').map(of)];
}

class ProjectDetailPage extends StatefulWidget {
  const ProjectDetailPage({super.key, required this.slot, required this.project});
  final HostSlot slot;
  final ProjectView project;

  @override
  State<ProjectDetailPage> createState() => _ProjectDetailPageState();
}

class _ProjectDetailPageState extends State<ProjectDetailPage> {
  late final ReadOnce<List<ProjectRepoView>> _repos = ReadOnce(widget.slot, (api) => api.listRepos(widget.project.projectId));
  String _tab = 'files';
  String? _repoId;

  @override
  void dispose() {
    _repos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FramedPage(
        title: widget.project.title,
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text('项目 · ${ProjectCopy.readOnly}', style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(child: ListenableBuilder(
          listenable: _repos,
          builder: (context, _) {
            final v = _repos.value;
            if (v is Loading<List<ProjectRepoView>>) return _loadingView();
            if (v is Failed<List<ProjectRepoView>>) return _FailedView(v, onRetry: _repos.run);
            if (v is Refused<List<ProjectRepoView>>) return ReasonView(v.rejection);
            final roots = rootsOf((v as Loaded<List<ProjectRepoView>>).value);
            if (roots.isEmpty) return const Center(child: Text(ProjectCopy.noPrimary));
            final root = roots.firstWhere((r) => r.repoId == _repoId, orElse: () => roots.first);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // 「文件 / 改动」与仓库根都是 dsh-go 抽屉筛选那样的胶囊；放不下时换行，不横向滚动。
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: CapsuleRow<String>(
                  key: const Key('project-tabs'),
                  items: const ['files', 'changes'],
                  selected: _tab,
                  label: (t) => t == 'files' ? ProjectCopy.tabFiles : ProjectCopy.tabChanges,
                  onSelected: (t) => setState(() => _tab = t),
                ),
              ),
              if (roots.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: CapsuleRow<RepoRoot>(
                    items: roots,
                    selected: root,
                    keyOf: (r) => ValueKey('root-${r.repoId}'),
                    label: (r) => '${r.name} · ${r.primary ? ProjectCopy.primary : ProjectCopy.reference}',
                    onSelected: (r) => setState(() => _repoId = r.repoId),
                  ),
                ),
              Expanded(
                child: _tab == 'files'
                    ? FilesView(key: ValueKey('files-${root.repoId}'), slot: widget.slot, projectId: widget.project.projectId, root: root)
                    : ChangesView(key: ValueKey('changes-${root.repoId}'), slot: widget.slot, projectId: widget.project.projectId, root: root),
              ),
            ]);
          },
        )),
        ]),
      );
}

// ---------------------------------------------------------------- 文件页：逐级浏览

class FilesView extends StatefulWidget {
  const FilesView({super.key, required this.slot, required this.projectId, required this.root});
  final HostSlot slot;
  final String projectId;
  final RepoRoot root;

  @override
  State<FilesView> createState() => _FilesViewState();
}

class _FilesViewState extends State<FilesView> {
  final _dirs = <String, ReadOnce<ProjectDirListing>>{};
  String _path = '';
  bool _showHidden = false;

  ReadOnce<ProjectDirListing> _dir(String path) => _dirs.putIfAbsent(
      path, () => ReadOnce(widget.slot, (api) => api.listProjectDir({'projectId': widget.projectId, 'repoId': widget.root.repoId, 'path': path})));

  String get _parent => _path.contains('/') ? _path.substring(0, _path.lastIndexOf('/')) : '';

  @override
  void dispose() {
    for (final d in _dirs.values) {
      d.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dir = _dir(_path);
    final theme = Theme.of(context);
    return PopScope(
      canPop: _path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _path.isNotEmpty) setState(() => _path = _parent);
      },
      child: ListenableBuilder(
        listenable: dir,
        builder: (context, _) {
          final v = dir.value;
          final shown = '${homeShortOf(widget.root.path)}${_path.isEmpty ? '' : '/$_path'}';
          return ListView(key: const Key('files-list'), padding: const EdgeInsets.fromLTRB(12, 4, 12, 24), children: [
            Row(children: [
              Expanded(child: Text(shown, key: const Key('files-path'), style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'))),
              if (_path.isNotEmpty)
                TextButton(key: const Key('dir-up'), onPressed: () => setState(() => _path = _parent), child: const Text(ProjectCopy.up))
              else
                Text(widget.root.primary ? ProjectCopy.primary : ProjectCopy.reference, style: theme.textTheme.bodySmall),
              IconButton(
                key: const Key('show-hidden'),
                tooltip: ProjectCopy.showHidden,
                isSelected: _showHidden,
                icon: const Icon(AppIcons.preview, size: 18),
                selectedIcon: const Icon(AppIcons.preview, size: 18),
                onPressed: () => setState(() => _showHidden = !_showHidden),
              ),
            ]),
            if (widget.root.missing) const Text(ProjectCopy.missing, style: TextStyle(color: AgColors.warning)),
            switch (v) {
              Loading() => _loadingView('正在读取目录…'),
              Failed() => _FailedView(v, onRetry: dir.run),
              Refused(:final rejection) => ReasonView(rejection),
              Loaded(:final value) => _entries(context, value),
            },
          ]);
        },
      ),
    );
  }

  Widget _entries(BuildContext context, ProjectDirListing listing) {
    final visible = listing.entries.where((e) => treeEntryVisible(e, showHidden: _showHidden)).toList();
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (visible.isEmpty)
        const Padding(padding: EdgeInsets.all(24), child: Center(child: Text(ProjectCopy.emptyDir)))
      else
        ListPageCard(margin: EdgeInsets.zero, children: [
          for (final e in visible) _entryTile(context, e),
        ]),
      if (listing.truncated)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Text(ProjectCopy.truncated, key: const Key('dir-truncated'), style: theme.textTheme.bodySmall?.copyWith(color: AgColors.warning)),
        ),
    ]);
  }

  Widget _entryTile(BuildContext context, ProjectDirEntry e) {
    final facts = linkFactsOf(e);
    final isDir = e.kind == 'directory';
    return ListPageRow(
      key: ValueKey('entry-${e.path}'),
      icon: isDir ? AppIcons.folder : AppIcons.file,
      title: e.name,
      subtitle: facts.hint,
      chevron: isDir && facts.openable,
      onTap: !facts.openable
          ? null
          : isDir
              ? () => setState(() => _path = e.path)
              : () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => FilePreviewPage(slot: widget.slot, projectId: widget.projectId, repoId: widget.root.repoId, path: e.path),
                  )),
    );
  }
}

class FilePreviewPage extends StatefulWidget {
  const FilePreviewPage({super.key, required this.slot, required this.projectId, required this.repoId, required this.path});
  final HostSlot slot;
  final String projectId;
  final String repoId;
  final String path;

  @override
  State<FilePreviewPage> createState() => _FilePreviewPageState();
}

class _FilePreviewPageState extends State<FilePreviewPage> {
  late final ReadOnce<ProjectFileContent> _file =
      ReadOnce(widget.slot, (api) => api.readProjectFile({'projectId': widget.projectId, 'repoId': widget.repoId, 'path': widget.path}));

  @override
  void dispose() {
    _file.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FramedPage(
        title: widget.path.split('/').last,
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _PathTitle(widget.path, sub: ProjectCopy.readOnly),
          Expanded(
            child: ListenableBuilder(
              listenable: _file,
              builder: (context, _) => switch (_file.value) {
                Loading() => _loadingView('正在读取文件…'),
                final Failed<ProjectFileContent> f => _FailedView(f, onRetry: _file.run),
                Refused(:final rejection) => Center(child: ReasonView(rejection)),
                Loaded(:final value) => CodeView(key: const Key('file-preview'), rows: codeRowsOf(value.content)),
              },
            ),
          ),
        ]),
      );
}

// ---------------------------------------------------------------- 改动页

class ChangesView extends StatefulWidget {
  const ChangesView({super.key, required this.slot, required this.projectId, required this.root});
  final HostSlot slot;
  final String projectId;
  final RepoRoot root;

  @override
  State<ChangesView> createState() => _ChangesViewState();
}

class _ChangesViewState extends State<ChangesView> {
  late final ReadOnce<ProjectGitStatus> _git =
      ReadOnce(widget.slot, (api) => api.projectGitStatus({'projectId': widget.projectId, 'repoId': widget.root.repoId}));

  @override
  void dispose() {
    _git.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _git,
        builder: (context, _) {
          final theme = Theme.of(context);
          final v = _git.value;
          return ListView(key: const Key('changes-list'), padding: const EdgeInsets.fromLTRB(12, 4, 12, 24), children: [
            switch (v) {
              Loading() => _loadingView('正在读取改动…'),
              Failed() => _FailedView(v, onRetry: _git.run),
              Refused(:final rejection) => ReasonView(rejection),
              Loaded(:final value) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
                    child: Row(children: [
                      Expanded(child: Text('未提交的改动 · ${value.count}', key: const Key('changes-count'), style: theme.textTheme.labelLarge)),
                      Text(gitHeadOf(value), key: const Key('changes-branch'), style: theme.textTheme.bodySmall),
                    ]),
                  ),
                  if (value.changed.isEmpty)
                    const Padding(padding: EdgeInsets.all(24), child: Center(child: Text(ProjectCopy.noChanges)))
                  else
                    ListPageCard(margin: EdgeInsets.zero, children: [
                      for (final c in value.changed) _changeTile(context, c['path'] as String, c['kind'] as String),
                    ]),
                  if (value.truncated)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                      child: Text(ProjectCopy.changesTruncated, style: theme.textTheme.bodySmall?.copyWith(color: AgColors.warning)),
                    ),
                ]),
            },
          ]);
        },
      );

  Widget _changeTile(BuildContext context, String path, String kind) {
    final name = path.split('/').last;
    final tone = kind == 'added' || kind == 'untracked'
        ? AgColors.success
        : kind == 'deleted'
            ? AgColors.danger
            : AgColors.warning;
    return ListPageRow(
      key: ValueKey('change-$path'),
      icon: AppIcons.file,
      title: name,
      subtitle: path,
      chevron: true,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
        child: Text(changeKindText[kind] ?? kind, style: TextStyle(color: tone, fontSize: 12)),
      ),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DiffPage(slot: widget.slot, projectId: widget.projectId, repoId: widget.root.repoId, path: path, kind: kind),
      )),
    );
  }
}

/// 单个文件的 diff：当前正文按行，`+` 新增、`~` 修改（下方一行写修改前原文）、`−` 删除；已删除的文件只有删除块。
class DiffPage extends StatefulWidget {
  const DiffPage({super.key, required this.slot, required this.projectId, required this.repoId, required this.path, required this.kind});
  final HostSlot slot;
  final String projectId;
  final String repoId;
  final String path;
  final String kind;

  @override
  State<DiffPage> createState() => _DiffPageState();
}

class _DiffPageState extends State<DiffPage> {
  Map<String, Object?> get _input => {'projectId': widget.projectId, 'repoId': widget.repoId, 'path': widget.path};
  late final ReadOnce<ProjectFileDiffView> _diff = ReadOnce(widget.slot, (api) => api.projectFileDiff(_input));
  late final ReadOnce<ProjectFileContent>? _file = widget.kind == 'deleted' ? null : ReadOnce(widget.slot, (api) => api.readProjectFile(_input));

  @override
  void dispose() {
    _diff.dispose();
    _file?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FramedPage(
        title: widget.path.split('/').last,
        body: ListenableBuilder(
          listenable: Listenable.merge([_diff, ?_file]),
          builder: (context, _) {
            final d = _diff.value;
            final f = _file?.value;
            if (d is Refused<ProjectFileDiffView>) return Center(child: ReasonView(d.rejection));
            if (f is Refused<ProjectFileContent>) return Center(child: ReasonView(f.rejection));
            if (d is Failed<ProjectFileDiffView>) return _FailedView(d, onRetry: _diff.run);
            if (f is Failed<ProjectFileContent>) return _FailedView(f, onRetry: _file!.run);
            if (d is! Loaded<ProjectFileDiffView> || (f != null && f is! Loaded<ProjectFileContent>)) return _loadingView('正在读取改动…');
            final diff = d.value;
            final rows = f == null ? deletedRowsOf(diff) : codeRowsOf((f as Loaded<ProjectFileContent>).value.content, diff);
            final summary = diffSummaryOf(diff);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _PathTitle(widget.path, sub: changeKindText[widget.kind] ?? widget.kind),
              if (summary != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Text(summary, key: const Key('diff-summary'), style: Theme.of(context).textTheme.bodySmall),
                ),
              Expanded(child: CodeView(key: const Key('diff-view'), rows: rows)),
            ]);
          },
        ),
      );
}

class _PathTitle extends StatelessWidget {
  const _PathTitle(this.path, {required this.sub});
  final String path;
  final String sub;
  @override
  Widget build(BuildContext context) => Padding(
        // 文件名在顶栏正中；这里一行写完整路径与「只读 / 修改」。
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text('$path · $sub', key: const Key('path-title'), overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
      );
}

/// 等宽正文：行号 + 标记列 + 正文。标记：`+` 新增（绿）、`~` 修改（琥珀，下一行写「修改前：…」）、`−` 删除（红）。
class CodeView extends StatelessWidget {
  const CodeView({super.key, required this.rows});
  final List<CodeRow> rows;

  static List<({String n, String mark, String text, Color? color, Key key})> linesOf(List<CodeRow> rows) {
    final out = <({String n, String mark, String text, Color? color, Key key})>[];
    for (final r in rows) {
      switch (r) {
        case CodeLine(:final n, :final text, :final diff, :final before):
          final mark = diff == 'add' ? '+' : diff == 'mod' ? '~' : ' ';
          final color = diff == 'add' ? AgColors.success : diff == 'mod' ? AgColors.warning : null;
          out.add((n: '$n', mark: mark, text: text, color: color, key: ValueKey('line-$n')));
          if (diff == 'mod' && before != null) out.add((n: '', mark: ' ', text: '修改前：$before', color: AgColors.danger, key: ValueKey('before-$n')));
        case CodeDeleted(:final afterLine):
          for (final (i, t) in r.lines.indexed) {
            out.add((n: '', mark: '−', text: t, color: AgColors.danger, key: ValueKey('del-$afterLine-$i')));
          }
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final lines = linesOf(rows);
    final base = Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.4);
    final faint = base?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 4, 12, 24),
      itemCount: lines.length,
      itemBuilder: (context, i) {
        final l = lines[i];
        return Container(
          key: l.key,
          color: l.color?.withValues(alpha: 0.10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 40, child: Text(l.n, textAlign: TextAlign.right, style: faint)),
            SizedBox(width: 18, child: Text(l.mark, textAlign: TextAlign.center, style: base?.copyWith(color: l.color, fontWeight: FontWeight.w600))),
            Expanded(child: Text(l.text, style: base?.copyWith(color: l.mark == ' ' && l.n.isEmpty ? l.color : null))),
          ]),
        );
      },
    );
  }
}
