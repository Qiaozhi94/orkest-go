// 产物（F044 T021，spec FR-007 / US-004，AG-10）：`orkestArtifacts.list / revision / download`。
//
// - 产物插件是可选插件：没装（404）或未就绪（`not_ready`）= 「Host 未启用产物插件」，**不显示为空列表**、不推连接状态。
// - 文本正文由服务端截断到 2 MiB（`truncated` → 「已截断」）；下载上限 8 MiB——超过的在本机就拦下，**一个请求都不发**，
//   服务端仍回 `too_large` 时同一句提示。
// - 产物内容不缓存（NFR-004）：只在页面打开期间放在内存里。
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/orkest_api.dart';
import '../api/remote_channel.dart';
import '../app/services.dart';
import 'host_registry.dart';

/// 服务端下载上限（`packages/artifact/src/remote.ts` 的 8 MiB）。
const artifactDownloadLimit = 8 * 1024 * 1024;

const tooLargeText = '超过 8 MiB 上限，请在桌面下载';
const pluginOffText = 'Host 未启用产物插件';

enum ArtifactKind { image, text, file }

const _imageExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};
const _textExt = {'md', 'markdown', 'txt', 'json', 'yaml', 'yml', 'toml', 'csv', 'log', 'ts', 'tsx', 'js', 'mjs', 'dart', 'py', 'sh', 'go', 'rs', 'kt', 'java', 'html', 'css', 'xml', 'sql'};

ArtifactKind kindOfPath(String path) {
  final dot = path.lastIndexOf('.');
  final ext = dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
  if (_imageExt.contains(ext)) return ArtifactKind.image;
  if (_textExt.contains(ext)) return ArtifactKind.text;
  return ArtifactKind.file;
}

String kindLabel(ArtifactKind k) => switch (k) { ArtifactKind.image => '图片', ArtifactKind.text => '文本', ArtifactKind.file => '文件' };

String? mimeOf(String path) {
  final dot = path.lastIndexOf('.');
  final ext = dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'md' || 'markdown' => 'text/markdown',
    'txt' || 'log' => 'text/plain',
    'json' => 'application/json',
    'pdf' => 'application/pdf',
    'zip' => 'application/zip',
    'gz' => 'application/gzip',
    _ => null,
  };
}

/// 与原型一致的大小写法：412 B / 214 KB / 9.4 MiB。
String sizeText(num bytes) {
  if (bytes < 1024) return '${bytes.toInt()} B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
}

/// 读不出内容时的原因（`RevisionContentView` / `RevisionDownloadView` 的非 ready 状态）。
String revisionStatusText(String status, String? message) => switch (status) {
      'too_large' => tooLargeText,
      'missing' => '内容已不在 Host 上',
      'hash_mismatch' => '内容校验不符，已拒绝',
      'retired' => '这个产物已退役',
      'not_found' => '找不到这个版本',
      'out_of_scope' => '不属于这个任务',
      'floating_rejected' => '版本引用无效',
      _ => message ?? status,
    };

sealed class ArtifactsState {
  const ArtifactsState();
}

final class ArtifactsLoading extends ArtifactsState {
  const ArtifactsLoading();
}

final class ArtifactsPluginOff extends ArtifactsState {
  const ArtifactsPluginOff(this.detail);
  final String detail;
}

final class ArtifactsFailed extends ArtifactsState {
  const ArtifactsFailed(this.reason);
  final String reason;
}

final class ArtifactsLoaded extends ArtifactsState {
  const ArtifactsLoaded(this.artifacts);
  final List<ArtifactView> artifacts;
}

/// 一个版本的预览结果。
sealed class Preview {
  const Preview();
}

final class PreviewLoading extends Preview {
  const PreviewLoading();
}

final class PreviewText extends Preview {
  const PreviewText(this.text, {required this.truncated, required this.bytes, required this.markdown});
  final String text;
  final bool truncated;
  final num bytes;
  final bool markdown;
}

final class PreviewImage extends Preview {
  const PreviewImage(this.bytes);
  final Uint8List bytes;
}

/// 不预览（二进制、超过上限的图片、读不出）：只写原因。
final class PreviewNone extends Preview {
  const PreviewNone(this.reason);
  final String reason;
}

class ArtifactsModel extends ChangeNotifier {
  ArtifactsModel(this.slot, this.taskId, this.downloads);
  final HostSlot slot;
  final String taskId;
  final DownloadSaver downloads;

