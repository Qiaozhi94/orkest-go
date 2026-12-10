// 外屏调色板（F044 AC-025，定稿交互稿 AG-18–AG-30 的 `--w-*` 变量）：跟随系统主题——浅色 = iOS 浅色 + dsh-go 雾蓝，
// 状态色取更深一档保证浅底对比度；深色 = 纯黑底（OLED 省电、彩色状态点最醒目，与 watchOS 一致）。外屏组件一律从这里取色，
// 不直接用 Material 的 colorScheme（外屏是另一套手表式视觉）。
import 'package:flutter/material.dart';

class CoverPalette {
  const CoverPalette({
    required this.dark,
    required this.bg,
    required this.card,
    required this.card2,
    required this.track,
    required this.ink,
    required this.mute,
    required this.faint,
    required this.blue,
    required this.amber,
    required this.red,
    required this.green,
    required this.yellow,
    required this.on,
    required this.tint,
    required this.well,
    required this.recBg,
    required this.recInk,
    required this.errBg,
  });

  final bool dark;
  final Color bg;
  final Color card;
  final Color card2;
  final Color track;
  final Color ink;
  final Color mute;
  final Color faint;
  final Color blue;
  final Color amber;
  final Color red;
  final Color green;
  final Color yellow;

  /// 实色状态底（绿 / 红 / 琥珀）上的文字色。
  final Color on;

  /// 蓝色调的浅底（行为胶囊、自己发的消息）。
  final Color tint;

  /// 命令井。
  final Color well;

  /// 录音状态条。
  final Color recBg;
  final Color recInk;

  /// 识别失败的状态条。
  final Color errBg;

  static const light = CoverPalette(
    dark: false,
    bg: Color(0xFFF2F4F8),
    card: Color(0xFFFFFFFF),
    card2: Color(0xFFE6E9F0),
    track: Color(0xFFD4D8E1),
    ink: Color(0xFF14171F),
    mute: Color(0xFF555B67),
    faint: Color(0xFF868B96),
    blue: Color(0xFF0066D6),
    amber: Color(0xFFC26A00),
    red: Color(0xFFD92D20),
    green: Color(0xFF1F8F44),
    yellow: Color(0xFFB98A00),
    on: Color(0xFFFFFFFF),
    tint: Color(0xFFDCE7FF),
    well: Color(0xFFEEF1F6),
    recBg: Color(0xFFFFE4E1),
    recInk: Color(0xFFB42318),
    errBg: Color(0xFFFFF1D6),
  );

  static const black = CoverPalette(
    dark: true,
    bg: Color(0xFF000000),
    card: Color(0xFF1C1C1E),
    card2: Color(0xFF2C2C2E),
    track: Color(0xFF3A3A3C),
    ink: Color(0xFFF5F5F7),
    mute: Color(0xFFA1A1A8),
    faint: Color(0xFF6E6E75),
    blue: Color(0xFF0A84FF),
    amber: Color(0xFFFF9F0A),
    red: Color(0xFFFF453A),
    green: Color(0xFF30D158),
    yellow: Color(0xFFFFD60A),
    on: Color(0xFF000000),
    tint: Color(0xFF1A3A66),
    well: Color(0xFF111111),
    recBg: Color(0xFF2A1414),
    recInk: Color(0xFFFFB3AD),
    errBg: Color(0xFF2B2210),
  );

  /// 当前主题对应的调色板（App 跟随系统明暗，外屏随之）。
  static CoverPalette of(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? black : light;
}

/// 等宽数字（时间、百分比、计数）。
const coverMono = TextStyle(fontFamily: 'monospace', fontFeatures: [FontFeature.tabularFigures()]);
