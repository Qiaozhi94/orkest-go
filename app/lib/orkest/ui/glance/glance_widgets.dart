// 外屏的共用小件（F044 FR-019 / AC-025，定稿交互稿 AG-18–AG-30）：状态记号（颜色与形状优先，文字只进无障碍标签）、按钮、
// 页头、卡片、等你的事（首页「等你」卡与详情共用同一样式：审批与提问一种卡，红线只在「允许」上带锁）。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../ui/theme/app_icons.dart';
import '../../state/inbox.dart';
import 'glance_deck.dart';
import 'glance_palette.dart';

/// 状态记号：等你 = 琥珀脉冲、出错 = 红「!」、无法确认 = 琥珀虚线环、运行中 = 蓝环转动、已停止 = 灰方块、已完成 = 绿勾、
/// 刚发出 = 蓝色空心环（交互稿 `.wg[data-st]`）。语义：label = 状态字，value = 状态名。
class GlanceMark extends StatefulWidget {
  const GlanceMark({super.key, required this.tone, this.size = 14});
  final GlanceTone tone;
  final double size;

  @override
  State<GlanceMark> createState() => _GlanceMarkState();
}

class _GlanceMarkState extends State<GlanceMark> with SingleTickerProviderStateMixin {
  AnimationController? _c;

  bool get _animated => widget.tone == GlanceTone.wait || widget.tone == GlanceTone.run;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(GlanceMark old) {
    super.didUpdateWidget(old);
    if (old.tone != widget.tone) _sync();
  }

  void _sync() {
    if (_animated) {
      _c ??= AnimationController(vsync: this, duration: Duration(milliseconds: widget.tone == GlanceTone.run ? 1100 : 1400))..repeat();
    } else {
      _c?.dispose();
      _c = null;
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final s = widget.size;
    final tone = widget.tone;
    final Widget mark = switch (tone) {
      GlanceTone.wait => AnimatedBuilder(
        animation: _c!,
        builder: (_, _) {
          final t = _c!.value;
          return CustomPaint(size: Size.square(s), painter: _Pulse(p.amber, t));
        },
      ),
      GlanceTone.run => AnimatedBuilder(
        animation: _c!,
        builder: (_, _) => Transform.rotate(
          angle: _c!.value * 2 * math.pi,
          child: CustomPaint(size: Size.square(s), painter: _Arc(p.blue, p.track)),
        ),
      ),
      GlanceTone.error => Container(
        width: s,
        height: s,
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: p.red),
        child: Text('!', style: TextStyle(fontSize: s * 0.72, height: 1, fontWeight: FontWeight.w900, color: p.on)),
      ),
      GlanceTone.unknown => CustomPaint(size: Size.square(s), painter: _Dashed(p.amber)),
      GlanceTone.stopped => Padding(
        padding: EdgeInsets.all(s * 0.08),
        child: Container(
          width: s * 0.84,
          height: s * 0.84,
          decoration: BoxDecoration(color: p.faint, borderRadius: BorderRadius.circular(s * 0.22)),
        ),
      ),
      GlanceTone.done => Container(
        width: s,
        height: s,
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: p.green),
        child: Icon(AppIcons.done, size: s * 0.78, color: p.on),
      ),
      GlanceTone.start => Container(
        width: s,
        height: s,
        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: p.blue, width: 2.5)),
      ),
    };
    return Semantics(
      container: true,
      label: tone.text,
      value: tone.name,
      child: ExcludeSemantics(child: SizedBox.square(dimension: s, child: Center(child: mark))),
    );
  }
}

class _Pulse extends CustomPainter {
  _Pulse(this.color, this.t);
  final Color color;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r * (0.55 + 0.45 * t), Paint()..color = color.withValues(alpha: 0.35 * (1 - t)));
    canvas.drawCircle(c, r * 0.55, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Pulse old) => old.t != t || old.color != color;
}

