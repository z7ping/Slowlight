import 'package:flutter/material.dart';

import 'layout_tokens.dart';

/// 窗口级响应式布局工具。
///
/// 全局设备档位只使用 SlowlightBreakpoints；组件内部能否横排仍应通过
/// LayoutBuilder 判断自身真实可用宽度，不得把窗口档位代替组件级响应式。
class ResponsiveLayout {
  static double widthOf(BuildContext context) => MediaQuery.sizeOf(context).width;

  static bool isMobile(BuildContext context) =>
      widthOf(context) < SlowlightBreakpoints.tabletMin;

  static bool isTablet(BuildContext context) {
    final width = widthOf(context);
    return width >= SlowlightBreakpoints.tabletMin &&
        width < SlowlightBreakpoints.desktopMin;
  }

  static bool isDesktop(BuildContext context) {
    final width = widthOf(context);
    return width >= SlowlightBreakpoints.desktopMin &&
        width < SlowlightBreakpoints.wideMin;
  }

  static bool isWide(BuildContext context) =>
      widthOf(context) >= SlowlightBreakpoints.wideMin;

  /// 桌面 Shell、左右分栏等“桌面及以上”行为使用此判断。
  static bool isDesktopOrWider(BuildContext context) =>
      widthOf(context) >= SlowlightBreakpoints.desktopMin;

  static Widget build(
    BuildContext context, {
    required Widget mobile,
    Widget? tablet,
    required Widget desktop,
    Widget? wide,
  }) {
    if (isWide(context)) return wide ?? desktop;
    if (isDesktop(context)) return desktop;
    if (isTablet(context) && tablet != null) return tablet;
    return mobile;
  }

  static int gridColumns(BuildContext context) {
    if (isWide(context)) return 4;
    if (isDesktop(context)) return 3;
    if (isTablet(context)) return 2;
    return 1;
  }
}

/// Shared page margins for ordinary windows. Feature geometry stays local.
abstract final class SlowlightPageInsets {
  static double horizontal(BuildContext context) =>
      ResponsiveLayout.isDesktopOrWider(context)
          ? SlowlightSpacing.page
          : SlowlightSpacing.xxxl;

  static double top(BuildContext context) =>
      ResponsiveLayout.isDesktopOrWider(context)
          ? 20
          : SlowlightSpacing.xxxl;

  static EdgeInsets scroll(BuildContext context,
      {required double bottom, double? top}) {
    final side = horizontal(context);
    return EdgeInsets.fromLTRB(
        side, top ?? SlowlightPageInsets.top(context), side, bottom);
  }
}

/// Feature geometry shared by the real quadrant board and its loading branch.
abstract final class QuadrantLayout {
  static bool useMobileGrid(double width, double textScale) =>
      width >= 320 && textScale < 1.3;
  static const desktopPadding = 20.0;
  static const desktopGap = 12.0;
  static const mobilePadding = 12.0;
  static const mobileGap = 9.0;
  static const mobileBottomRoom = 40.0;
  static const minimumCardHeight = 205.0;
  static double mobileCardHeight(BoxConstraints constraints) {
    if (!constraints.hasBoundedHeight) return minimumCardHeight;
    return ((constraints.maxHeight - mobilePadding - mobileBottomRoom - mobileGap) / 2)
        .clamp(minimumCardHeight, double.infinity).toDouble();
  }
  static double singleCardHeight(double textScale) =>
      textScale >= 1.9 ? 332 : textScale >= 1.3 ? 238 : 210;
}


/// Today uses available content width (after the shell and page insets).
abstract final class TodayWorkspaceLayout {
  static int columns(double width) => width >= 1000 ? 3 : width > 660 ? 2 : 1;
}
