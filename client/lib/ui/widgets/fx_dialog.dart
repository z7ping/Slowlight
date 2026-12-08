import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../color_tokens.dart';
import '../layout_tokens.dart';
import '../typography_tokens.dart';
import 'fx_button.dart';
import 'fx_card.dart';
import 'fx_icon_button.dart';

enum FxDialogVariant {
  confirm(SlowlightDialogWidth.confirm),
  quick(SlowlightDialogWidth.quick),
  fullTask(SlowlightDialogWidth.fullTask);

  const FxDialogVariant(this.width);
  final double width;
}

/// FxDialog — 统一弹窗入口。
class FxDialog {
  static const Color barrierColor = SlowlightSemanticColor.dialogBarrier;

  static double _effectiveWidth(BuildContext context, double requested) {
    final available = (MediaQuery.sizeOf(context).width -
            MediaQuery.paddingOf(context).horizontal -
            SlowlightSpacing.xxxl * 2)
        .clamp(0.0, double.infinity)
        .toDouble();
    return requested > available ? available : requested;
  }

  static Widget _closeIcon(BuildContext context) => FxIconButton(
        key: const ValueKey('fx.dialog.close'),
        icon: LucideIcons.x,
        iconSize: SlowlightIconSize.sm,
        size: FxIconButtonSize.dialogClose,
        tooltip: '关闭',
        onPressed: () async {
          if (ModalRoute.of(context)?.isCurrent != true) return;
          await Navigator.of(context).maybePop();
        },
      );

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
    bool useSafeArea = true,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
    ShadDialogVariant variant = ShadDialogVariant.primary,
  }) {
    Widget buildRoute(BuildContext routeContext) {
      final content = builder(routeContext);
      return useSafeArea ? SafeArea(child: content) : content;
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      return showGeneralDialog<T>(
        context: context,
        pageBuilder: (context, _, __) => buildRoute(context),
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
      builder: buildRoute,
      barrierColor: barrierColor,
      barrierLabel: barrierLabel,
      barrierDismissible: barrierDismissible,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      variant: variant,
    );
  }

  static TextStyle _titleStyle(BuildContext context) =>
      SlowlightTypography.componentDialogTitle(context);

  static TextStyle _descriptionStyle(BuildContext context) =>
      SlowlightTypography.secondary(context).copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w400,
      );

  static Future<T?> show<T>({
    required BuildContext context,
    required Widget child,
    String? title,
    String? description,
    double? width,
    FxDialogVariant variant = FxDialogVariant.quick,
    // Opt in after the business content has been checked for nested scrolling.
    // Existing editors retain their own layout until individually migrated.
    bool fixedBody = false,
    WidgetBuilder? footerBuilder,
    bool barrierDismissible = true,
    bool showCloseButton = true,
  }) {
    final useFixedBody = fixedBody || footerBuilder != null;
    return _show<T>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      builder: (ctx) {
        final platform = Theme.of(ctx).platform;
        final isMobilePlatform =
            platform == TargetPlatform.android || platform == TargetPlatform.iOS;
        final closeReserve = showCloseButton
            ? (isMobilePlatform
                ? SlowlightControlSize.minTouchTarget
                : SlowlightDialogCloseButton.size)
            : 0.0;
        final effectiveWidth = _effectiveWidth(ctx, width ?? variant.width);
        if (useFixedBody) {
          final insets = MediaQuery.viewInsetsOf(ctx);
          // ShadDialog provides a bounded Flexible body and non-flex title/actions.
          // Keep the outer viewport bounded; only the body scrolls.
          return Padding(
            padding: EdgeInsets.fromLTRB(
              SlowlightSpacing.xxxl,
              SlowlightSpacing.xxxl + insets.top,
              SlowlightSpacing.xxxl,
              SlowlightSpacing.xxxl + insets.bottom,
            ),
            child: ShadDialog(
              closeIcon: showCloseButton ? _closeIcon(ctx) : const SizedBox.shrink(),
              closeIconPosition: const ShadPosition(
                top: SlowlightSpacing.md,
                right: SlowlightSpacing.xxxl,
              ),
              radius: BorderRadius.circular(
                isMobilePlatform ? SlowlightRadius.xl : SlowlightRadius.lg,
              ),
              removeBorderRadiusWhenTiny: false,
              padding: EdgeInsets.zero,
              gap: 0,
              scrollable: false,
              title: title == null ? null : ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: closeReserve + SlowlightSpacing.md * 2,
                ),
                child: Padding(
                  key: const ValueKey('fx.dialog.title'),
                  padding: EdgeInsets.fromLTRB(
                    SlowlightSpacing.xxxl,
                    SlowlightSpacing.md,
                    SlowlightSpacing.xxxl + (showCloseButton
                        ? closeReserve + SlowlightSpacing.md : 0),
                    SlowlightSpacing.md,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: Text(title, style: _titleStyle(ctx)),
                  ),
                ),
              ),
              titleTextAlign: TextAlign.start,
              descriptionTextAlign: TextAlign.start,
              constraints: BoxConstraints(
                minWidth: effectiveWidth,
                maxWidth: effectiveWidth,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: SingleChildScrollView(
                  key: const ValueKey('fx.dialog.body.scroll'),
                  primary: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: SlowlightSpacing.xxxl,
                    vertical: SlowlightSpacing.xl,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (description != null && description.trim().isNotEmpty) ...[
                        Text(description, style: _descriptionStyle(ctx)),
                        const SizedBox(height: SlowlightSpacing.xl),
                      ],
                      child,
                    ],
                  ),
                ),
              ),
              // A vertical action flex provides a finite width for FxDialogActions.
              // A horizontal Flex would give the full-width footer unbounded width.
              actionsAxis: Axis.vertical,
              actionsMainAxisSize: MainAxisSize.min,
              actionsVerticalDirection: VerticalDirection.down,
              expandActionsWhenTiny: false,
              actions: [
                if (footerBuilder != null)
                  Container(
                    key: const ValueKey('fx.dialog.footer'),
                    width: double.infinity,
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(
                        color: Theme.of(ctx).colorScheme.outlineVariant,
                      )),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: SlowlightSpacing.xxxl,
                      vertical: SlowlightSpacing.md,
                    ),
                    child: Builder(builder: footerBuilder),
                  ),
              ],
            ),
          );
        }
        return ShadDialog(
          closeIcon:
              showCloseButton ? _closeIcon(ctx) : const SizedBox.shrink(),
          closeIconPosition: ShadPosition(
            top: SlowlightSpacing.md,
            right: SlowlightSpacing.xxxl,
          ),
          radius: BorderRadius.circular(
            isMobilePlatform ? SlowlightRadius.xl : SlowlightRadius.lg,
          ),
          removeBorderRadiusWhenTiny: false,
          padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
          title: title != null
              ? Padding(
                  padding: EdgeInsets.only(right: closeReserve),
                  child: Text(title, style: _titleStyle(ctx)),
                )
              : null,
          description: description != null && description.trim().isNotEmpty
              ? Text(description, style: _descriptionStyle(ctx))
              : null,
          titleTextAlign: TextAlign.start,
          descriptionTextAlign: TextAlign.start,
          constraints: BoxConstraints(
            minWidth: effectiveWidth,
            maxWidth: effectiveWidth,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: child,
          ),
        );
      },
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
      useSafeArea: useSafeArea,
      routeSettings: routeSettings,
      anchorPoint: anchorPoint,
      builder: builder,
    );
  }

  /// 确认弹窗。
  static Future<bool?> confirm({
    required BuildContext context,
    required String title,
    required String content,
    String confirmText = '确认',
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
    final isMobilePlatform =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final usePairedLayout = (draftDiscard || mobilePairedActions) &&
        isMobilePlatform;
    final effectiveWidth =
        _effectiveWidth(context, FxDialogVariant.confirm.width);
    return _show<bool>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      variant: destructive && !usePairedLayout
          ? ShadDialogVariant.alert
          : ShadDialogVariant.primary,
      builder: (ctx) => ShadDialog(
        // Android keeps the paired action contract; Windows always retains
        // the UI-14 titlebar X, which closes this confirmation route only.
        closeIcon: isMobilePlatform
            ? const SizedBox.shrink()
            : _closeIcon(ctx),
        closeIconPosition: ShadPosition(
          top: SlowlightSpacing.md,
          right: SlowlightSpacing.xxxl,
        ),
        constraints: BoxConstraints(
          minWidth: effectiveWidth,
          maxWidth: effectiveWidth,
        ),
        padding: EdgeInsets.all(
          isMobilePlatform ? SlowlightSpacing.page : SlowlightSpacing.xxxl,
        ),
        radius: BorderRadius.circular(
          isMobilePlatform ? SlowlightRadius.xl : SlowlightRadius.lg,
        ),
        removeBorderRadiusWhenTiny: false,
        scrollable: false,
        title: Padding(
          padding: EdgeInsets.only(
            right: isMobilePlatform ? 0 : SlowlightDialogCloseButton.size,
          ),
          child: Text(title, style: _titleStyle(ctx)),
        ),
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
