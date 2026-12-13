// 外屏的输入（F044 FR-019 / AC-025，FR-011；定稿交互稿 AG-22–AG-24、AG-29）：语音不进单独页面——点「说话」开始、再点「结束」
// （单次最长 60 s，到点自动结束），录音时输入框上方一条状态条（识别方式 · 波形 · 计时 · ✕）；识别结果**追加进输入框**，用户确认后
// 点 ↑ 才发送，从不自动发出；识别失败只在状态条写原因、不改输入框。录音期间外屏不翻页（调用方读 [CoverVoice.recording]）。
// 识别经 T017 的语音管线 `voice/voice_input.dart`（与 Room 输入框同一个、同一套识别方式）；发送由调用方给出。
//
// 系统与本机识别在录音时显示临时结果，云端整段识别在结束后填稿。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../state/drafts.dart';
import '../../voice/voice_input.dart';
import '../../voice/voice_seams.dart';
import 'glance_palette.dart';

/// 单次录音的上限。
const coverVoiceLimit = Duration(seconds: 60);

/// 外屏的输入状态：各输入框的草稿（按 key：`new` = 新建页，其余 = 卡片 id）、正在录的那一个、状态条。
class CoverVoice extends ChangeNotifier {
  CoverVoice(this.input, {required this.drafts, DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    drafts.addListener(_notify);
  }

  /// 语音管线（全 App 一个麦克风：一次只录一个输入框）。
  final VoiceInput input;
  final DateTime Function() _clock;
  VoiceSession? _session;
  Timer? _tick;
  Timer? _limit;
  Timer? _silence;
  StreamSubscription<VoiceCaptureUpdate>? _progress;
  String partial = '';
  DateTime? _startedAt;
  bool _disposed = false;

  final DraftStore drafts;

  /// 状态条属于哪个输入框（录音中或失败原因还没关掉）。
  String? stripKey;

  /// 正在录音。
  bool recording = false;

  /// 识别中（结束录音之后、结果回来之前）。
  bool recognizing = false;

  /// 失败原因（只写在状态条上）。
  String? error;

  /// 已录多久（秒）。
  int get seconds => _startedAt == null ? 0 : _clock().difference(_startedAt!).inSeconds.clamp(0, coverVoiceLimit.inSeconds);

  /// 状态条上的识别方式。
  String get engineLabel => voiceEngineLabels[input.engine] ?? '语音';

  String draftOf(String key) => drafts.snapshot(key)?.text ?? '';

  void setDraft(String key, String text) {
    drafts.set(key, text);
  }

  void clearDraft(String key, int version) {
    drafts.clear(key, version);
  }

  bool stripFor(String key) => stripKey == key;

  /// 点麦克风：没在录就开始，在录（同一个输入框）就结束。
  void toggle(String key) {
    if (recording && stripKey == key) {
      unawaited(stop());
    } else if (!recording && !recognizing) {
      _start(key);
    }
  }

  void _start(String key) {
    stripKey = key;
    error = null;
    final session = input.begin(live: true);
    partial = '';
    _progress = session.progress.listen((update) {
      if (!identical(_session, session) || !recording) return;
      switch (update) {
        case VoiceCaptureEnd():
          unawaited(stop());
        case VoiceCaptureText(:final text):
          partial = text;
          _notify();
        case VoiceCaptureSpeech():
          _silence?.cancel();
          _silence = Timer(const Duration(seconds: 2), () => unawaited(stop()));
        case VoiceCapturePcm():
          break;
      }
    });
    _session = session;
    recording = true;
    _startedAt = _clock();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _notify());
    _limit?.cancel();
    _limit = Timer(coverVoiceLimit, () {
      if (identical(_session, session) && recording) unawaited(stop());
    });
    _notify();
    unawaited(session.started.then((s) {
      if (!identical(_session, session) || s is! VoiceRefused) return;
      // 没能开始（没 Key、模型没下载、没权限、正忙）：不录音，状态条写原因。
      _endTimers();
      recording = false;
      _session = null;
      error = s.message;
      _notify();
    }));
  }

  /// 结束录音并识别：结果追加进该输入框；失败写在状态条上。
  Future<void> stop() async {
    final session = _session;
    final key = stripKey;
    if (!recording || session == null || key == null) return;
    _endTimers();
    recording = false;
    recognizing = true;
    _notify();
    final r = await session.finish();
    if (!identical(_session, session)) return;
    _session = null;
    recognizing = false;
    switch (r) {
      case VoiceText(:final text):
        final have = draftOf(key);
        drafts.set(key, have.isEmpty ? text : '$have$text');
        error = null;
        stripKey = null;
      case VoiceProblem(:final message):
        error = message;
      case VoiceAborted():
        stripKey = null;
    }
    _notify();
  }

