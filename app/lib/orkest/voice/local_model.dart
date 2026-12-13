// 本机离线识别模型（F044 T017，FR-011，design §0 C2 / §3「本机识别模型文件」/ §5「语音」）：sherpa-onnx 的中英双语流式
// zipformer（int8，Apache-2.0，约 198 MB）。模型不进 APK：设置里或首次使用时下载到应用私有目录，逐个文件按清单里钉住的
// sha256 校验（streaming_asr_download.dart；清单可替换），可在设置里删除。识别在后台 isolate 里跑（streaming_asr.dart），
// 整段录音分块喂入，取各段最终结果拼起来。录音只在内存里。
//
// 第一次在这台手机上跑原生识别器时记一个标记（NativeTrial）：要是 App 死在里面，下次不再启动它，提示删除模型重下。
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:dsh_app/voice/streaming_asr.dart';
import 'package:dsh_app/voice/streaming_asr_download.dart';
import 'voice_seams.dart';

/// 识别器上次在这台手机上把 App 带崩了（NativeTrial）。
class LocalModelBlocked implements Exception {
  const LocalModelBlocked();
  @override
  String toString() => '本机识别器上次在这台手机上异常退出，已停用；可在「设置 › 语音」删除模型后重新下载再试';
}

class SherpaVoiceModel extends ChangeNotifier implements ManagedVoiceModel, LiveLocalVoiceModel {
  SherpaVoiceModel(Directory directory, {StreamingAsrModelManifest manifest = streamingAsrDefaultManifest, StreamingAsr Function()? asr})
      : _store = StreamingAsrModelStore(directory, manifest: manifest),
        _newAsr = asr ?? StreamingAsr.new;

  final StreamingAsrModelStore _store;
  final StreamingAsr Function() _newAsr;
  StreamingAsr? _asr;
  StreamingAsrModel? _installed;
  ({int done, int total, bool verifying})? _progress;
  String? _problem;

  /// 正在载入 / 已载入的这一轮（[prepare] 起，[transcribe] 用掉）。
  Future<void>? _prepared;

  /// 识别与载入串行（一个原生识别器）。
  Future<void> _tail = Future.value();

  StreamingAsrModelManifest get manifest => _store.manifest;

  @override
  bool get ready => _installed != null;
  @override
  int get sizeBytes => _store.manifest.bytes;
  @override
  ({int done, int total, bool verifying})? get progress => _progress;
  @override
  String? get problem => _problem;

  /// 这台手机上原生识别器崩过（设置页显示）。
  bool get blocked => _store.trial.failed;

  @override
  Future<void> refresh() async {
    _installed = await _store.installed();
    notifyListeners();
  }

  @override
  Future<void> download() async {
    if (_progress != null) return;
    _problem = null;
    _progress = (done: await _store.downloadedBytes(), total: sizeBytes, verifying: false);
    notifyListeners();
    try {
      _installed = await _store.download(onProgress: (p) {
        _progress = (done: p.doneBytes, total: p.totalBytes, verifying: p.phase == StreamingAsrDownloadPhase.verifying);
        notifyListeners();
      });
    } on StreamingAsrDownloadCancelled {
      // 用户取消：已下的部分留着，下次接着下。
    } on FormatException {
      _problem = '下载的文件校验不通过（sha256 不符），已删除，请重试';
    } catch (e) {
      _problem = '下载失败：${e.toString().split('\n').first}';
    } finally {
      _progress = null;
      notifyListeners();
    }
  }

  @override
  Future<void> cancelDownload() => _store.cancel();

  @override
  Future<void> delete() async {
    await release();
    await _store.delete();
    _installed = null;
    _problem = null;
    notifyListeners();
  }

  StreamingAsr get _recognizer => _asr ??= _newAsr();

  @override
  Future<void> prepare() {
    final model = _installed;
    if (model == null || _store.trial.failed) return Future.value();
    return _prepared ??= _serial(() => _recognizer.start(model));
  }

  @override
  Future<void> release() async {
    if (_prepared == null) return;
    _prepared = null;
    await _serial(() => _recognizer.stop(finalize: false));
  }

  @override
  Future<String> transcribe(Uint8List pcm16k) => transcribeLive(_frames(pcm16k), (_) {});

  static Stream<Uint8List> _frames(Uint8List pcm16k) async* {
    for (var at = 0; at < pcm16k.length; at += 3200) {
      final end = (at + 3200).clamp(0, pcm16k.length);
      yield Uint8List.sublistView(pcm16k, at, end.isOdd ? end - 1 : end);
    }
  }

  @override
  Future<String> transcribeLive(Stream<Uint8List> pcm16k, void Function(String) onPartial) async {
    final model = _installed;
    if (model == null) throw StateError('本机识别模型还没下载');
    final trial = _store.trial;
    if (trial.blocked()) throw const LocalModelBlocked();
    final prepared = _prepared ?? _serial(() => _recognizer.start(model));
    _prepared = null;
    final asr = _recognizer;
    final parts = <String>[];
    final sub = asr.events.listen((e) {
      if (e is StreamingAsrFinal && e.text.isNotEmpty) parts.add(e.text);
      if (e is StreamingAsrPartial) onPartial(joinParts([...parts, e.text]));
    });
    final proving = !trial.proven;
    try {
      await prepared;
      if (proving) trial.begin();
      await _serial(() async {
        await for (final frame in pcm16k) {
          await asr.feed(frame);
        }
        await asr.stop();
      });
      // 结果事件经广播流异步送达：让它们先到。
      await Future<void>.delayed(Duration.zero);
      if (proving) trial.passed();
      return joinParts(parts);
    } catch (_) {
      if (proving) trial.dropped();
      rethrow;
    } finally {
      await sub.cancel();
    }
  }

  Future<void> _serial(Future<void> Function() op) {
    final next = _tail.then((_) => op());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  void dispose() {
    unawaited(_asr?.dispose());
    super.dispose();
  }
}

/// 拼接各段结果：两侧都是拉丁字母 / 数字时加空格，中文直接相连。
@visibleForTesting
String joinParts(List<String> parts) {
  final out = StringBuffer();
  final word = RegExp(r'[A-Za-z0-9]');
  for (final p in parts.map((p) => p.trim()).where((p) => p.isNotEmpty)) {
    final s = out.toString();
    if (s.isNotEmpty && word.hasMatch(s[s.length - 1]) && word.hasMatch(p[0])) out.write(' ');
    out.write(p);
  }
  return out.toString();
}
