import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../color_tokens.dart';
import '../layout_tokens.dart';
import '../typography_tokens.dart';
import 'fx_action_layout.dart';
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

  // One in-flight explicit exit request per modal route, regardless of
  // whether it comes from a grip, Cancel, X or a blocked Back/Escape.
  static final Set<ModalRoute<dynamic>> _pendingDismissals = {};

  static Future<void> requestDismiss(
    BuildContext context, {
    Future<void> Function()? onDismissRequested,
    bool fromBack = false,
  }) async {
    if (!context.mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    final platform = Theme.of(context).platform;
    if (fromBack &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS) &&
        View.of(context).viewInsets.bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    if (onDismissRequested == null) {
      // Native maybePop dispatches to the existing business PopScope.
      // Do not lock before that dispatch, or its guard would be suppressed.
      await route.navigator?.maybePop();
      return;
    }
    if (!_pendingDismissals.add(route)) return;
    try {
      await onDismissRequested();
    } finally {
      _pendingDismissals.remove(route);
    }
  }

  /// ShadDialog's underlying raw route ties native Escape to the barrier
  /// flag. A guarded editor intentionally disables its barrier, but Escape
  /// must still dispatch its PopScope rather than become a dead key.
  static Widget withEscape(
    BuildContext context, {
    required Widget child,
    required bool allowEscape,
    Future<void> Function()? onDismissRequested,
  }) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (!context.mounted) return;
            final route = ModalRoute.of(context);
            if (route == null || !route.isCurrent) return;
            if (allowEscape || route.popDisposition == RoutePopDisposition.doNotPop) {
              requestDismiss(context, onDismissRequested: onDismissRequested);
            }
          },
        },
        // Raw modal routes do not provide a Material text style to every
        // action slot. Set an undecorated baseline without painting a surface
        // or intercepting barrier taps; explicit semantic decorations remain.
        child: DefaultTextStyle(
          style: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
              .copyWith(decoration: TextDecoration.none),
          child: child,
        ),
      );

  /// Commit a business-authorized result only to its own, current modal.
  /// Unlike a dismissal request, a confirmed Save/Discard may complete a
  /// PopScope-protected route; never use this to ask whether it may close.
  static bool finish<T>(BuildContext context, [T? result]) {
    if (!context.mounted) return false;
    final route = ModalRoute.of(context);
    final navigator = route?.navigator;
    if (route == null || !route.isCurrent || navigator == null) return false;
    navigator.pop<T>(result);
    return true;
  }

  static double _effectiveWidth(BuildContext context, double requested) {
    final available = (MediaQuery.sizeOf(context).width -
            MediaQuery.paddingOf(context).horizontal -
            SlowlightSpacing.xxxl * 2)
        .clamp(0.0, double.infinity)
        .toDouble();
    return requested > available ? available : requested;
  }

  static Widget closeButton(BuildContext context, {
    bool enabled = true,
    Future<void> Function()? onDismissRequested,
  }) => FxIconButton(
        key: const ValueKey('fx.dialog.close'),
        icon: LucideIcons.x,
        iconSize: SlowlightIconSize.sm,
        size: FxIconButtonSize.dialogClose,
        tooltip: '关闭',
        onPressed: enabled ? () => requestDismiss(context, onDismissRequested: onDismissRequested) : null,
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
    bool allowEscape = false,
    RouteSettings? routeSettings,
    Offset? anchorPoint,
    ShadDialogVariant variant = ShadDialogVariant.primary,
  }) {
    Widget buildRoute(BuildContext routeContext) {
      final content = withEscape(routeContext,
        allowEscape: barrierDismissible || allowEscape,
        child: builder(routeContext),
      );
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
    // A lazy list can own the bounded body scroll instead of nesting two.
    bool bodyOwnsScroll = false,
    WidgetBuilder? footerBuilder,
    bool barrierDismissible = true,
    bool showCloseButton = true,
  }) {
    return _show<T>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      allowEscape: showCloseButton,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      builder: (ctx) => surface(
        ctx,
        title: title,
        description: description,
        width: width,
        variant: variant,
        fixedBody: fixedBody,
        bodyOwnsScroll: bodyOwnsScroll,
        footerBuilder: footerBuilder,
        showCloseButton: showCloseButton,
        child: child,
      ),
    );
  }

  /// The same FxDialog layout for stateful raw route builders. Keep form
  /// state above this surface so body, footer and close control update together.
  static Widget surface(
    BuildContext ctx, {
    required Widget child,
    String? title,
    String? description,
    double? width,
    FxDialogVariant variant = FxDialogVariant.quick,
    bool fixedBody = true,
    bool bodyOwnsScroll = false,
    // Existing composite editors already own fixed header/body/footer.
    // Keep one bounded surface, without adding a second content inset or
    // scroll host. Only for the remaining composite editor migrations.
    bool bodyOwnsLayout = false,
    // Optional feature actions in the same fixed public title slot.
    Widget? headerLeading,
    Widget? headerTrailing,
    WidgetBuilder? footerBuilder,
    bool showCloseButton = true,
    bool closeEnabled = true,
  }) {
    final useFixedBody = fixedBody || footerBuilder != null || bodyOwnsScroll || bodyOwnsLayout;
    assert(!bodyOwnsLayout || (title == null && description == null && footerBuilder == null && !showCloseButton));
    assert((headerLeading == null && headerTrailing == null) ||
        (title != null && useFixedBody && !bodyOwnsLayout));
    assert(!bodyOwnsScroll || description == null || description.trim().isEmpty,
        'Scrollable body must include its own description');
    final platform = Theme.of(ctx).platform;
    final isMobilePlatform =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final closeReserve = showCloseButton
        ? (isMobilePlatform
            ? SlowlightControlSize.minTouchTarget
            : SlowlightDialogCloseButton.size)
        : 0.0;
    final effectiveWidth = _effectiveWidth(ctx, width ?? variant.width);
    final descriptionText =
        description?.trim().isNotEmpty == true ? description : null;
    Widget? header;
    if (title != null) {
      final label = Text(title, style: _titleStyle(ctx));
      final titleContent = headerTrailing == null ? label : OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        spacing: SlowlightSpacing.md,
        overflowSpacing: SlowlightSpacing.xs,
        children: [label, headerTrailing],
      );
      final headerContent = headerLeading == null ? titleContent : Row(
        children: [
          headerLeading,
          const SizedBox(width: SlowlightSpacing.md),
          Expanded(child: titleContent),
        ],
      );
      header = useFixedBody
          ? ConstrainedBox(
              key: const ValueKey('fx.dialog.title'),
              constraints: BoxConstraints(
                minHeight: closeReserve + SlowlightSpacing.md * 2,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  SlowlightSpacing.xxxl,
                  SlowlightSpacing.md,
                  SlowlightSpacing.xxxl +
                      (showCloseButton
                          ? closeReserve + SlowlightSpacing.md
                          : 0),
                  SlowlightSpacing.md,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  heightFactor: 1,
                  child: headerContent,
                ),
              ),
            )
          : Padding(
              padding: EdgeInsets.only(right: closeReserve),
              child: label,
            );
    }
    final body = bodyOwnsLayout ? child : bodyOwnsScroll
        ? Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xxxl,
              vertical: SlowlightSpacing.xl,
            ),
            child: child,
          )
        : useFixedBody
        ? SingleChildScrollView(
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
                if (descriptionText != null) ...[
                  Text(descriptionText, style: _descriptionStyle(ctx)),
                  const SizedBox(height: SlowlightSpacing.xl),
                ],
                child,
              ],
            ),
          )
        : child;
    final dialog = ShadDialog(
      closeIcon:
          showCloseButton ? closeButton(ctx, enabled: closeEnabled) : const SizedBox.shrink(),
      closeIconPosition: ShadPosition(
        top: SlowlightSpacing.md,
        right: SlowlightSpacing.xxxl,
      ),
      radius: BorderRadius.circular(
        isMobilePlatform ? SlowlightRadius.xl : SlowlightRadius.lg,
      ),
      removeBorderRadiusWhenTiny: false,
      padding: useFixedBody
          ? EdgeInsets.zero
          : const EdgeInsets.all(SlowlightSpacing.xxxl),
      gap: useFixedBody ? 0 : null,
      scrollable: useFixedBody ? false : null,
      title: header,
      description: !useFixedBody && descriptionText != null
          ? Text(descriptionText, style: _descriptionStyle(ctx))
          : null,
      titleTextAlign: TextAlign.start,
      descriptionTextAlign: TextAlign.start,
      constraints: BoxConstraints(
        minWidth: effectiveWidth,
        maxWidth: effectiveWidth,
      ),
      // ShadDialog owns the bounded Flexible body and non-flex actions.
      // Vertical Flex keeps the full-width footer finitely constrained.
      actionsAxis: useFixedBody ? Axis.vertical : null,
      actionsMainAxisSize: useFixedBody ? MainAxisSize.min : null,
      actionsVerticalDirection: useFixedBody ? VerticalDirection.down : null,
      expandActionsWhenTiny: useFixedBody ? false : null,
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
      child: Material(
        type: MaterialType.transparency,
        child: body,
      ),
    );
    if (!useFixedBody) return dialog;
    final insets = MediaQuery.viewInsetsOf(ctx);
    // Reserve viewport and IME space outside the bounded card, so only
    // its body scrolls. Keep old content-managed editors unchanged.
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SlowlightSpacing.xxxl,
        SlowlightSpacing.xxxl + insets.top,
        SlowlightSpacing.xxxl,
        SlowlightSpacing.xxxl + insets.bottom,
      ),
      child: dialog,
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
    final hasSupport = supportingText?.trim().isNotEmpty == true;
    return _show<bool>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      allowEscape: true,
      variant: destructive && !usePairedLayout
          ? ShadDialogVariant.alert
          : ShadDialogVariant.primary,
      builder: (ctx) => surface(
        ctx,
        title: title,
        variant: FxDialogVariant.confirm,
        showCloseButton: !isMobilePlatform,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              hasSupport && !usePairedLayout
                  ? content + '\n' + supportingText!
                  : content,
              style: _descriptionStyle(ctx),
            ),
            if (hasSupport && usePairedLayout) ...[
              const SizedBox(height: SlowlightSpacing.xl),
              FxCard(
                expanded: true,
                padding: const EdgeInsets.all(SlowlightSpacing.xl),
                color: Theme.of(ctx).colorScheme.surfaceContainerLow,
                child: Text(
                  supportingText!,
                  style: SlowlightTypography.caption(ctx).copyWith(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
        footerBuilder: (footerContext) {
          void finish(bool value) {
            FxDialog.finish<bool>(footerContext, value);
          }
          if (usePairedLayout) {
            return Row(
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
                    onPressed: () => finish(draftDiscard),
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
                          ? (cancelText == '取消' ? '继续编辑' : cancelText)
                          : confirmText,
                      expanded: true,
                      variant: destructive && !draftDiscard
                          ? FxButtonVariant.destructive
                          : FxButtonVariant.primary,
                      onPressed: () => finish(!draftDiscard),
                    ),
                  ),
                ),
              ],
            );
          }
          return FxDialogActions(
            actions: [
              Focus(
                autofocus: true,
                child: FxButton(
                  label: cancelText,
                  variant: FxButtonVariant.outline,
                  onPressed: () => finish(false),
                ),
              ),
              FxButton(
                label: confirmText,
                variant: destructive
                    ? FxButtonVariant.destructive
                    : FxButtonVariant.primary,
                onPressed: () => finish(true),
              ),
            ],
          );
        },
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
      closeIcon: showCloseButton ? FxDialog.closeButton(context) : const SizedBox.shrink(),
      closeIconPosition: ShadPosition(
        top: SlowlightSpacing.md,
        right: SlowlightSpacing.xxxl,
      ),
      backgroundColor: backgroundColor,
      padding: padding,
      radius: _radius,
      alignment: alignment is Alignment ? alignment as Alignment : null,
      child: child,
    );
  }
}
