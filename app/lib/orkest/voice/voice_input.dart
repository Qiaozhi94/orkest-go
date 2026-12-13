// 语音输入管线（F044 T017，FR-011，design §5「语音」）：按住开始 → 松开后按所选方式识别 → 交出文本。与界面无关：Room 输入框、
// 新建任务的「要做什么」与外屏确认页（T044）都用它；**它只交出文本，从不发送**——填进输入框还是显示在确认页由调用方决定。
//
// 方式（[VoiceSettings.mode]）：
// - 系统听写：Android `SpeechRecognizer`，它自己录音。
// - 本机模型：录音（16 kHz 单声道 PCM，只在内存）→ 本机离线模型；模型没下载时不录音，提示下载并写明大小。
// - 云端：录音 → DeepSeek 整段识别（本机设置里的 Key）；没有 Key 时不录音、不上传，提示先去设置填 Key；上传后立即删除录音。
// - 自动：本机模型就绪用模型，否则系统听写（不拦着让用户先下载）。
//
// 一次只有一个会话（一个麦克风）：[VoiceInput.begin] 同步交出会话句柄，松开得早于启动完成也没关系（[VoiceSession.finish] 等启动完成再停）。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/services.dart';
import '../speech/cloud_speech.dart';
import 'voice_seams.dart';
import 'voice_settings.dart';

/// 这一次实际用的识别方式。
enum VoiceEngine { system, local, cloud }

const voiceEngineLabels = {VoiceEngine.system: '系统听写', VoiceEngine.local: '本机模型', VoiceEngine.cloud: 'DeepSeek 云端'};

/// 没能开始的原因。
enum VoiceRefusal { busy, needsKey, needsModel, noDictation, permission, failed }

sealed class VoiceStart {
  const VoiceStart();
}

/// 正在听。
final class VoiceListening extends VoiceStart {
  const VoiceListening(this.engine);
  final VoiceEngine engine;
}

/// 没有开始：没录音、没上传。[message] 给人看；[sizeBytes] 是 [VoiceRefusal.needsModel] 时的模型大小。
final class VoiceRefused extends VoiceStart {
  const VoiceRefused(this.reason, this.message, {this.sizeBytes});
  final VoiceRefusal reason;
  final String message;
  final int? sizeBytes;
}

sealed class VoiceOutcome {
  const VoiceOutcome();
}

/// 识别结果（非空）。调用方只把它填进输入框 / 确认页，不发送。
final class VoiceText extends VoiceOutcome {
  const VoiceText(this.text);
  final String text;
}

/// 识别完成但没有内容，或识别失败；[message] 给人看。
final class VoiceProblem extends VoiceOutcome {
  const VoiceProblem(this.message, {this.empty = false});
  final String message;

  /// true = 没听到内容（不是故障）。
  final bool empty;
}

/// 取消了，或根本没开始（原因见 [VoiceSession.started]）。
final class VoiceAborted extends VoiceOutcome {
  const VoiceAborted();
}

/// 「12.3 MB」：模型大小的显示（十进制 MB）。
String formatMegabytes(int bytes) {
  final mb = bytes / 1000000;
  return '${mb >= 10 ? mb.toStringAsFixed(0) : mb.toStringAsFixed(1)} MB';
}

String _needsModelMessage(int bytes) => '本机识别模型还没下载（${formatMegabytes(bytes)}），下载后离线可用';
const _needsKeyMessage = '云端识别要先在「设置 › 语音」里填 DeepSeek API Key';
const _permissionMessage = '需要麦克风权限：允许后再按住说话；若选了「不再询问」，请到系统设置里为 atelier-go 打开';
const _noDefaultDictation = VoiceRefused(
  VoiceRefusal.noDictation,
  '系统听写未配置。可到「设置 › 语音」使用本机模型。',
);
const _emptyMessage = '没听清：按住麦克风，说完再松开';

enum VoicePhase { idle, starting, listening, recognizing }

class VoiceInput extends ChangeNotifier {
  VoiceInput({required this.seams, required this.settings});

  final VoiceSeams seams;
  final VoiceSettings settings;

  VoiceSession? _current;
  VoicePhase _phase = VoicePhase.idle;
  VoiceEngine? _engine;
  Future<void>? _loaded;

  VoicePhase get phase => _phase;

  /// 正在用的识别方式（[phase] 为 listening / recognizing 时）。
  VoiceEngine? get engine => _engine;

  /// 读设置与本机模型状态（第一次按住时；设置页打开时也会读）。
  Future<void> ensureLoaded() => _loaded ??= () async {
        await settings.load();
        final local = seams.local;
        try {
          if (local is ManagedVoiceModel) await local.refresh();
        } catch (_) {
          // 读不出模型目录：按「没下载」处理，下次按住再读。
          _loaded = null;
        }
      }();

  /// 按下：立即交出会话句柄，启动在后台进行（结果见 [VoiceSession.started]）。已有会话在进行时，新会话以 [VoiceRefusal.busy] 结束。
  VoiceSession begin({bool live = false}) {
    if (_current != null) {
      return VoiceSession._refused(this, const VoiceRefused(VoiceRefusal.busy, '上一段语音还没处理完'));
    }
    final s = VoiceSession._(this, live);
    _current = s;
    _set(VoicePhase.starting, null);
    s._run();
    return s;
  }

