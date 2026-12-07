import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../layout_tokens.dart';
import 'fx_tooltip.dart';
import 'fx_spinner.dart';

enum FxIconButtonVariant { primary, ghost, outline }

enum FxIconButtonSize { standard, dialogClose }

/// FxIconButton — 统一图标按钮。
///
/// 业务页面不直接依赖 Material IconButton；视觉由 shadcn_ui 的专用
/// ShadIconButton 承载。可视尺寸由平台密度层统一解析，组件本身不判断平台。
class FxIconButton extends StatefulWidget {
  final IconData icon;
  final FutureOr<void> Function()? onPressed;
  final String? tooltip;
  final double iconSize;
  final Color? foregroundColor;
  final FxIconButtonVariant variant;
  /// Smaller painted primary surface within the normal 44dp Android hit target.
  final bool compactPrimaryVisual;
  final FxIconButtonSize size;
  final bool busy;

  const FxIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.iconSize = SlowlightIconSize.md,
    this.foregroundColor,
    this.variant = FxIconButtonVariant.ghost,
    this.compactPrimaryVisual = false,
    this.size = FxIconButtonSize.standard,
    this.busy = false,
  });

  @override
  State<FxIconButton> createState() => _FxIconButtonState();
}

class _FxIconButtonState extends State<FxIconButton> {
  bool _running = false;

  Future<void> _invoke() async {
    final action = widget.onPressed;
    if (_running || widget.busy || action == null) return;
    setState(() => _running = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  VoidCallback? get _effectiveAction =>
      widget.onPressed == null || _running || widget.busy ? null : _invoke;

  @override
  Widget build(BuildContext context) {
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final visualSize = widget.size == FxIconButtonSize.dialogClose
        ? (mobile
            ? SlowlightControlSize.minTouchTarget
            : SlowlightDialogCloseButton.size)
        : SlowlightPlatformDensity.iconButtonVisualSize;
    const borderWidth = 1.0;
    // ShadIconButton 的 width/height 是按钮自身的最小尺寸。
    // Android 直接为按钮设置 44dp，不能减去绘制边框后只给 42dp。
    // Windows 普通图标按钮保留 28dp；Dialog 标题栏关闭按钮使用明确的 30dp 变体。
    final contentSize = widget.size == FxIconButtonSize.dialogClose
        ? visualSize
        : mobile
            ? visualSize
            : visualSize - borderWidth * 2;
    // Keep the full gesture surface on Android. The focus stroke paints
    // outside its bounds without adding a layout inset to adjacent controls.
    final strokeAlign = mobile
        ? BorderSide.strokeAlignOutside
        : BorderSide.strokeAlignInside;
    // Shad 默认次级焦点环会在按钮外再预留 8px，使页头及输入框尾部跳高。
    // 用同宽的单层边框表达焦点，保留键盘反馈与 Android 触控尺寸。
    final colors = Theme.of(context).colorScheme;
    final decoration = ShadDecoration(
      disableSecondaryBorder: true,
      border: ShadBorder.all(
        color: widget.variant == FxIconButtonVariant.outline
            ? colors.outlineVariant
            : Colors.transparent,
        width: borderWidth,
        strokeAlign: strokeAlign,
        radius: BorderRadius.circular(SlowlightRadius.md),
      ),
      focusedBorder: ShadBorder.all(
        color: colors.primary,
        width: borderWidth,
        strokeAlign: strokeAlign,
        radius: BorderRadius.circular(SlowlightRadius.md),
      ),
    );
    final iconWidget = widget.busy
        ? FxSpinner(size: widget.iconSize, color: widget.foregroundColor,
            semanticsLabel: null)
        : Icon(widget.icon, size: widget.iconSize, color: widget.foregroundColor);
    final Widget button = switch (widget.variant) {
      FxIconButtonVariant.primary when widget.compactPrimaryVisual &&
          SlowlightPlatformDensity.usesMobileTouchTargets => ShadIconButton.ghost(
          decoration: decoration,
          // Gesture, keyboard focus and accessibility retain the full 44dp.
          width: contentSize,
          height: contentSize,
          padding: EdgeInsets.zero,
          onPressed: _effectiveAction,
          iconSize: widget.iconSize,
          icon: Container(
            key: const ValueKey('fx.iconButton.compactPrimarySurface'),
            width: SlowlightControlSize.button,
            height: SlowlightControlSize.button,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
            ),
            child: widget.busy
                ? FxSpinner(size: widget.iconSize, color: colors.onPrimary,
                    semanticsLabel: null)
                : Icon(widget.icon, size: widget.iconSize, color: colors.onPrimary),
          ),
        ),
      FxIconButtonVariant.primary => ShadIconButton(
          decoration: decoration,
          width: contentSize,
          height: contentSize,
          padding: EdgeInsets.zero,
          onPressed: _effectiveAction,
          iconSize: widget.iconSize,
          icon: iconWidget,
        ),
      FxIconButtonVariant.ghost => ShadIconButton.ghost(
          decoration: decoration,
          width: contentSize,
          height: contentSize,
          padding: EdgeInsets.zero,
          onPressed: _effectiveAction,
          iconSize: widget.iconSize,
          icon: iconWidget,
        ),
      FxIconButtonVariant.outline => ShadIconButton.outline(
          decoration: decoration,
          width: contentSize,
          height: contentSize,
          padding: EdgeInsets.zero,
          onPressed: _effectiveAction,
          iconSize: widget.iconSize,
          icon: iconWidget,
        ),
    };

    if (widget.tooltip != null && widget.tooltip!.trim().isNotEmpty) {
      return Semantics(
        label: widget.tooltip!,
        child: FxTooltip(message: widget.tooltip!, child: button),
      );
    }
    return button;
  }
}
