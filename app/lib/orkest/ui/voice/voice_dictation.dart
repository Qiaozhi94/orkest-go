// 输入框上的按住说话（AG-07 输入框、AG-09「要做什么」；FR-011）：按下开始、松开识别，结果交给 [onText]——调用方只把它填进
// 输入框，**从不自动发送**。没能开始（没 Key、模型没下载、没权限…）或识别失败时，在输入框上方写明原因；本机模型没下载时
// 可以就地开始下载（显示大小与进度）。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../voice/voice_input.dart';
import '../../voice/voice_seams.dart';

/// 一处输入框的语音状态（一处一个；页面销毁时 [dispose] 取消正在进行的会话）。
class VoiceDictationController extends ChangeNotifier {
  VoiceDictationController(this.voice, {required this.onText});

  final VoiceInput voice;

  /// 识别出的文本（非空）。
  final void Function(String text) onText;

  VoiceSession? _session;
  String? _status;
  String? _notice;
  VoiceRefusal? _refusal;
  bool _disposed = false;

  /// 正在听 / 正在识别时的一行状态。
  String? get status => _status;

  /// 上一次的原因（没开始或识别失败）；下次按住时清掉。
  String? get notice => _notice;
  VoiceRefusal? get refusal => _refusal;
  bool get active => _session != null;

  void press() {
    if (_session != null) return;
    _notice = null;
    _refusal = null;
    _status = '准备中…';
    final s = _session = voice.begin();
    _notify();
    unawaited(s.started.then((start) {
      if (!identical(_session, s)) return;
      switch (start) {
        case VoiceListening(:final engine):
          _status = '正在听…（${voiceEngineLabels[engine]}），松开后识别';
        case VoiceRefused(:final reason, :final message):
          _session = null;
          _status = null;
          if (reason != VoiceRefusal.busy) {
            _notice = message;
            _refusal = reason;
          }
      }
      _notify();
    }));
  }

  Future<void> release() async {
    final s = _session;
    if (s == null) return;
    _status = '正在识别…';
    _notify();
    final out = await s.finish();
    if (!identical(_session, s)) return;
    _session = null;
    _status = null;
    switch (out) {
      case VoiceText(:final text):
        if (!_disposed) onText(text);
      case VoiceProblem(:final message):
        _notice = message;
      case VoiceAborted():
        break;
    }
    _notify();
  }

  Future<void> abort() async {
    final s = _session;
    _session = null;
    _status = null;
    _notify();
    await s?.cancel();
  }

  void dismiss() {
    _notice = null;
    _refusal = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_session?.cancel());
    _session = null;
    super.dispose();
  }
}

/// 麦克风：按住说话、松开识别（不是点按）。[label] 非空时画成带字的胶囊（新建任务），否则是圆形图标（Room 输入框）。
class VoiceMicButton extends StatelessWidget {
  const VoiceMicButton({super.key, required this.controller, this.label, this.semanticLabel = '按住说话'});
  final VoiceDictationController controller;
  final String? label;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final on = controller.active;
        final icon = Icon(on ? AppIcons.voice : AppIcons.voice, size: label == null ? 22 : 18, color: on ? scheme.onPrimary : scheme.primary);
        final body = label == null
            ? Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.primary : scheme.primary.withValues(alpha: 0.10)),
                child: icon,
              )
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: on ? scheme.primary : null,
                  border: Border.all(color: scheme.primary),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  icon,
                  const SizedBox(width: 6),
                  Text(label!, style: TextStyle(color: on ? scheme.onPrimary : scheme.primary)),
                ]),
              );
        return Semantics(
          label: semanticLabel,
          button: true,
          excludeSemantics: true,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => controller.press(),
            onPointerUp: (_) => controller.release(),
            onPointerCancel: (_) => controller.abort(),
            child: body,
          ),
        );
      },
    );
  }
}

/// 输入框上方的一行：正在听 / 正在识别，或上一次的原因（模型没下载时带「下载」与进度）。没有内容时不占地方。
class VoiceStatusLine extends StatelessWidget {
  const VoiceStatusLine({super.key, required this.controller, this.local});
  final VoiceDictationController controller;

  /// 本机模型（能管理时，原因是「没下载」就给「下载」按钮）。
  final LocalVoiceModel? local;

  @override
  Widget build(BuildContext context) {
    final managed = local is ManagedVoiceModel ? local as ManagedVoiceModel : null;
    return ListenableBuilder(
      listenable: Listenable.merge([controller, ?managed]),
      builder: (context, _) {
        final status = controller.status;
        final notice = controller.notice;
        if (status == null && notice == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        if (status != null) {
          return Padding(
            key: const Key('voice-status'),
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              Icon(AppIcons.audio, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(child: Text(status, style: TextStyle(color: scheme.primary, fontSize: 13))),
            ]),
          );
        }
        final needsModel = controller.refusal == VoiceRefusal.needsModel;
        final progress = managed?.progress;
        return Container(
          key: const Key('voice-notice'),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Expanded(
              child: Text(
                needsModel && progress != null
                    ? '正在下载本机识别模型 ${_percent(progress.done, progress.total)}${progress.verifying ? '（校验中）' : ''}'
                    : (needsModel && managed?.ready == true ? '本机识别模型已就绪，按住说话' : notice!),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            if (needsModel && managed != null && progress == null && !managed.ready)
              TextButton(key: const Key('voice-download'), onPressed: managed.download, child: const Text('下载')),
            IconButton(
              tooltip: '关闭',
              visualDensity: VisualDensity.compact,
              icon: const Icon(AppIcons.close, size: 16),
              onPressed: controller.dismiss,
            ),
          ]),
        );
      },
    );
  }
}

String _percent(int done, int total) => total <= 0 ? '' : '${(done * 100 / total).clamp(0, 100).toStringAsFixed(0)}%';
