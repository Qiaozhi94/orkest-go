// 外屏显示上下文（F044 FR-019、Q-024，design §6 外屏内容闸）：速览档本身只看窗口尺寸（宽高都 < 600dp），唯一要平台告诉
// App 的是「这是竖折叠的外屏，还是主屏上一个宽高都小的分屏小窗」——前者提示「请打开手机使用」，后者「请放大窗口使用」。
// 平台没说（null）或没有探针时按外屏处理。原生半边（按当前显示器报告）随 T045 真机核对时接上。
import 'package:flutter/foundation.dart';

abstract interface class CoverDisplayProbe implements Listenable {
  /// true = 窗口在竖折叠的外屏上；false = 主屏上的小窗；null = 平台没说。
  bool? get onCoverDisplay;
}

/// 外屏上点到没为外屏设计的入口时的提示（Q-024）。
String coverHintOf(CoverDisplayProbe? probe) => probe?.onCoverDisplay == false ? '请放大窗口使用' : '请打开手机使用';
