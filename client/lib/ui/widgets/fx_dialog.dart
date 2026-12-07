import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../color_tokens.dart';
import '../layout_tokens.dart';
import '../typography_tokens.dart';
import 'fx_button.dart';
import 'fx_card.dart';

/// FxDialog — 统一弹窗入口。
class FxDialog {
  static const Color barrierColor = SlowlightSemanticColor.dialogBarrier;

  // shadcn_ui 0.26.5 uses Animate.defaultDuration even for empty
  // effects. Reuse the same Shad surface/builder on a zero-duration
  // Flutter modal route when system motion is disabled.
  static Future<T?> _show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    required Color barrierColor,
    required String barrierLabel,
    required bool barrierDismissible,
    bool useRootNavigator = true,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
    ShadDialogVariant variant = ShadDialogVariant.primary,
  }) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return showGeneralDialog<T>(
        context: context,
        pageBuilder: (context, _, __) => builder(context),
        barrierColor: barrierColor,
        barrierLabel: barrierLabel,
        barrierDismissible: barrierDismissible,
        useRootNavigator: useRootNavigator,
        routeSettings: routeSettings,
        anchorPoint: anchorPoint,
        transitionDuration: Duration.zero,
      );
    }
    return showShadDialog<T>(
      context: context,
      builder: builder,
      barrierColor: barrierColor,
      barrierLabel: barrierLabel,
      barrierDismissible: barrierDismissible,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      variant: variant,
    );
  }

  static TextStyle? _titleStyle(BuildContext context) =>
      SlowlightTypography.useAndroidComponentTypography
          ? SlowlightTypography.componentDialogTitle(context)
          : null;

  static TextStyle? _descriptionStyle(BuildContext context) =>
      SlowlightTypography.useAndroidComponentTypography
          ? SlowlightTypography.secondary(context).copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            )
          : null;

  static Future<T?> show<T>({
    required BuildContext context,
    required Widget child,
    String? title,
    String? description,
    double? width,
    bool barrierDismissible = true,
    bool showCloseButton = true,
  }) {
    return _show<T>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      builder: (ctx) => ShadDialog(
        closeIcon: showCloseButton ? null : const SizedBox.shrink(),
        title: title != null ? Text(title, style: _titleStyle(ctx)) : null,
        description: description != null && description.trim().isNotEmpty
            ? Text(description, style: _descriptionStyle(ctx))
            : null,
        titleTextAlign: TextAlign.start,
        descriptionTextAlign: TextAlign.start,
        constraints: width != null ? BoxConstraints(maxWidth: width) : null,
        child: Material(
          type: MaterialType.transparency,
          child: child,
        ),
      ),
    );
  }

  /// Material showDialog 的 Fx 兼容入口。
  ///
  /// 业务 builder 应返回 FxAlertDialog / FxDialogSurface 或其他 Fx 内容。
  static Future<T?> raw<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
    Color? barrierColor,
    String? barrierLabel,
    bool useSafeArea = true,
    bool useRootNavigator = true,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
    Object? traversalEdgeBehavior,
    bool? requestFocus,
    Object? animationStyle,
  }) {
    return _show<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierColor: barrierColor ?? FxDialog.barrierColor,
      barrierLabel: barrierLabel ??
          MaterialLocalizations.of(context).modalBarrierDismissLabel,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      builder: (dialogContext) {
        final child = builder(dialogContext);
        return useSafeArea ? SafeArea(child: child) : child;
      },
    );
  }

  /// 确认弹窗。
  static Future<bool?> confirm({
    required BuildContext context,
    required String title,
    required String content,
    String confirmText = '确认',
    IconData? confirmIcon,
    String cancelText = '取消',
    bool destructive = false,
    bool draftDiscard = false,
    bool mobilePairedActions = false,
    String? supportingText,
    bool barrierDismissible = true,
  }) {
    // Keep a single mobile 40/60 action geometry for draft exits and
    // explicitly opted-in mode confirmations. Desktop stays compact.
    final platform = Theme.of(context).platform;
    final usePairedLayout = (draftDiscard || mobilePairedActions) &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    return _show<bool>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      variant: destructive && !usePairedLayout
          ? ShadDialogVariant.alert
          : ShadDialogVariant.primary,
      builder: (ctx) => ShadDialog(
        // Short confirmations have a single explicit cancel action. Do not
        // add ShadDialog's corner close button as a second exit affordance.
        closeIcon: const SizedBox.shrink(),
        radius: usePairedLayout
            ? const BorderRadius.all(Radius.circular(SlowlightRadius.xl))
            : null,
        removeBorderRadiusWhenTiny: usePairedLayout ? false : null,
        title: Text(title, style: _titleStyle(ctx)),
        description: Text(
          supportingText != null && supportingText.trim().isNotEmpty && !usePairedLayout
              ? content + '\n' + supportingText
              : content,
          style: _descriptionStyle(ctx),
        ),
        titleTextAlign: TextAlign.start,
        descriptionTextAlign: TextAlign.start,
        child: usePairedLayout
            ? SizedBox(
                // Preserve the already-approved mobile dialog geometry and
                // minimum 44dp FxButton touch targets at larger text scales.
                width: (MediaQuery.sizeOf(ctx).width - 80).clamp(0.0, 372.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (supportingText != null &&
                        supportingText.trim().isNotEmpty) ...[
                      FxCard(
                        expanded: true,
                        padding: const EdgeInsets.all(SlowlightSpacing.xl),
                        color: Theme.of(ctx).colorScheme.surfaceContainerLow,
                        child: Text(
                          supportingText,
                          style: SlowlightTypography.caption(ctx).copyWith(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: SlowlightSpacing.xl),
                    ],
                    Row(
                      key: ValueKey(draftDiscard
                          ? 'fx.dialog.draftActions'
                          : 'fx.dialog.pairedActions'),
                      children: [
                        Expanded(
                          flex: 2,
                          child: FxButton(
                            key: ValueKey(draftDiscard
                                ? 'fx.dialog.discardDraft'
                                : 'fx.dialog.cancel'),
                            label: draftDiscard ? confirmText : cancelText,
                            expanded: true,
                            variant: FxButtonVariant.outline,
                            onPressed: () =>
                                Navigator.of(ctx, rootNavigator: true)
                                    .pop(draftDiscard),
                          ),
                        ),
                        const SizedBox(width: SlowlightSpacing.md),
                        Expanded(
                          flex: 3,
                          child: Focus(
                            autofocus: true,
                            child: FxButton(
                              key: ValueKey(draftDiscard
                                  ? 'fx.dialog.keepEditing'
                                  : 'fx.dialog.confirm'),
                              label: draftDiscard
                                  ? (cancelText == '取消'
                                      ? '继续编辑'
                                      : cancelText)
                                  : confirmText,
                              icon: confirmIcon,
                              expanded: true,
                              variant: destructive && !draftDiscard
                                  ? FxButtonVariant.destructive
                                  : FxButtonVariant.primary,
                              onPressed: () =>
                                  Navigator.of(ctx, rootNavigator: true)
                                      .pop(!draftDiscard),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            : null,
        actions: usePairedLayout ? const <Widget>[] : [
          // 复用统一按钮的尺寸、语义与异步防重入契约。
          // 直接使用 ShadButton 会绕过 Android 44dp 点击区域。
          FxButton(
            label: cancelText,
            variant: FxButtonVariant.outline,
            onPressed: () => Navigator.of(ctx, rootNavigator: true).pop(false),
          ),
          FxButton(
            label: confirmText,
            icon: confirmIcon,
            variant: destructive
                ? FxButtonVariant.destructive
                : FxButtonVariant.primary,
            onPressed: () => Navigator.of(ctx, rootNavigator: true).pop(true),
          ),
        ],
      ),
    );
  }
}

/// Material AlertDialog 的 Fx 兼容表面。
class FxAlertDialog extends StatelessWidget {
  const FxAlertDialog({
    super.key,
    this.icon,
    this.title,
    this.content,
    this.actions,
    this.actionsAlignment,
    this.actionsOverflowAlignment,
    this.actionsOverflowDirection,
    this.actionsOverflowButtonSpacing,
    this.buttonPadding,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.semanticLabel,
    this.insetPadding,
    this.clipBehavior = Clip.none,
    this.shape,
    this.alignment,
    this.scrollable = false,
    this.titlePadding,
    this.contentPadding = const EdgeInsets.fromLTRB(
      SlowlightSpacing.page,
      20, // FxAlertDialog 特有顶边留白，不再作为共享间距 Token。
      SlowlightSpacing.page,
      SlowlightSpacing.page,
    ),
    this.actionsPadding = EdgeInsets.zero,
  });

  final Widget? icon;
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final MainAxisAlignment? actionsAlignment;
  final OverflowBarAlignment? actionsOverflowAlignment;
  final VerticalDirection? actionsOverflowDirection;
  final double? actionsOverflowButtonSpacing;
  final EdgeInsetsGeometry? buttonPadding;
  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final String? semanticLabel;
  final EdgeInsets? insetPadding;
  final Clip clipBehavior;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final bool scrollable;
  final EdgeInsetsGeometry? titlePadding;
  final EdgeInsetsGeometry contentPadding;
  final EdgeInsetsGeometry actionsPadding;

  BorderRadius? get _radius {
    final currentShape = shape;
    if (currentShape is RoundedRectangleBorder &&
        currentShape.borderRadius is BorderRadius) {
      return currentShape.borderRadius as BorderRadius;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    Widget? effectiveContent = content;
    if (effectiveContent != null) {
      effectiveContent = Padding(
        padding: contentPadding,
        child: effectiveContent,
      );
    }
    Widget? effectiveTitle = title;
    if (effectiveTitle != null && titlePadding != null) {
      effectiveTitle = Padding(padding: titlePadding!, child: effectiveTitle);
    }
    if (icon != null) {
      effectiveTitle = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon!,
          if (effectiveTitle != null) ...[
            const SizedBox(width: SlowlightSpacing.md),
            Flexible(child: effectiveTitle),
          ],
        ],
      );
    }

    return Semantics(
      label: semanticLabel,
      child: ShadDialog.alert(
        title: effectiveTitle,
        titleTextAlign: TextAlign.start,
        child: effectiveContent,
        actions: actions ?? const [],
        actionsMainAxisAlignment: actionsAlignment,
        backgroundColor: backgroundColor,
        radius: _radius,
        alignment: alignment is Alignment ? alignment as Alignment : null,
        scrollable: scrollable,
        padding: EdgeInsets.zero,
      ),
    );
  }
}

/// Material Dialog 的 Fx 兼容表面。
class FxDialogSurface extends StatelessWidget {
  const FxDialogSurface({
    super.key,
    this.backgroundColor,
    this.padding,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.insetAnimationDuration = const Duration(milliseconds: 100),
    this.insetAnimationCurve = Curves.decelerate,
    this.insetPadding,
    this.clipBehavior = Clip.none,
    this.shape,
    this.alignment,
    this.child,
    this.showCloseButton = true,
  });

  final Color? backgroundColor;
  final EdgeInsets? padding;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final Duration insetAnimationDuration;
  final Curve insetAnimationCurve;
  final EdgeInsets? insetPadding;
  final Clip clipBehavior;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final Widget? child;

  /// 内容自行提供关闭入口或提交锁时，由内容统一管理关闭。
  final bool showCloseButton;

  BorderRadius? get _radius {
    final currentShape = shape;
    if (currentShape is RoundedRectangleBorder &&
        currentShape.borderRadius is BorderRadius) {
      return currentShape.borderRadius as BorderRadius;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return ShadDialog(
      closeIcon: showCloseButton ? null : const SizedBox.shrink(),
      backgroundColor: backgroundColor,
      padding: padding,
      radius: _radius,
      alignment: alignment is Alignment ? alignment as Alignment : null,
      child: child,
    );
  }
}