  /// 状态条的 ✕：录音中丢弃这一次；失败时关掉原因。输入框不动。
  void cancel() {
    final s = _session;
    _session = null;
    _endTimers();
    recording = false;
    recognizing = false;
    error = null;
    stripKey = null;
    if (s != null) unawaited(s.cancel());
    _notify();
  }

  void _endTimers() {
    _tick?.cancel();
    _tick = null;
    _limit?.cancel();
    _limit = null;
    _silence?.cancel();
    _silence = null;
    unawaited(_progress?.cancel());
    _progress = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    drafts.removeListener(_notify);
    _endTimers();
    final s = _session;
    _session = null;
    if (s != null) unawaited(s.cancel());
    super.dispose();
  }
}

/// 录音时输入框上方的状态条：识别方式 · 波形 · 计时 · ✕；失败时只写原因 + ✕。
class GlanceVoiceStrip extends StatelessWidget {
  const GlanceVoiceStrip({super.key, required this.voice});
  final CoverVoice voice;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final err = voice.error;
    final s = voice.seconds;
    return Semantics(
      key: const Key('glance-strip'),
      container: true,
      liveRegion: true,
      label: err ?? (voice.recognizing ? '正在识别' : '正在听 · ${voice.engineLabel}'),
      child: Container(
        height: 34,
        padding: const EdgeInsets.only(left: 10),
        decoration: BoxDecoration(color: err != null ? p.errBg : p.recBg, borderRadius: BorderRadius.circular(17)),
        child: Row(
          children: [
            if (err != null)
              Expanded(
                child: Text(err, key: const Key('glance-strip-error'), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.ink)),
              )
            else ...[
              Text(voice.engineLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: p.recInk)),
              const SizedBox(width: 6),
              for (var i = 0; i < 4; i++)
                Container(
                  width: 3,
                  height: voice.recognizing ? 4 : 6.0 + ((s + i) % 3) * 4,
                  margin: const EdgeInsets.only(right: 2),
                  decoration: BoxDecoration(color: p.recInk, borderRadius: BorderRadius.circular(2)),
                ),
              const SizedBox(width: 6),
              Text('0:${s.toString().padLeft(2, '0')}', style: coverMono.copyWith(fontSize: 12, color: p.recInk)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(voice.recognizing ? '识别中…' : voice.partial, key: const Key('glance-voice-partial'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.mute)),
              ),
            ],
            Semantics(
              button: true,
              label: err != null ? '关闭' : '取消这次录音',
              excludeSemantics: true,
              child: InkWell(
                key: const Key('glance-strip-cancel'),
                onTap: voice.cancel,
                customBorder: const CircleBorder(),
                child: SizedBox(width: 34, height: 34, child: Icon(AppIcons.close, size: 16, color: p.mute)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 输入区（新建页与详情共用）：目标行 → 状态条 → 输入框（新建页常驻加高；详情默认语音、笔形钮才出）→「说话」+ ↑ + 笔形钮。
class GlanceComposer extends StatefulWidget {
  const GlanceComposer({
    super.key,
    required this.voice,
    required this.draftKey,
    this.targetKey,
    required this.target,
    required this.onSend,
    this.retryLabel,
    this.clearOnSend = true,
    this.tall = false,
    this.blocked,
    this.result,
  });
  final CoverVoice voice;
  final String draftKey;
  final String? targetKey;
  String get storageKey => targetKey ?? draftKey;

  /// 目标行：「新任务 · atelier」「回复 ATL-12 · Codex」。
  final String target;

  /// 点 ↑：把草稿交给调用方发送；返回 true = Host 已接受（清空草稿）。
  final Future<bool> Function(String text) onSend;
  final String? retryLabel;
  final bool clearOnSend;

  /// 新建页：输入框常驻、约占页面一半。
  final bool tall;

  /// 发送置灰的原因（断线等）。
  final String? blocked;

  /// 上一次发送的结果（「已发送」只在 Host 返回后出现）。
  final String? result;

  @override
  State<GlanceComposer> createState() => _GlanceComposerState();
}

class _GlanceComposerState extends State<GlanceComposer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _typing = false;
  bool _sending = false;

  CoverVoice get v => widget.voice;

  @override
  void initState() {
    super.initState();
    _text.text = v.draftOf(widget.storageKey);
    v.addListener(_pull);
  }

  @override
  void didUpdateWidget(GlanceComposer old) {
    super.didUpdateWidget(old);
    if (!identical(old.voice, widget.voice)) {
      old.voice.removeListener(_pull);
      v.addListener(_pull);
    }
    if (old.storageKey != widget.storageKey || !identical(old.voice, widget.voice)) {
      _typing = false;
      _text.text = v.draftOf(widget.storageKey);
    }
  }

  /// 识别结果追加进了草稿：同步到文字框。
  void _pull() {
    final d = v.draftOf(widget.storageKey);
    if (d != _text.text) _text.text = d;
  }

  @override
  void dispose() {
    v.removeListener(_pull);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final voice = v;
    final key = widget.storageKey;
    final draft = voice.drafts.snapshot(key);
    if (_sending || (widget.retryLabel == null && (draft == null || draft.text.trim().isEmpty))) return;
    setState(() => _sending = true);
    try {
      final clearOnSend = widget.clearOnSend;
      if (await widget.onSend(draft?.text.trim() ?? '') && clearOnSend && draft != null) voice.clearDraft(key, draft.version);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final key = widget.draftKey;
    final storage = widget.storageKey;
    final draft = v.draftOf(storage);
    final mine = v.stripFor(storage);
    final recording = v.recording && mine;
    final showBox = widget.tall || _typing;
    final hasSendAction = widget.retryLabel != null || draft.trim().isNotEmpty;
    final canSend = hasSendAction && !v.recording && !v.recognizing && widget.blocked == null && !_sending;
    final box = TextField(
      key: Key('glance-input:$key'),
      controller: _text,
      focusNode: _focus,
      readOnly: !_typing,
      maxLines: widget.tall ? null : 3,
      minLines: widget.tall ? null : 1,
      expands: widget.tall,
      textAlignVertical: TextAlignVertical.top,
      // 不带横向留白：详情在横向翻页里，默认的 20dp 留白会让聚焦时把页面滚到别的一页。
      scrollPadding: EdgeInsets.zero,
      onChanged: (t) => v.setDraft(storage, t),
      onTap: widget.tall && !_typing ? () => setState(() => _typing = true) : null,
      style: TextStyle(fontSize: 14, height: 1.4, color: p.ink),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: p.card,
        hintText: widget.tall ? '点「说话」，或点右侧笔形钮打字' : '输入…',
        hintStyle: TextStyle(fontSize: 13, color: p.faint),
        contentPadding: const EdgeInsets.all(10),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      ),
    );
    return Column(
      key: Key('glance-composer:$key'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: widget.tall ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Text(widget.target, key: const Key('glance-target'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.mute)),
        const SizedBox(height: 4),
        if (mine && (v.recording || v.recognizing || v.error != null)) ...[GlanceVoiceStrip(voice: v), const SizedBox(height: 6)],
        if (widget.tall)
          Expanded(child: box)
        else if (showBox)
          box
        else if (draft.isNotEmpty)
          Container(
            key: Key('glance-draft:$key'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(14)),
            child: Text(draft, style: TextStyle(fontSize: 14, height: 1.4, color: p.ink)),
          ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label: recording ? '结束说话' : '开始说话',
                excludeSemantics: true,
                child: GestureDetector(
                  key: Key('glance-mic:$key'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => v.toggle(storage),
                  child: Container(
                    height: 42,
                    decoration: BoxDecoration(color: recording ? p.red : p.card2, borderRadius: BorderRadius.circular(21)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(recording ? AppIcons.stop : AppIcons.voice, size: 18, color: recording ? p.on : p.ink),
                        const SizedBox(width: 4),
                        Text(recording ? '结束' : '说话', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: recording ? p.on : p.ink)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (hasSendAction && !v.recording) ...[
              const SizedBox(width: 6),
              Semantics(
                button: true,
                enabled: canSend,
                label: widget.retryLabel ?? '发送',
                excludeSemantics: true,
                child: InkWell(
                  key: Key('glance-send:$key'),
                  onTap: canSend ? _send : null,
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: canSend ? p.blue : p.card2),
                    child: Icon(widget.retryLabel == null ? AppIcons.send : AppIcons.refresh, size: 20, color: canSend ? (p.dark ? p.ink : p.on) : p.faint),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: '打字',
              excludeSemantics: true,
              child: InkWell(
                key: Key('glance-pen:$key'),
                onTap: () {
                  setState(() => _typing = !_typing);
                  // 文字框排好版之后再聚焦：同一帧里聚焦时光标位置还没算出来，「把光标露出来」会把横向翻页的详情滚到别的一页。
                  if (_typing) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _typing) _focus.requestFocus();
                    });
                  } else {
                    _focus.unfocus();
                  }
                },
                customBorder: const CircleBorder(),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: _typing ? p.tint : p.card2),
                  child: Icon(AppIcons.edit, size: 18, color: p.ink),
                ),
              ),
            ),
          ],
        ),
        if (widget.blocked != null || widget.result != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              widget.blocked ?? widget.result!,
              key: const Key('glance-send-result'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: p.mute),
            ),
          ),
      ],
    );
  }
}