class _Arc extends CustomPainter {
  _Arc(this.color, this.track);
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.shortestSide * 0.18;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - w / 2);
    canvas.drawArc(rect, 0, 2 * math.pi, false, Paint()..style = PaintingStyle.stroke..strokeWidth = w..color = track);
    canvas.drawArc(rect, -math.pi / 2, math.pi * 1.2, false, Paint()..style = PaintingStyle.stroke..strokeWidth = w..strokeCap = StrokeCap.round..color = color);
  }

  @override
  bool shouldRepaint(_Arc old) => old.color != color || old.track != track;
}

class _Dashed extends CustomPainter {
  _Dashed(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.shortestSide * 0.16;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = color;
    final r = size.shortestSide / 2 - w / 2;
    const n = 6;
    for (var i = 0; i < n; i++) {
      canvas.drawArc(Rect.fromCircle(center: size.center(Offset.zero), radius: r), i * 2 * math.pi / n, math.pi / n, false, p);
    }
  }

  @override
  bool shouldRepaint(_Dashed old) => old.color != color;
}

/// 外屏按钮的几种底色。
enum GlanceBtnKind { plain, ok, blue, red, amber }

/// 外屏的圆角按钮（高 40dp；禁用时置灰）。
class GlanceBtn extends StatelessWidget {
  const GlanceBtn({super.key, required this.label, required this.onPressed, this.kind = GlanceBtnKind.plain, this.icon, this.semanticLabel, this.height = 40});
  final String label;
  final VoidCallback? onPressed;
  final GlanceBtnKind kind;
  final IconData? icon;
  final String? semanticLabel;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final (bg, fg) = switch (kind) {
      GlanceBtnKind.plain => (p.card2, p.ink),
      GlanceBtnKind.ok => (p.green, p.on),
      GlanceBtnKind.blue => (p.blue, p.dark ? p.ink : p.on),
      GlanceBtnKind.red => (p.red, p.on),
      GlanceBtnKind.amber => (p.amber, p.on),
    };
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[Icon(icon, size: 15), const SizedBox(width: 3)],
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    );
    final button = FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: p.card2.withValues(alpha: 0.6),
        disabledForegroundColor: p.faint,
        minimumSize: Size(0, height),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(height / 2)),
      ),
      child: child,
    );
    if (semanticLabel == null) return button;
    return Semantics(label: semanticLabel, button: true, enabled: onPressed != null, excludeSemantics: true, child: button);
  }
}

/// 页头：可选的返回（「‹ 首页」或返回箭头）+ 粗体标题 + 右侧。
class GlanceHeader extends StatelessWidget {
  const GlanceHeader({super.key, required this.title, this.back, this.backLabel, this.trailing});
  final String title;
  final VoidCallback? back;

  /// 返回钮的字（「‹ 首页」）；null = 返回箭头。
  final String? backLabel;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    return SizedBox(
      height: 38,
      child: Row(
        children: [
          if (back != null)
            Semantics(
              button: true,
              label: backLabel == null ? '返回' : '回首页',
              excludeSemantics: true,
              child: InkWell(
                key: Key(backLabel == null ? 'glance-back' : 'glance-home-back'),
                onTap: back,
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
                  child: backLabel == null
                      ? Icon(AppIcons.back, size: 24, color: p.blue)
                      : Text(backLabel!, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.blue)),
                ),
              ),
            )
          else
            const SizedBox(width: 10),
          Expanded(
            child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: p.ink)),
          ),
          ?trailing,
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

/// 卡片右侧的等宽时间：距最近活动多久（`40s` / `12m` / `1h` / `2d`）。
String glanceAgoShort(int at, int now) {
  final s = ((now - at) / 1000).floor();
  if (s < 0) return '0s';
  if (s < 60) return '${s}s';
  if (s < 3600) return '${s ~/ 60}m';
  if (s < 86400) return '${s ~/ 3600}h';
  return '${s ~/ 86400}d';
}

/// 一件事的问题：审批写「允许运行 … ？」，提问写题目，推荐写摘要。
String askQuestionOf(InboxItem it) {
  if (it.approval != null) {
    return it.redLine ? '这条命令命中红线，允许运行吗？' : '允许运行这条命令？';
  }
  if (it.input != null) {
    final q = it.questions.firstOrNull?['question'];
    if (q is String && q.isNotEmpty) return q;
    final m = it.input!.message;
    if (m != null && m.isNotEmpty) return m;
  }
  return it.entry.summary;
}

