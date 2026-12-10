// 外屏的可用区与摄像头避让（F044 FR-019 / AC-025，定稿交互稿 AG-18「几何」、spec §7「外屏改版」第五 / 六版）。
//
// MIX Flip 2 外屏 371.7 × 428.3 dp；App 窗口是左列（外屏增强模组 MixFlip2Pill 下 249.2 × 419.1 dp，原厂 249.2 × 393.2 dp，
// 缩放兼容 311 × 535 dp）；右上是系统原生卡片，右下是两颗镜头（模组在那里画药丸线）。药丸线、刻度与系统卡片属于系统 / 模组的
// 装饰层，App 不画、也不去猜：只按系统真实报告的区域避让——
//   1. 窗口里有系统报告的显示切口（`MediaQuery.displayFeaturesOf` 的 `DisplayFeatureType.cutout`，逻辑像素，落在右下半区）：
//      内容区止于切口左边（原生铺满 372 dp 宽、`layoutInDisplayCutoutMode` 绘入右下矩形时；T048 真机验证）；
//   2. 否则窗口里没有摄像头（左列窗口、缩放兼容窗口、分屏小窗）：内容区为整个窗口宽。
// 上下的系统栏按 `MediaQuery.padding` 让开（模组下外屏应用顶部只留 30 px，原厂有一条状态栏）。
import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureType;

import 'package:flutter/widgets.dart';

/// 内容与切口之间的留白。
const glanceGap = 8.0;

/// 系统边缘手势区：从窗口边缘这么近起手的拖动不翻页（交互稿 f044-go-cover2-edge）。
const glanceEdgeExclusion = 14.0;

class GlanceGeometry {
  const GlanceGeometry({required this.size, required this.contentWidth, this.camera});
  final Size size;

  /// 内容区宽度（从窗口左边起）。
  final double contentWidth;

  /// 要避开的摄像头区（窗口坐标）；null = 窗口里没有摄像头。
  final Rect? camera;
}

/// 系统报告的、与窗口相交且落在右下半区的显示切口。
Rect? coverCutoutOf(List<DisplayFeature> features, Size size) {
  final window = Offset.zero & size;
  for (final f in features) {
    if (f.type != DisplayFeatureType.cutout) continue;
    final b = f.bounds.intersect(window);
    if (b.isEmpty || b.width <= 0 || b.height <= 0) continue;
    if (b.right < size.width * 0.75 || b.bottom < size.height * 0.75) continue;
    return b;
  }
  return null;
}

GlanceGeometry glanceGeometryOf(Size size, {List<DisplayFeature> features = const []}) {
  final cutout = coverCutoutOf(features, size);
  if (cutout != null) return GlanceGeometry(size: size, contentWidth: math.max(160.0, cutout.left - glanceGap), camera: cutout);
  return GlanceGeometry(size: size, contentWidth: size.width);
}

GlanceGeometry glanceGeometryOfContext(BuildContext context) => glanceGeometryOf(MediaQuery.sizeOf(context), features: MediaQuery.displayFeaturesOf(context));

/// 外屏页面的外框：左对齐到内容区宽度，让开上下系统栏。
class GlanceFrame extends StatelessWidget {
  const GlanceFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final geo = glanceGeometryOfContext(context);
    final pad = MediaQuery.paddingOf(context);
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: geo.contentWidth,
        height: geo.size.height,
        child: Padding(padding: EdgeInsets.only(top: pad.top, bottom: pad.bottom), child: child),
      ),
    );
  }
}
