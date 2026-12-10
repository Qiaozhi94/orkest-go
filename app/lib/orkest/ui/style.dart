// 视觉（F044 design §6）：沿用 dsh-go 的取向——浅色雾蓝底、主色 #4B67B4、圆角 6 / 10 / 14 / 20 / 28；深色同 night 一组。
// dsh-go 的设计系统（lib/ui/theme/，待接入）接入前，这里先给 Material 3 主题与几个语义色。
import 'package:flutter/material.dart';

abstract final class AgColors {
  static const seed = Color(0xFF4B67B4);
  static const userBubble = Color(0xFFD9E4FD);
  static const warning = Color(0xFFE5A50A);
  static const danger = Color(0xFFC62828);
  static const success = Color(0xFF2E7D32);
  static const mistTop = Color(0xFFEBF1FE);
  static const mistBottom = Color(0xFFF6F7FC);
}

ThemeData agTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: AgColors.seed, brightness: b);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: b == Brightness.light ? AgColors.mistBottom : null,
    cardTheme: const CardThemeData(margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14)))),
  );
}

/// 结果行 / 状态的语义色。
Color toneColor(BuildContext context, String tone) => switch (tone) {
      'ok' => AgColors.success,
      'warn' => AgColors.warning,
      'bad' => AgColors.danger,
      _ => Theme.of(context).colorScheme.onSurfaceVariant,
    };
