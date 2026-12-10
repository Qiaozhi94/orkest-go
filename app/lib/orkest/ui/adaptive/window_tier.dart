// 窗口尺寸分档（F044 UX-005，design §6「自适应布局」）：只看窗口尺寸（dp），不看设备型号。速览 = 宽、高都 < 600（外屏、
// 分屏小窗，T044），其余交给 dsh-go 的主壳（宽屏侧栏常驻、窄屏抽屉，T063 起不再有 Orkest 自己的双栏）。另有半开姿态的
// 水平折痕判定（Room 上下分区，T040）。
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/widgets.dart';

enum WindowTier { glance, compact, medium, expanded }

WindowTier tierOf(Size size) {
  if (size.width < 600 && size.height < 600) return WindowTier.glance;
  if (size.width >= 840) return WindowTier.expanded;
  if (size.width >= 600) return WindowTier.medium;
  return WindowTier.compact;
}

/// 半开（桌面）姿态的水平折痕（`fold` / `hinge`，状态 `postureHalfOpened`，横贯窗口）。没有时为 null（T040）。
Rect? tabletopFoldOf(List<DisplayFeature> features, Size size) {
  for (final f in features) {
    if (f.type != DisplayFeatureType.fold && f.type != DisplayFeatureType.hinge) continue;
    if (f.state != DisplayFeatureState.postureHalfOpened) continue;
    final b = f.bounds;
    if (b.width >= size.width - 1 && b.width > b.height) return b;
  }
  return null;
}
