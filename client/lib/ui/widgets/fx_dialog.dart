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
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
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
    Future<bool> Function()? onDismissRequested,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
    ShadDialogVariant variant = ShadDialogVariant.primary,
  }) {
    Widget buildRoute(BuildContext routeContext) {
      Widget content = builder(routeContext);
      if (useSafeArea) content = SafeArea(child: content);
      if (onDismissRequested != null) {
        content = _FxDialogDismissGuard(
          onDismissRequested: onDismissRequested,
          child: content,
        );
      }
      return content;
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

  static double _effectiveHeight(BuildContext context, double? requested) {
    final media = MediaQuery.of(context);
    final available = (media.size.height -
            media.padding.vertical -
            media.viewInsets.vertical -
            SlowlightSpacing.xxxl * 2)
        .clamp(0.0, double.infinity)
        .toDouble();
    if (requested == null || requested > available) return available;
    return requested;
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
    double? maxHeight,
    FxDialogVariant variant = FxDialogVariant.quick,
    Widget? actions,
    bool scrollable = true,
    EdgeInsetsGeometry bodyPadding = const EdgeInsets.fromLTRB(
      SlowlightSpacing.xxxl,
      SlowlightSpacing.xl,
      SlowlightSpacing.xxxl,
      SlowlightSpacing.xl,
    ),
    bool barrierDismissible = true,
    bool showCloseButton = true,
    Future<bool> Function()? onDismissRequested,
  }) {
    final effectiveWidth = _effectiveWidth(context, width ?? variant.width);
    final effectiveHeight = _effectiveHeight(context, maxHeight);
    return _show<T>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      onDismissRequested: onDismissRequested,
      builder: (ctx) {
        final platform = Theme.of(ctx).platform;
        final isMobilePlatform =
            platform == TargetPlatform.android || platform == TargetPlatform.iOS;
        final closeReserve = showCloseButton
            ? (isMobilePlatform
                ? SlowlightControlSize.minTouchTarget
                : SlowlightDialogCloseButton.size)
            : 0.0;
        final footer = actions == null
            ? null
            : _FxDialogFooter(child: actions);
        final body = scrollable
            ? SingleChildScrollView(
                key: const ValueKey('fx.dialog.body.scroll'),
                primary: false,
                child: child,
              )
            : child;
        return ShadDialog(
          key: const ValueKey('fx.dialog.surface'),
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
          padding: EdgeInsets.zero,
          gap: 0,
          scrollable: false,
          title: title != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 46),
                  child: Padding(
                    key: const ValueKey('fx.dialog.title'),
                    padding: EdgeInsets.fromLTRB(
                      SlowlightSpacing.xxxl,
                      SlowlightSpacing.md,
                      closeReserve,
                      SlowlightSpacing.md,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(title, style: _titleStyle(ctx)),
                    ),
                  ),
                )
              : null,
          description: description != null && description.trim().isNotEmpty
              ? Padding(
                  key: const ValueKey('fx.dialog.description'),
                  padding: const EdgeInsets.fromLTRB(
                    SlowlightSpacing.xxxl,
                    0,
                    SlowlightSpacing.xxxl,
                    SlowlightSpacing.md,
                  ),
                  child: Text(
                    description,
                    style: _descriptionStyle(ctx),
                  ),
                )
              : null,
          titleTextAlign: TextAlign.start,
          descriptionTextAlign: TextAlign.start,
          constraints: BoxConstraints(
            minWidth: effectiveWidth,
            maxWidth: effectiveWidth,
            maxHeight: effectiveHeight,
          ),
          actions: footer == null ? const <Widget>[] : [footer],
          actionsAxis: Axis.horizontal,
          actionsMainAxisSize: MainAxisSize.max,
          actionsMainAxisAlignment: MainAxisAlignment.start,
          expandActionsWhenTiny: false,
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              key: const ValueKey('fx.dialog.body'),
              padding: bodyPadding,
              child: body,
            ),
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
    Future<bool> Function()? onDismissRequested,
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
      onDismissRequested: onDismissRequested,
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
    final platform = Theme.of(context).platform;
    final isMobilePlatform =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return ShadDialog(
      closeIcon: showCloseButton
          ? FxDialog._closeIcon(context)
          : const SizedBox.shrink(),
      closeIconPosition: ShadPosition(
        top: SlowlightSpacing.md,
        right: SlowlightSpacing.xxxl,
      ),
      removeBorderRadiusWhenTiny: false,
      backgroundColor: backgroundColor,
      padding: padding,
      radius: _radius ?? BorderRadius.circular(
        isMobilePlatform ? SlowlightRadius.xl : SlowlightRadius.lg,
      ),
      alignment: alignment is Alignment ? alignment as Alignment : null,
      child: child,
    );
  }
}

class _FxDialogFooter extends StatelessWidget {
  const _FxDialogFooter({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('fx.dialog.footer'),
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 1,
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(
        SlowlightSpacing.xxxl,
        SlowlightSpacing.md,
        SlowlightSpacing.xxxl,
        SlowlightSpacing.md,
      ),
      child: child,
    );
  }
}

class _FxDialogDismissGuard extends StatefulWidget {
  const _FxDialogDismissGuard({
    required this.onDismissRequested,
    required this.child,
  });

  final Future<bool> Function() onDismissRequested;
  final Widget child;

  @override
  State<_FxDialogDismissGuard> createState() => _FxDialogDismissGuardState();
}

class _FxDialogDismissGuardState extends State<_FxDialogDismissGuard> {
  bool _allowPop = false;
  bool _requesting = false;

  Future<void> _requestClose() async {
    if (_requesting || _allowPop) return;
    _requesting = true;
    try {
      final allowed = await widget.onDismissRequested();
      if (!mounted || !allowed) return;
      setState(() => _allowPop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'FxDialog',
          context: ErrorDescription('while requesting guarded dialog dismissal'),
        ),
      );
    } finally {
      _requesting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestClose();
      },
      child: widget.child,
    );
  }
}
