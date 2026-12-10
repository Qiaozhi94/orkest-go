// 项目面的纯写法（F044 T036，spec FR-015）：移植自 Orkest web `views/project/project-model.ts` / `project-git-model.ts`
// 与 `runtime-model.ts` 的 `homeShortOf`（只取只读面用得到的部分），以及预期拒绝的原因文案（design §2「项目面」）。
import '../../api/orkest_api.dart';

/// web `homeShortOf`：家目录写成 `~`（只认 Linux / macOS 的家目录形态与 root）。
String homeShortOf(String path) => path.replaceFirst(RegExp(r'^(?:/home/[^/]+|/Users/[^/]+|/root)(?=/|$)'), '~');

/// 项目面的文案（web `PROJECT_COPY` 的只读部分 + 手机自己的说明）。
abstract final class ProjectCopy {
  static const title = '项目';
  static const archived = '已归档';
  static const back = '返回';
  static const readOnly = '只读';
  static const loading = '正在读取项目…';
  static const unavailable = '项目服务不可用，读不到项目。';
  static const empty = '还没有项目';
  static const emptyHint = '在桌面新建项目后，这里会列出来';
  static const emptyArchived = '没有已归档的项目';
  static const readOnlyNote = '项目面只做展示；新建、编辑、归档项目与加减仓库在桌面做。';
  static const noPrimary = '代码目录未绑定';
  static const tabFiles = '文件';
  static const tabChanges = '改动';
  static const primary = '主仓库';
  static const reference = '参考仓';
  static const missing = '路径不存在';
  static const up = '← 上一级';
  static const emptyDir = '空目录';
  static const truncated = '已截断：文件太多，只列出了前面一部分';
  static const showHidden = '显示隐藏';
  static const linkOutside = '指向项目目录之外，不能打开';
  static const linkBroken = '链接已断开';
  static const linkDirectory = '指向目录的链接不展开';
  static const noChanges = '没有改动';
  static const changesTruncated = '改动太多，只列出了前面一部分';
  static const unborn = '尚无提交';
  static const detached = '分离的 HEAD';
  static const above = '（仓库在上级目录）';
}

/// 预期拒绝的原因（不是连接故障，按原因显示）：标题 + 说明。null = 不是预期拒绝，照写 Host 给的 message。
({String title, String hint})? expectedRejectionOf(String code) => switch (code) {
      'not_a_repo' => (title: '不是 git 仓库', hint: '这个项目的目录没有 git，所以没有改动列表'),
      'git_unavailable' => (title: 'Host 上没有 git', hint: '装上 git 后这里才能列出改动'),
      'timeout' => (title: 'git 读取超时', hint: '仓库太大或 Host 正忙，稍后再试'),
      'too_large' => (title: '文件超过 1 MiB，请在桌面查看', hint: '手机上不预览大文件'),
      'binary' => (title: '二进制文件，不预览', hint: '请在桌面查看'),
      'path_outside_root' => (title: ProjectCopy.linkOutside, hint: '这个路径不在项目目录内，或不提供查看'),
      _ => null,
    };

/// web `treeEntryVisible`：默认不列 `node_modules` 与 `.` 开头的目录（含指向目录的链接），`.git` 始终不列。
bool treeEntryVisible(ProjectDirEntry entry, {required bool showHidden}) {
  if (entry.name == '.git') return false;
  final isDir = entry.kind == 'directory' || (entry.kind == 'symlink' && entry.link == 'directory');
  return showHidden || !isDir || (entry.name != 'node_modules' && !entry.name.startsWith('.'));
}

/// web `linkFacts`：符号链接能不能打开、不能时为什么。
({bool openable, String? hint}) linkFactsOf(ProjectDirEntry entry) {
  if (entry.kind == 'directory' || entry.kind == 'file') return (openable: true, hint: null);
  if (entry.kind == 'other') return (openable: false, hint: null);
  if (entry.link == 'file') return (openable: true, hint: null);
  final hint = switch (entry.link) {
    'outside' => ProjectCopy.linkOutside,
    'directory' => ProjectCopy.linkDirectory,
    _ => ProjectCopy.linkBroken,
  };
  return (openable: false, hint: hint);
}

