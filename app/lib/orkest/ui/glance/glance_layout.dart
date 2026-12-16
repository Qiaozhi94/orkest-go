// 外屏的可用区由窗口实际收到的系统 inset 和显示切口决定（F044 FR-019 / AC-025）。
// 已裁好的左列、缩放兼容窗口和分屏小窗可能没有切口，直接使用剩余窗口。
import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureType;

import 'package:flutter/widgets.dart';

/// 内容与切口之间的留白。
const glanceGap = 8.0;

/// 系统边缘手势区：从窗口边缘这么近起手的拖动不翻页（交互稿 f044-go-cover2-edge）。
const glanceEdgeExclusion = 14.0;

class GlanceGeometry {
  const GlanceGeometry(this.safeRect, this.camera);

  final Rect safeRect;
  final Rect? camera;

  double get contentWidth => safeRect.width;
}

GlanceGeometry glanceGeometryOf(
  Size size, {
  List<DisplayFeature> features = const [],
  EdgeInsets insets = EdgeInsets.zero,
}) {
  final window = Offset.zero & size;
  var safe = Rect.fromLTRB(
    math.min(insets.left, size.width),
    math.min(insets.top, size.height),
    math.max(insets.left, size.width - insets.right).clamp(0.0, size.width),
    math.max(insets.top, size.height - insets.bottom).clamp(0.0, size.height),
  );
  Rect? camera;
  for (final feature in features) {
    if (feature.type != DisplayFeatureType.cutout) continue;
    final cutout = feature.bounds.intersect(window);
    if (cutout.isEmpty) continue;
    camera ??= cutout;
    // 先扣系统 inset。切口已被系统让开的窗口无需再次收窄。
    if (!safe.overlaps(cutout)) continue;
    final regions = [
      Rect.fromLTRB(safe.left, safe.top, math.max(safe.left, cutout.left - glanceGap), safe.bottom),
      Rect.fromLTRB(math.min(safe.right, cutout.right + glanceGap), safe.top, safe.right, safe.bottom),
      Rect.fromLTRB(safe.left, safe.top, safe.right, math.max(safe.top, cutout.top - glanceGap)),
      Rect.fromLTRB(safe.left, math.min(safe.bottom, cutout.bottom + glanceGap), safe.right, safe.bottom),
    ];
    safe = regions.reduce((a, b) => b.width * b.height > a.width * a.height ? b : a);
  }
  return GlanceGeometry(safe, camera);
}

GlanceGeometry glanceGeometryOfContext(BuildContext context) => glanceGeometryOf(
  MediaQuery.sizeOf(context),
  features: MediaQuery.displayFeaturesOf(context),
  insets: MediaQuery.paddingOf(context),
);

/// 页面和浮层共用的窗口坐标。父页面还可能因为键盘而缩短高度。
class GlanceFrame extends StatelessWidget {
  const GlanceFrame({super.key, required this.child, this.avoidKeyboard = false});
  final Widget child;
  final bool avoidKeyboard;

  @override
  Widget build(BuildContext context) {
    final safe = glanceGeometryOfContext(context).safeRect;
    final keyboardTop = avoidKeyboard
        ? MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom
        : safe.bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 父布局可能已经随键盘缩小，取共同边界避免重复扣减。
        final available = Rect.fromLTWH(0, 0, constraints.maxWidth, math.min(constraints.maxHeight, keyboardTop));
        final bounds = safe.intersect(available);
        if (bounds.isEmpty) return const SizedBox.shrink();
        return Stack(
          children: [
            Positioned.fromRect(
              rect: bounds,
              // BUG-20261215010：外框已按真实安全区与切口定位，消费系统 padding 防止子列表/组件二次缩窄。
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
                child: child,
              ),
            ),
          ],
        );
      },
    );
  }
}
