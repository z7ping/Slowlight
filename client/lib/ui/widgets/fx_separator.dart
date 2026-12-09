import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../layout_tokens.dart';
import 'fx_surface.dart';

/// Slowlight 统一分隔线。
///
/// 业务代码不直接依赖 Material Divider / VerticalDivider。兼容原 Divider
/// 的 height/width/indent/endIndent 布局语义，实际线条由 ShadSeparator 绘制。
/// 未指定占位或 margin 时保留两侧紧凑净空；明确的结构边界由相邻容器
/// 提供净空。占位不得小于线宽与 margin 之和。
class FxSeparator extends StatelessWidget {
  const FxSeparator.horizontal({
    super.key,
    this.height,
    this.indent,
    this.endIndent,
    this.margin,
    this.thickness,
    this.color,
    this.radius,
  })  : vertical = false,
        width = null;

  const FxSeparator.vertical({
    super.key,
    this.width,
    this.indent,
    this.endIndent,
    this.margin,
    this.thickness,
    this.color,
    this.radius,
  })  : vertical = true,
        height = null;

  final bool vertical;
  final double? height;
  final double? width;
  final double? indent;
  final double? endIndent;
  final EdgeInsets? margin;
  final double? thickness;
  final Color? color;
  final BorderRadiusGeometry? radius;

  @override
  Widget build(BuildContext context) {
    final effectiveThickness = thickness ?? 1;
    final requestedExtent = vertical ? width : height;
    final effectiveMargin = margin ??
        (requestedExtent == null
            ? (vertical
                ? const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xs)
                : const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs))
            : EdgeInsets.zero);
    final minimumExtent = effectiveThickness +
        (vertical ? effectiveMargin.horizontal : effectiveMargin.vertical);
    final extent = math.max(requestedExtent ?? minimumExtent, minimumExtent);
    final effectiveColor = color ?? fxDivider(context);

    if (vertical) {
      Widget separator = ShadSeparator.vertical(
        margin: effectiveMargin,
        thickness: effectiveThickness,
        color: effectiveColor,
        radius: radius,
      );
      if (indent != null || endIndent != null) {
        separator = Padding(
          padding: EdgeInsets.only(
            top: indent ?? 0,
            bottom: endIndent ?? 0,
          ),
          child: separator,
        );
      }
      return ClipRect(
        child: SizedBox(width: extent, child: Center(child: separator)),
      );
    }

    Widget separator = ShadSeparator.horizontal(
      margin: effectiveMargin,
      thickness: effectiveThickness,
      color: effectiveColor,
      radius: radius,
    );
    if (indent != null || endIndent != null) {
      separator = Padding(
        padding: EdgeInsets.only(
          left: indent ?? 0,
          right: endIndent ?? 0,
        ),
        child: separator,
      );
    }
    return ClipRect(
      child: SizedBox(height: extent, child: Center(child: separator)),
    );
  }
}
