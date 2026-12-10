// 半开（桌面）姿态（F044 UX-005、T040，design §6「铰链与姿态」）：折痕水平时，对话与 Room 改上下分区——上半是消息流，
// 下半是输入框与审批按钮，两半都不压在折痕上。折痕位置是窗口坐标，本组件量出自己在窗口里的位置后对齐。
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'window_tier.dart';

/// 当前窗口的桌面姿态折痕（没有为 null）。
Rect? tabletopFoldOfContext(BuildContext context) => tabletopFoldOf(MediaQuery.displayFeaturesOf(context), MediaQuery.sizeOf(context));

class TabletopSplit extends StatefulWidget {
  const TabletopSplit({super.key, required this.fold, required this.top, required this.bottom});

  /// 折痕（窗口坐标）。
  final Rect fold;
  final Widget top;
  final Widget bottom;

  @override
  State<TabletopSplit> createState() => _TabletopSplitState();
}

class _TabletopSplitState extends State<TabletopSplit> {
  /// 本组件左上角在窗口里的纵坐标（布局后量出；量出之前按 0 估计）。
  double _originY = 0;

  void _measure(Duration _) {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final y = box.localToGlobal(Offset.zero).dy;
    if ((y - _originY).abs() > 0.5) setState(() => _originY = y);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback(_measure);
    return LayoutBuilder(builder: (context, c) {
      final topH = (widget.fold.top - _originY).clamp(0.0, c.maxHeight);
      final gap = math.min(widget.fold.height, c.maxHeight - topH);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(key: const Key('tabletop-top'), height: topH, child: widget.top),
        SizedBox(key: const Key('tabletop-fold'), height: gap),
        Expanded(key: const Key('tabletop-bottom'), child: widget.bottom),
      ]);
    });
  }
}
