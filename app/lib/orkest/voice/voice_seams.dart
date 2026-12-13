// 语音输入的平台接缝（F044 T017，FR-011，design §5「语音」）：录音机、系统听写、本机离线模型、云端识别四件。
//
// 形状与验收轨的接缝约定一致（Phase 0 旅程 j6，`test/journeys/SEAMS.md` §1）：旅程只把替身换进 [AppServices.voice]。
// 生产实现：录音与系统听写走 `orkest_go/voice` 通道（voice_platform.dart，Kotlin `voice/VoicePlugin.kt`），本机模型是
// sherpa-onnx（local_model.dart），云端是 DeepSeek 整段识别（speech/cloud_speech.dart）。缺省（测试）是下面的内存替身。
// 只有语音输入，没有朗读 / 语音合成（FR-012 已删除）。
import 'package:flutter/foundation.dart';

import '../speech/cloud_speech.dart';

export '../speech/cloud_speech.dart' show CloudSpeech;

/// 设置里「识别方式」的四档（AG-12）：自动 = 本机模型就绪用模型，否则系统听写。
enum VoiceMode { auto, system, local, cloud }

/// 一段录音：16 kHz 单声道 PCM16LE，只在内存里（NFR-004：录音不落盘）。识别用完即 [delete]（云端：上传后即删）。
abstract interface class RecordedAudio {
  Uint8List get pcm16k;
  Future<void> delete();
}

/// 录音机（按住开始、松开结束）。[start] 返回 false = 没拿到麦克风权限。
abstract interface class VoiceRecorder {
  Future<bool> start();
  Future<RecordedAudio> stop();
  Future<void> cancel();
}

/// 系统听写（Android `SpeechRecognizer`）：它自己录音，松开后给出最终文本。没有麦克风权限时 [start] 抛 [VoicePermissionDenied]。
abstract interface class SystemDictation {
  /// 无可用的默认服务时抛 [DefaultRecognizerUnavailable]，以区别其他不可用原因。
  Future<bool> available();
  Future<void> start();
  Future<String> stop();
  Future<void> cancel();
}

sealed class VoiceCaptureUpdate {
  const VoiceCaptureUpdate();
}

final class VoiceCaptureSpeech extends VoiceCaptureUpdate {
  const VoiceCaptureSpeech();
}

final class VoiceCaptureEnd extends VoiceCaptureUpdate {
  const VoiceCaptureEnd();
}

final class VoiceCaptureText extends VoiceCaptureUpdate {
  const VoiceCaptureText(this.text);
  final String text;
}

final class VoiceCapturePcm extends VoiceCaptureUpdate {
  const VoiceCapturePcm(this.bytes);
  final Uint8List bytes;
}

abstract interface class LiveVoiceRecorder implements VoiceRecorder {
  Stream<VoiceCaptureUpdate> get updates;
  Future<bool> startLive({required bool streamPcm});
}

abstract interface class LiveSystemDictation implements SystemDictation {
  Stream<VoiceCaptureUpdate> get updates;
  Future<void> startLive();
}

abstract interface class LiveLocalVoiceModel implements LocalVoiceModel {
  Future<String> transcribeLive(Stream<Uint8List> pcm16k, void Function(String) onPartial);
}

/// 本机离线识别模型：[ready] = 已下载且逐个文件 sha256 校验通过；[sizeBytes] 供首次使用前的下载提示显示大小。
abstract interface class LocalVoiceModel {
  bool get ready;
  int get sizeBytes;
  Future<String> transcribe(Uint8List pcm16k);
}

/// 设置页能管理的本机模型（下载 / 取消 / 删除、进度）。替身可以只实现 [LocalVoiceModel]，设置页就只显示状态与大小。
abstract interface class ManagedVoiceModel implements LocalVoiceModel, Listenable {
  /// 下载中：已下载 / 总字节；null = 不在下载。
  ({int done, int total, bool verifying})? get progress;

  /// 上一次下载或识别失败的原因（给人看）；null = 没有。
  String? get problem;

  /// 读一次磁盘上的模型状态（启动时；[ready] 之前）。
  Future<void> refresh();

  /// 用户按住说话时就开始载入模型（松开后少等一会）；[release] 放掉它（取消时）。都可以不调用。
  Future<void> prepare();
  Future<void> release();

  Future<void> download();
  Future<void> cancelDownload();
  Future<void> delete();
}

/// 语音四件的打包（组合根 [AppServices.voice]）。
class VoiceSeams {
  VoiceSeams({required this.recorder, required this.dictation, required this.local, required this.cloud});
  final VoiceRecorder recorder;
  final SystemDictation dictation;
  final LocalVoiceModel local;
  final CloudSpeech cloud;

  /// 测试缺省：录音得到一段静音、系统听写不可用、本机模型未下载、云端恒失败（不出网）。
  factory VoiceSeams.memory() => VoiceSeams(
        recorder: MemoryRecorder(),
        dictation: const UnavailableDictation(),
        local: const MissingVoiceModel(),
        cloud: const OfflineCloudSpeech(),
      );
}

/// 系统没有配置可用的默认语音识别服务。
class DefaultRecognizerUnavailable implements Exception {
  const DefaultRecognizerUnavailable();
}

/// 没有麦克风权限（用户拒绝，或「不再询问」后只能去系统设置）。
class VoicePermissionDenied implements Exception {
  const VoicePermissionDenied({this.blocked = false});
  final bool blocked;
  @override
  String toString() => 'VoicePermissionDenied(blocked: $blocked)';
}

/// 内存里的一段录音；[delete] 先把字节清零再丢掉引用。
class PcmAudio implements RecordedAudio {
  PcmAudio(Uint8List pcm) : _pcm = pcm;
  Uint8List? _pcm;
  bool get deleted => _pcm == null;
  @override
  Uint8List get pcm16k => _pcm ?? Uint8List(0);
  @override
  Future<void> delete() async {
    _pcm?.fillRange(0, _pcm!.length, 0);
    _pcm = null;
  }
}

/// 测试缺省的录音机：每次录到 [pcm]（缺省 0.1 s 静音）。
class MemoryRecorder implements VoiceRecorder {
  MemoryRecorder({Uint8List? pcm}) : pcm = pcm ?? Uint8List(3200);
  Uint8List pcm;
  bool granted = true;
  bool _on = false;
  @override
  Future<bool> start() async => _on = granted;
  @override
  Future<RecordedAudio> stop() async {
    if (!_on) throw StateError('not recording');
    _on = false;
    return PcmAudio(Uint8List.fromList(pcm));
  }

  @override
  Future<void> cancel() async => _on = false;
}

class UnavailableDictation implements SystemDictation {
  const UnavailableDictation();
  @override
  Future<bool> available() async => false;
  @override
  Future<void> start() async => throw StateError('system dictation unavailable');
  @override
  Future<String> stop() async => '';
  @override
  Future<void> cancel() async {}
}

class MissingVoiceModel implements LocalVoiceModel {
  const MissingVoiceModel();
  @override
  bool get ready => false;
  @override
  int get sizeBytes => 0;
  @override
  Future<String> transcribe(Uint8List pcm16k) async => throw StateError('no local model');
}
