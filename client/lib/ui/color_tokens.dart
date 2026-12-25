import 'package:flutter/material.dart';

/// 不随主题强调色变化、但具有稳定产品语义的固定颜色。
///
/// 主题表面、正文、边框等仍由 Theme / AppTheme 提供；这里只承载需要跨页面
/// 保持身份的语义色，避免 Feature 或 Fx 组件自己写 Color(0x...)。
abstract final class SlowlightSemanticColor {
  /// GitHub 品牌底色，不随产品强调色变化。
  static const Color github = Color(0xFF181717);
  static const Color focus = Color(0xFF8B5CF6);
  static const Color successEmphasis = Color(0xFF4ADE80);

  /// 暖暗房护眼休息遮罩背景渐变与表盘底色（与 V2 暗房/琥珀语言一致）。
  static const Color restGradientStart = Color(0xFF101013);
  static const Color restGradientMiddle = Color(0xFF171513);
  static const Color restGradientEnd = Color(0xFF1F1A14);
  static const Color restTimerSurface = Color(0xFF1A1714);

  /// 显影琥珀语义强调色（现在线、专注进度环、激活指示与证据标注）。
  static const Color amberLight = Color(0xFFB4761C);
  static const Color amberDark = Color(0xFFE3B04B);
  static const Color amberSoftLight = Color(0xFFFBF3E4);
  static const Color amberSoftDark = Color(0xFF282117);

  /// 暖纸 / 暗房次级柔和表面与弱化元信息语义色。
  static const Color cardSubtleLight = Color(0xFFF5F3EF);
  static const Color cardSubtleDark = Color(0xFF1A1A1E);
  static const Color mutedMetaLight = Color(0xFF76767E);
  static const Color mutedMetaDark = Color(0xFF9595A0);

  static Color amber(Brightness brightness) =>
      brightness == Brightness.dark ? amberDark : amberLight;

  static Color amberSoft(Brightness brightness) =>
      brightness == Brightness.dark ? amberSoftDark : amberSoftLight;

  static Color cardSubtle(Brightness brightness) =>
      brightness == Brightness.dark ? cardSubtleDark : cardSubtleLight;

  static Color mutedMeta(Brightness brightness) =>
      brightness == Brightness.dark ? mutedMetaDark : mutedMetaLight;

  /// Dialog 与 Sheet 使用不同遮罩强度，但都由统一语义入口管理。
  static const Color dialogBarrier = Color(0x73000000);
  static const Color sheetBarrier = Color(0x75000000);
  static const Color noticeSuccessForeground = Color(0xFF052E16);
  static const Color noticeWarningForeground = Color(0xFF431407);
}
