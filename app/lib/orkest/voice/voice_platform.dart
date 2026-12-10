// 录音机与系统听写的生产实现（F044 T017）：`orkest_go/voice` 通道与 `orkest_go/voice/events` 事件，Kotlin 侧
// `android/app/src/main/kotlin/io/github/qiaozhi/ateliergo/voice/VoicePlugin.kt`。录音只在内存里往返（PCM 字节经通道交回），
// 这里不写任何文件（NFR-004）。
import 'dart:async';

import 'package:flutter/services.dart';

import 'voice_seams.dart';

/// 两者共用的一条通道（一个麦克风：Kotlin 侧开始新的一种前会先放掉另一种）。
class VoiceChannel {
  VoiceChannel({MethodChannel? methods, EventChannel? events})
      : _methods = methods ?? const MethodChannel('orkest_go/voice'),
        _eventChannel = events ?? const EventChannel('orkest_go/voice/events');

  final MethodChannel _methods;
  final EventChannel _eventChannel;
  Stream<Map<Object?, Object?>>? _events;
  int _session = 0;

  Stream<Map<Object?, Object?>> get events =>
      _events ??= _eventChannel.receiveBroadcastStream().where((e) => e is Map).cast<Map<Object?, Object?>>();

  int nextSession() => ++_session;

  Future<T?> invoke<T>(String method, [Map<String, Object?>? args]) => _methods.invokeMethod<T>(method, args);

  /// granted / denied / blocked（拒绝且不再询问）。
  Future<String> requestPermission() async => await invoke<String>('requestPermission') ?? 'denied';
}

class ChannelRecorder implements VoiceRecorder {
  ChannelRecorder(this._channel);
  final VoiceChannel _channel;

  @override
  Future<bool> start() async {
    if (await _channel.requestPermission() != 'granted') return false;
    try {
      await _channel.invoke<void>('startRecorder', {'maxSeconds': 118});
      return true;
    } on PlatformException catch (e) {
      if (e.code == 'permission') return false;
      rethrow;
    }
  }

  @override
  Future<RecordedAudio> stop() async => PcmAudio(await _channel.invoke<Uint8List>('stop') ?? Uint8List(0));

  @override
  Future<void> cancel() => _channel.invoke<void>('cancel');
}

/// 系统听写失败（`SpeechRecognizer` 的错误码）。
class DictationError implements Exception {
  const DictationError(this.code);
  final int code;

  /// SpeechRecognizer.ERROR_NETWORK_TIMEOUT / ERROR_NETWORK / ERROR_SERVER。
  bool get network => code == 1 || code == 2 || code == 4;

  @override
  String toString() => switch (code) {
        1 || 2 || 4 => '系统听写要联网（错误 $code）',
        3 => '系统听写录不到声音',
        5 => '系统听写出错',
        8 => '系统听写正忙，稍后再试',
        9 => '没有麦克风权限',
        _ => '系统听写出错（错误 $code）',
      };
}

class ChannelDictation implements SystemDictation {
  ChannelDictation(this._channel);
  final VoiceChannel _channel;

  StreamSubscription<Map<Object?, Object?>>? _sub;
  Completer<String>? _final;
  String _partial = '';

  @override
  Future<bool> available() async {
    final caps = await _channel.invoke<Map<Object?, Object?>>('capabilities');
    return caps?['recognizer'] == true;
  }

  @override
  Future<void> start() async {
    await _end();
    final permission = await _channel.requestPermission();
    if (permission != 'granted') throw VoicePermissionDenied(blocked: permission == 'blocked');
    final session = _channel.nextSession();
    final done = _final = Completer<String>();
    // 松开之前就出错时没人在等：先挂一个处理器，免得成为未处理的错误（stop 里照样拿到它）。
    unawaited(done.future.then<void>((_) {}, onError: (Object _) {}));
    _partial = '';
    _sub = _channel.events.listen((e) {
      if (e['session'] != session || done.isCompleted) return;
      switch (e['type']) {
        case 'partial':
          _partial = e['text'] as String? ?? _partial;
        case 'final':
          done.complete(e['text'] as String? ?? '');
        case 'error':
          final code = (e['code'] as num?)?.toInt() ?? 5;
          // 没听到话（NO_MATCH / SPEECH_TIMEOUT）不是故障：得到空文本。
          if (code == 6 || code == 7) {
            done.complete(_partial);
          } else {
            done.completeError(code == 9 ? const VoicePermissionDenied() : DictationError(code));
          }
        case 'end':
          if (!done.isCompleted) done.complete(_partial);
      }
    });
    try {
      await _channel.invoke<void>('startRecognizer', {'session': session});
    } on PlatformException catch (e) {
      await _end();
      if (e.code == 'permission') throw const VoicePermissionDenied();
      rethrow;
    }
  }

  @override
  Future<String> stop() async {
    final done = _final;
    if (done == null) return '';
    try {
      if (!done.isCompleted) await _channel.invoke<void>('stop');
      // 识别服务给出最终文本要一会；等不到时用已有的部分结果。
      return await done.future.timeout(const Duration(seconds: 10), onTimeout: () => _partial);
    } finally {
      await _end();
    }
  }

  @override
  Future<void> cancel() async {
    await _end();
    await _channel.invoke<void>('cancel');
  }

  Future<void> _end() async {
    final sub = _sub;
    _sub = null;
    _final = null;
    await sub?.cancel();
  }
}