  void _set(VoicePhase phase, VoiceEngine? engine) {
    _phase = phase;
    _engine = engine;
    notifyListeners();
  }

  void _release(VoiceSession s) {
    if (!identical(_current, s)) return;
    _current = null;
    _set(VoicePhase.idle, null);
  }

  /// 取消正在进行的会话（页面离开、App 进后台）。
  Future<void> cancelCurrent() async => _current?.cancel();

  @override
  void dispose() {
    unawaited(cancelCurrent());
    super.dispose();
  }
}

class VoiceSession {
  VoiceSession._(this._input, this._live) : _refusedNow = null;
  VoiceSession._refused(this._input, VoiceRefused refused) : _live = false, _refusedNow = refused {
    _started.complete(refused);
  }

  final VoiceInput _input;
  final VoiceRefused? _refusedNow;
  final _started = Completer<VoiceStart>();
  bool _cancelled = false;
  bool _finishing = false;
  String? _apiKey;
  VoiceEngine? _engine;
  final bool _live;
  final _progress = StreamController<VoiceCaptureUpdate>.broadcast();
  StreamSubscription<VoiceCaptureUpdate>? _liveUpdates;
  StreamController<Uint8List>? _previewPcm;
  Future<String>? _previewResult;
  int _bytesPreviewed = 0;

  Stream<VoiceCaptureUpdate> get progress => _progress.stream;

  /// 启动的结果：正在听，或没开始及原因。
  Future<VoiceStart> get started => _started.future;

  VoiceSeams get _seams => _input.seams;

  Future<void> _run() async {
    final start = await _start().catchError((Object e) => VoiceRefused(VoiceRefusal.failed, '没能开始听：${_brief(e)}'));
    if (start is VoiceRefused) {
      await _endPreview();
      _input._release(this);
    } else if (start is VoiceListening) {
      _engine = start.engine;
      if (_cancelled) {
        await _stopEngine();
        _input._release(this);
      } else {
        _input._set(VoicePhase.listening, start.engine);
      }
    }
    _started.complete(start);
  }

  Future<VoiceStart> _start() async {
    await _input.ensureLoaded();
    final engine = await _pick();
    if (engine is VoiceRefused) return engine;
    engine as VoiceEngine;
    if (_cancelled) return VoiceListening(engine);
    switch (engine) {
      case VoiceEngine.system:
        try {
          final dictation = _seams.dictation;
          if (_live && dictation is LiveSystemDictation) {
            _listenLive(dictation.updates);
            await dictation.startLive();
          } else {
            await dictation.start();
          }
        } on VoicePermissionDenied {
          return const VoiceRefused(VoiceRefusal.permission, _permissionMessage);
        } on DefaultRecognizerUnavailable {
          return _noDefaultDictation;
        }
      case VoiceEngine.local:
        final local = _seams.local;
        if (local is ManagedVoiceModel) unawaited(local.prepare().catchError((Object _) {}));
        if (!await _startRecorder(local: local)) return const VoiceRefused(VoiceRefusal.permission, _permissionMessage);
      case VoiceEngine.cloud:
        if (!await _startRecorder()) return const VoiceRefused(VoiceRefusal.permission, _permissionMessage);
    }
    return VoiceListening(engine);
  }

  Future<bool> _startRecorder({LocalVoiceModel? local}) async {
    final recorder = _seams.recorder;
    if (!_live || recorder is! LiveVoiceRecorder) return recorder.start();
    _listenLive(recorder.updates);
    if (local is LiveLocalVoiceModel) {
      final pcm = _previewPcm = StreamController<Uint8List>();
      final result = _previewResult = local.transcribeLive(pcm.stream.takeWhile((_) => !_cancelled), (text) {
        if (!_progress.isClosed) _progress.add(VoiceCaptureText(text));
      });
      // 启动或模型错误可能早于用户松手，finish 会读取原 Future 的错误。
      unawaited(result.then<void>((_) {}, onError: (Object _) {}));
    }
    return recorder.startLive(streamPcm: _previewPcm != null);
  }

  void _listenLive(Stream<VoiceCaptureUpdate> updates) {
    _liveUpdates = updates.listen((update) {
      if (_cancelled || _progress.isClosed) return;
      if (update case VoiceCapturePcm(:final bytes)) {
        final pcm = _previewPcm;
        if (pcm != null && !pcm.isClosed) {
          _bytesPreviewed += bytes.length;
          pcm.add(bytes);
        }
      } else {
        _progress.add(update);
      }
    });
  }

  Future<void> _endPreview() async {
    await _liveUpdates?.cancel();
    _liveUpdates = null;
    final pcm = _previewPcm;
    if (pcm != null && !pcm.isClosed) unawaited(pcm.close());
    if (!_progress.isClosed) unawaited(_progress.close());
  }

