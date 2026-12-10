// 外屏的卡片（F044 FR-019 / AC-025，定稿交互稿 AG-18 / AG-20 / AG-21 的 `.wc` / `.wsw`）：Watch 式大圆角，一张卡一件事——
// 状态记号、标题、等宽时间，不写状态字；首页最前一张「等你」放大、完整显示问题（最多 3 行）与「拒绝 / 允许」或「回答 ›」；
// 刚发出的卡带「停止」。任务 / 会话卡片页的卡在卡上左滑露出按状态的按钮：进行中 = 「停止」、已结束 = 「归档」。
// 系统锁屏时外屏只有系统锁屏（App 不在锁屏上显示，用户 2026-12-02）；解锁后即本界面，没有「锁着」的变体。
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'glance_deck.dart';
import 'glance_palette.dart';
import 'glance_widgets.dart';
import '../../../ui/theme/app_icons.dart';

/// 卡片高度（按字号放大；首页按它放满一屏）。
double glanceScale(BuildContext context) => MediaQuery.textScalerOf(context).scale(14) / 14;
double compactCardHeight(BuildContext context) => 46 * glanceScale(context);
double startCardHeight(BuildContext context) => 84 * glanceScale(context);
double bigCardHeight(BuildContext context) => 176 * glanceScale(context);

/// 一张卡（不含左滑）。[ask] 为放大卡里的等你的事。
class GlanceTile extends StatelessWidget {
  const GlanceTile({
    super.key,
    required this.card,
    required this.now,
    required this.onTap,
    this.ask,
    this.onStop,
    this.height,
  });
  final GlanceCard card;
  final int now;
  final VoidCallback onTap;
  final Widget? ask;

  /// 刚发出的卡上的「停止」。
  final VoidCallback? onStop;

  /// 固定高度（首页按高度放满时给）；null = 按内容。
  final double? height;

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final c = card;
    final time = c.tone == GlanceTone.start ? '' : glanceAgoShort(c.lastActivityAt, now);
    final title = c.title;
    final head = Row(
      children: [
        GlanceMark(key: Key('glance-mark:${c.id}'), tone: c.tone),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            maxLines: ask != null ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, height: 1.25, color: p.ink),
          ),
        ),
        if (time.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(time, style: coverMono.copyWith(fontSize: 12, color: p.mute)),
        ],
      ],
    );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: height == null ? MainAxisSize.min : MainAxisSize.max,
      children: [
        head,
        if (ask != null) ...[const SizedBox(height: 8), if (height != null) Expanded(child: ask!) else ask!],
        if (c.tone == GlanceTone.start) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: Text(c.keyText, style: coverMono.copyWith(fontSize: 11.5, color: p.faint))),
              GlanceBtn(key: Key('glance-stop:${c.id}'), label: '停止', icon: AppIcons.stop, kind: GlanceBtnKind.amber, height: 32, onPressed: onStop),
            ],
          ),
        ],
      ],
    );
    return Semantics(
      key: Key('glance-card:${c.id}'),
      container: true,
      button: true,
      label: glanceAriaOf(c, time),
      child: Material(
        color: p.card,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: height,
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 11, 12, 11), child: body),
          ),
        ),
      ),
    );
  }
}

/// 只接受向左起手的横向拖动（卡片关着时）：向右的拖动留给翻页（任务页右滑回首页）。
class _LeftDrag extends HorizontalDragGestureRecognizer {
  _LeftDrag(this.allowRight);
  final bool Function() allowRight;

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind pointerDeviceKind, double? deviceTouchSlop) =>
      super.hasSufficientGlobalDistanceToAccept(pointerDeviceKind, deviceTouchSlop) && (globalDistanceMoved < 0 || allowRight());
}

/// 卡片页的一张卡：在卡上左滑露出「停止」（进行中）或「归档」（已结束），点了才执行；再右滑或点卡收起。
class GlanceSwipeCard extends StatefulWidget {
  const GlanceSwipeCard({super.key, required this.card, required this.child, required this.onAction, this.enabled = true});
  final GlanceCard card;
  final Widget child;

  /// 点露出的按钮。
  final VoidCallback onAction;

  /// 不能左滑（如 Host 只读时）。
  final bool enabled;

  @override
  State<GlanceSwipeCard> createState() => _GlanceSwipeCardState();
}

const _actionWidth = 84.0;

class _GlanceSwipeCardState extends State<GlanceSwipeCard> {
  double _dx = 0;
  bool get _open => _dx <= -_actionWidth / 2;

  void _settle(double velocity) {
    setState(() => _dx = (velocity < -300 || (_dx < -_actionWidth / 2 && velocity <= 300)) ? -_actionWidth : 0);
  }

  @override
  Widget build(BuildContext context) {
    final p = CoverPalette.of(context);
    final stop = widget.card.tone.live;
    final label = stop ? '停止' : '归档';
    final opened = _dx <= -_actionWidth + 1;
    return RawGestureDetector(
      gestures: {
        if (widget.enabled)
          _LeftDrag: GestureRecognizerFactoryWithHandlers<_LeftDrag>(
            () => _LeftDrag(() => _dx < 0),
            (r) => r
              ..onUpdate = ((d) => setState(() => _dx = (_dx + d.delta.dx).clamp(-_actionWidth, 0)))
              ..onEnd = ((d) => _settle(d.velocity.pixelsPerSecond.dx)),
          ),
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: _actionWidth - 6,
                child: Semantics(
                  button: true,
                  label: stop ? '停止这一轮' : '归档',
                  excludeSemantics: true,
                  child: Material(
                    key: Key('glance-swact:${widget.card.id}'),
                    color: stop ? p.amber : p.red,
                    borderRadius: BorderRadius.circular(22),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(22),
                      onTap: opened
                          ? () {
                              setState(() => _dx = 0);
                              widget.onAction();
                            }
                          : null,
                      child: Center(
                        child: Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: p.on)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Transform.translate(
            offset: Offset(_dx, 0),
            child: _open
                ? GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => setState(() => _dx = 0), child: AbsorbPointer(child: widget.child))
                : widget.child,
          ),
        ],
      ),
    );
  }
}