/// 改动类别的标签。
const changeKindText = {'added': '新增', 'modified': '修改', 'deleted': '删除', 'untracked': '未跟踪'};

/// 改动页头（web `gitLineOf` 的成功分支）：`main · 2 个改动`。
String gitHeadOf(ProjectGitStatus s) {
  final above = s.repoRootAbove ? ProjectCopy.above : '';
  if (s.unborn) return '${ProjectCopy.unborn}$above';
  return '${s.branch ?? ProjectCopy.detached}$above';
}

/// diff 视图的一行：当前文件的一行（可带 add / mod 标记与修改前原文），或一处删除。
sealed class CodeRow {
  const CodeRow();
}

final class CodeLine extends CodeRow {
  const CodeLine(this.n, this.text, {this.diff, this.before});
  final int n;
  final String text;

  /// `add` / `mod` / null（未改动）。
  final String? diff;
  final String? before;
}

final class CodeDeleted extends CodeRow {
  const CodeDeleted(this.afterLine, this.text);
  final int afterLine;
  final String text;
  List<String> get lines => text.split('\n');
}

/// web `codeRowsOf`：按行编号（末尾换行不多出空行），按 diff 标记，在被删处插入删除块（`afterLine = 0` 在文件开头）。
List<CodeRow> codeRowsOf(String content, [ProjectFileDiffView? diff]) {
  final lines = content.split('\n');
  if (lines.length > 1 && lines.last == '') lines.removeLast();
  final kinds = {for (final l in diff?.lines ?? const <Map<String, Object?>>[]) (l['line'] as num).toInt(): l};
  final dels = <int, List<String>>{};
  for (final d in diff?.deletions ?? const <Map<String, Object?>>[]) {
    dels.putIfAbsent((d['afterLine'] as num).toInt(), () => []).add(d['text'] as String);
  }
  final rows = <CodeRow>[];
  void pushDel(int after) {
    final texts = dels[after];
    if (texts == null) return;
    rows.add(CodeDeleted(after, texts.join('\n').replaceFirst(RegExp(r'\n$'), '')));
  }

  pushDel(0);
  for (var i = 0; i < lines.length; i++) {
    final change = kinds[i + 1];
    if (change == null) {
      rows.add(CodeLine(i + 1, lines[i]));
    } else if (change['kind'] == 'mod') {
      rows.add(CodeLine(i + 1, lines[i], diff: 'mod', before: change['before'] as String?));
    } else {
      rows.add(CodeLine(i + 1, lines[i], diff: 'add'));
    }
    pushDel(i + 1);
  }
  for (final after in (dels.keys.where((a) => a > lines.length).toList()..sort())) {
    pushDel(after);
  }
  return rows;
}

/// 只有删除（文件已删除）时的行：没有当前正文。
List<CodeRow> deletedRowsOf(ProjectFileDiffView diff) => [
      for (final d in diff.deletions) CodeDeleted((d['afterLine'] as num).toInt(), (d['text'] as String).replaceFirst(RegExp(r'\n$'), '')),
    ];

/// web `diffSummaryOf`：`未提交：+4 ~1 −1`；没有改动为 null。
String? diffSummaryOf(ProjectFileDiffView? diff) {
  if (diff == null) return null;
  final add = diff.lines.where((l) => l['kind'] == 'add').length;
  final mod = diff.lines.where((l) => l['kind'] == 'mod').length;
  final del = diff.deletions.fold<int>(0, (n, d) => n + (d['text'] as String).replaceFirst(RegExp(r'\n$'), '').split('\n').length);
  if (add + mod + del == 0) return null;
  return '未提交：+$add ~$mod −$del';
}