  /// 按设置选方式；返回 [VoiceEngine] 或 [VoiceRefused]。
  Future<Object> _pick() async {
    final local = _seams.local;
    switch (_input.settings.mode) {
      case VoiceMode.cloud:
        final key = await _input.settings.readKey();
        if (key == null) return const VoiceRefused(VoiceRefusal.needsKey, _needsKeyMessage);
        _apiKey = key;
        return VoiceEngine.cloud;
      case VoiceMode.local:
        if (!local.ready) return VoiceRefused(VoiceRefusal.needsModel, _needsModelMessage(local.sizeBytes), sizeBytes: local.sizeBytes);
        return VoiceEngine.local;
      case VoiceMode.system:
        return _pickSystem(automatic: false);
      case VoiceMode.auto:
        if (local.ready) return VoiceEngine.local;
        return _pickSystem(automatic: true);
    }
  }

  Future<Object> _pickSystem({required bool automatic}) async {
    try {
      if (await _seams.dictation.available()) return VoiceEngine.system;
    } on DefaultRecognizerUnavailable {
      return _noDefaultDictation;
    } catch (_) {
      // 通道异常按系统听写不可用处理。
    }
    return VoiceRefused(
      VoiceRefusal.noDictation,
      automatic
          ? '这台手机没有可用的系统听写，本机模型也还没就绪；可在「设置 › 语音」下载本机模型或改用云端'
          : '这台手机没有可用的系统听写；可在「设置 › 语音」改用本机模型或云端',
    );
  }

  /// 松开：停止并识别。启动还没完成时先等它；没开始（被拒）或已取消时得到 [VoiceAborted]。
  Future<VoiceOutcome> finish() async {
    if (_refusedNow != null || _finishing) return const VoiceAborted();
    _finishing = true;
    final start = await started;
    if (start is! VoiceListening || _cancelled) return const VoiceAborted();
    _input._set(VoicePhase.recognizing, start.engine);
    try {
      final text = (await _recognize(start.engine)).trim();
      if (_cancelled) return const VoiceAborted();
      if (text.isEmpty) return const VoiceProblem(_emptyMessage, empty: true);
      return VoiceText(text);
    } on CloudSpeechError catch (e) {
      return VoiceProblem('云端识别失败：${e.message}');
    } catch (e) {
      return VoiceProblem('${voiceEngineLabels[start.engine]}没能识别：${_brief(e)}');
    } finally {
      await _endPreview();
      _input._release(this);
    }
  }

  Future<String> _recognize(VoiceEngine engine) async {
    switch (engine) {
      case VoiceEngine.system:
        return _seams.dictation.stop();
      case VoiceEngine.local:
        final audio = await _seams.recorder.stop();
        try {
          final pcm = _previewPcm;
          final result = _previewResult;
          if (pcm == null || result == null) return await _seams.local.transcribe(audio.pcm16k);
          await _liveUpdates?.cancel();
          final bytes = audio.pcm16k;
          // stop 的最终缓冲包括已经发送的前缀，以及尚未到达事件流的末尾。
          if (_bytesPreviewed < bytes.length) pcm.add(Uint8List.sublistView(bytes, _bytesPreviewed));
          unawaited(pcm.close());
          return await result;
        } finally {
          await audio.delete();
        }
      case VoiceEngine.cloud:
        final audio = await _seams.recorder.stop();
        try {
          return await _seams.cloud.transcribe(audio.pcm16k, apiKey: _apiKey!);
        } finally {
          // 上传之后（不论成败）立即删除录音（design §5）。
          await audio.delete();
        }
    }
  }

  /// 取消：停掉录音 / 听写、丢掉录音，不识别。
  Future<void> cancel() async {
    if (_refusedNow != null || _cancelled) return;
    _cancelled = true;
    if (!_started.isCompleted) return; // 启动完成后由 _run 收尾
    if (_finishing) return; // 识别中：结果丢弃（finish 返回 VoiceAborted）
    if ((await started) is VoiceListening) {
      await _stopEngine();
      _input._release(this);
    }
  }

  Future<void> _stopEngine() async {
    await _endPreview();
    try {
      switch (_engine) {
        case VoiceEngine.system:
          await _seams.dictation.cancel();
        case VoiceEngine.local:
          await _seams.recorder.cancel();
          final local = _seams.local;
          if (local is ManagedVoiceModel) await local.release();
        case VoiceEngine.cloud:
          await _seams.recorder.cancel();
        case null:
          break;
      }
    } catch (_) {
      // 取消尽力而为。
    }
  }
}

String _brief(Object e) {
  final s = e is VoicePermissionDenied ? '没有麦克风权限' : e.toString();
  final line = s.split('\n').first;
  return line.length > 120 ? '${line.substring(0, 120)}…' : line;
}

final voiceSettingsProvider = Provider<VoiceSettings>((ref) {
  final s = ref.watch(servicesProvider);
  final v = VoiceSettings(prefs: s.prefs, vault: s.vault);
  ref.onDispose(v.dispose);
  return v;
});

final voiceInputProvider = Provider<VoiceInput>((ref) {
  final v = VoiceInput(seams: ref.watch(servicesProvider).voice, settings: ref.watch(voiceSettingsProvider));
  ref.onDispose(v.dispose);
  return v;
});