  ArtifactsState state = const ArtifactsLoading();
  final Map<String, Preview> previews = {};
  final Map<String, String> downloadNotes = {};
  final Set<String> _downloading = {};
  final Map<String, Uint8List> _bytes = {};
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String _reasonOf(Object e) => switch (e) {
        NotLive() => '没有连上 Host，连上后重试',
        RemoteFailure() => '$e',
        _ => '$e',
      };

  Future<void> load() async {
    state = const ArtifactsLoading();
    _notify();
    try {
      final v = await slot.call((api) => api.artifactsList(taskId));
      final list = [...v.artifacts]..sort((a, b) {
          if (a.state != b.state) return a.state == 'active' ? -1 : 1;
          return _latest(b).createdAt.compareTo(_latest(a).createdAt);
        });
      state = ArtifactsLoaded(list);
    } on PluginUnavailable catch (e) {
      state = ArtifactsPluginOff(e.detail);
    } on Object catch (e) {
      state = ArtifactsFailed(_reasonOf(e));
    }
    _notify();
  }

  static RevisionView _latest(ArtifactView a) => a.revisions.where((r) => r.rev == a.currentRevision).firstOrNull ?? a.revisions.last;
  RevisionView currentOf(ArtifactView a) => _latest(a);

  /// 打开一个版本：文本读 `revision`（服务端截断 2 MiB），图片在 8 MiB 内经 `download` 取字节显示，其余不预览。
  Future<void> preview(RevisionView r) async {
    if (previews[r.ref] is PreviewText || previews[r.ref] is PreviewImage) return;
    // 不在这里通知：详情页在 initState 里调用，「加载中」与「还没有预览」显示相同。
    previews[r.ref] = const PreviewLoading();
    final kind = kindOfPath(r.path);
    try {
      if (kind == ArtifactKind.image) {
        if (r.bytes > artifactDownloadLimit) {
          previews[r.ref] = const PreviewNone('图片$tooLargeText');
        } else {
          final got = await _fetch(r);
          previews[r.ref] = got.$1 != null ? PreviewImage(got.$1!) : PreviewNone(got.$2!);
        }
      } else {
        final c = await slot.call((api) => api.artifactRevision(taskId, r.ref));
        final j = c.json;
        if (j['status'] != 'ready') {
          previews[r.ref] = PreviewNone(revisionStatusText('${j['status']}', j['message'] as String?));
        } else if (j['kind'] == 'binary') {
          previews[r.ref] = const PreviewNone('二进制文件，不预览');
        } else {
          previews[r.ref] = PreviewText(j['text'] as String, truncated: j['truncated'] == true, bytes: j['bytes'] as num, markdown: j['kind'] == 'markdown');
        }
      }
    } on PluginUnavailable {
      previews[r.ref] = const PreviewNone(pluginOffText);
    } on Object catch (e) {
      previews.remove(r.ref);
      downloadNotes[r.ref] = '读不出：${_reasonOf(e)}';
    }
    _notify();
  }

  /// 取一个版本的字节（8 MiB 内；同一页里只取一次）。返回 (字节, 原因)。
  Future<(Uint8List?, String?)> _fetch(RevisionView r) async {
    final have = _bytes[r.ref];
    if (have != null) return (have, null);
    final d = await slot.call((api) => api.artifactDownload(taskId, r.ref));
    final j = d.json;
    if (j['status'] != 'ready') return (null, revisionStatusText('${j['status']}', j['message'] as String?));
    final bytes = base64Decode(j['base64'] as String);
    _bytes[r.ref] = bytes;
    return (bytes, null);
  }

  bool downloading(RevisionView r) => _downloading.contains(r.ref);

  /// 下载到系统「下载」目录。超过 8 MiB 在本机拦下、不发请求。
  Future<void> download(RevisionView r, String name) async {
    if (r.bytes > artifactDownloadLimit) {
      downloadNotes[r.ref] = tooLargeText;
      _notify();
      return;
    }
    if (!_downloading.add(r.ref)) return;
    downloadNotes[r.ref] = '正在下载…';
    _notify();
    try {
      final got = await _fetch(r);
      if (got.$1 == null) {
        downloadNotes[r.ref] = got.$2!;
      } else {
        final where = await downloads.saveBytes(name, got.$1!, mime: mimeOf(name));
        downloadNotes[r.ref] = '已保存到 $where';
      }
    } on PluginUnavailable {
      downloadNotes[r.ref] = pluginOffText;
    } on Object catch (e) {
      downloadNotes[r.ref] = '没有下载：${_reasonOf(e)}';
    } finally {
      _downloading.remove(r.ref);
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _bytes.clear();
    super.dispose();
  }
}