/// 审批的命令（详情里另起一行等宽显示）。
String? askCommandOf(InboxItem it) {
  final cmd = it.approval?.subject?['command'];
  return cmd is String && cmd.isNotEmpty ? cmd : null;
}

/// 等你的事（首页「等你」卡与详情共用）：问题（首页最多 3 行、详情完整）+「拒绝 / 允许」或
/// 「回答 ›」（首页）/ 选项（详情）。审批与提问同一样式。
class GlanceAsk extends StatelessWidget {
  const GlanceAsk({
    super.key,
    required this.item,
    required this.onCard,
    required this.blocked,
    required this.result,
    required this.onAllow,
    required this.onDeny,
    this.onAnswer,
    this.onPick,
  });
  final InboxItem item;

  /// 首页卡上：问题最多 3 行、提问只给「回答 ›」。
  final bool onCard;

  /// 置灰的原因（断线、已处理）。
  final String? blocked;
  final ItemResult? result;
  final VoidCallback onAllow;
  final VoidCallback onDeny;
  final VoidCallback? onAnswer;

  /// 详情里点选项（单题单选）：选项 id 或 label。
  final void Function(String value)? onPick;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final it = item;
    final busy = result?.state == ResultState.sending;
    final disabled = blocked != null || busy;
    final q = askQuestionOf(it);
    final cmd = askCommandOf(it);
    final List<Widget> acts;
    if (it.approval != null) {
      acts = [
        Row(
          children: [
            Expanded(child: GlanceBtn(label: '拒绝', onPressed: disabled ? null : onDeny)),
            const SizedBox(width: 6),
            Expanded(
              child: GlanceBtn(
                key: Key('glance-allow:${it.id}'),
                label: '允许',
                kind: GlanceBtnKind.ok,
                semanticLabel: '允许',
                onPressed: disabled ? null : onAllow,
              ),
            ),
          ],
        ),
      ];
    } else if (onCard || onPick == null) {
      acts = [GlanceBtn(label: it.input != null ? '回答 ›' : '处理 ›', kind: GlanceBtnKind.blue, onPressed: disabled ? null : onAnswer)];
    } else {
      final qs = it.questions;
      final first = qs.firstOrNull;
      final opts = ((first?['options'] as List?) ?? const []).whereType<Map>().toList();
      final single = qs.length == 1 && first?['multiSelect'] != true;
      acts = [
        if (single)
          for (final o in opts)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: GlanceBtn(label: o['label'] as String, onPressed: disabled ? null : () => onPick!((o['id'] as String?) ?? (o['label'] as String))),
            ),
        if (!single || opts.isEmpty) Text('用下面的输入框回答', style: TextStyle(fontSize: 12, color: p.mute)),
      ];
    }
    final resultLine = result != null && result!.state != ResultState.sending
        ? Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(result!.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: p.mute)),
          )
        : null;
    final question = Text(
      q,
      maxLines: onCard ? 3 : null,
      overflow: onCard ? TextOverflow.ellipsis : null,
      style: TextStyle(fontSize: 14, height: 1.35, fontWeight: FontWeight.w600, color: p.ink),
    );
    if (onCard) {
      // 首页卡上：问题占满按钮以上的空间（最多 3 行），按钮固定在卡底，不被长问题顶走。
      return Column(
        key: Key('glance-ask:${it.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [question, ?resultLine]),
          ),
          ...acts,
        ],
      );
    }
    return Column(
      key: Key('glance-ask:${it.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        question,
        if (!onCard && cmd != null) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(8)),
            child: Text(cmd, style: coverMono.copyWith(fontSize: 12, color: p.ink)),
          ),
        ],
        if (!onCard && it.approval?.redLineLabel != null) ...[
          const SizedBox(height: 4),
          Text(it.approval!.redLineLabel!, style: TextStyle(fontSize: 12, color: p.mute)),
        ],
        const SizedBox(height: 8),
        ...acts,
        ?resultLine,
      ],
    );
  }
}
